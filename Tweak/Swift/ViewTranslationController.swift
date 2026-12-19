import Foundation
import SwiftUI
import UIKit

/// Marker hosting controller subclass so our tweak never translates its own Settings UI.
final class RRTBSettingsHostingController: UIHostingController<SettingsSheetView> {}

/// Main Objective-C <-> Swift bridge invoked by `RRTBLoader.m`.
/// Handles view filtering, automatic EN -> RU translation application, recycled-cell validation,
/// Reddit inbox network interception -> Bark push dispatch, and presenting the Settings sheet.
@objc(RRTBBridge)
@MainActor
final class RRTBBridge: NSObject {
    @objc static let shared = RRTBBridge()

    private var isBootstrapped = false
    private let barkClient = BarkPushClient()
    private weak var presentedSettingsVC: UIViewController?

    private override init() {
        super.init()
    }

    @objc func bootstrap() {
        guard !isBootstrapped else { return }
        isBootstrapped = true

        RRTBInstallRuntimeHooks()

        Task { @MainActor in
            _ = await AppleTranslationEngine.shared.refreshPackStatus()
        }
    }

    // MARK: - View Hooks

    @objc(handleLabel:text:attributed:)
    func handleLabel(_ label: UILabel, text: String?, attributed: NSAttributedString?) {
        guard SettingsStore.shared.isAutoTranslateEnabled else { return }
        guard SettingsStore.shared.translateTitles else { return }
        guard !shouldExcludeView(label) else { return }

        let raw = (attributed?.string ?? text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }

        // Avoid re-translating text we already rendered on this view
        if let prevTranslated = RRTBGetTranslatedText(label), prevTranslated == raw {
            return
        }

        guard TranslationFilter.shouldTranslate(raw, source: .label) else {
            RRTBSetOriginalText(label, nil)
            RRTBSetTranslatedText(label, nil)
            return
        }

        processView(label, original: raw, baseAttributed: attributed)
    }

    @objc(handleTextView:text:attributed:)
    func handleTextView(_ textView: UITextView, text: String?, attributed: NSAttributedString?) {
        guard SettingsStore.shared.isAutoTranslateEnabled else { return }
        // Never touch editable compose / reply / search inputs
        guard !textView.isEditable else { return }
        guard !shouldExcludeView(textView) else { return }

        let raw = (attributed?.string ?? text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }

        if let prevTranslated = RRTBGetTranslatedText(textView), prevTranslated == raw {
            return
        }

        guard TranslationFilter.shouldTranslate(raw, source: .richBody) else {
            RRTBSetOriginalText(textView, nil)
            RRTBSetTranslatedText(textView, nil)
            return
        }

        processView(textView, original: raw, baseAttributed: attributed)
    }

    @objc(handleCustomView:text:attributed:)
    func handleCustomView(_ view: UIView, text: String?, attributed: NSAttributedString?) {
        guard SettingsStore.shared.isAutoTranslateEnabled else { return }
        guard !shouldExcludeView(view) else { return }

        let raw = (attributed?.string ?? text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }

        if let prevTranslated = RRTBGetTranslatedText(view), prevTranslated == raw {
            return
        }

        let className = NSStringFromClass(type(of: view))
        let source: TranslationFilter.TextSource = className.contains("RichText") ? .richBody : .label
        if source == .label && !SettingsStore.shared.translateTitles {
            return
        }

        guard TranslationFilter.shouldTranslate(raw, source: source) else {
            RRTBSetOriginalText(view, nil)
            RRTBSetTranslatedText(view, nil)
            return
        }

        processView(view, original: raw, baseAttributed: attributed)
    }

    @objc(toggleOriginalOnView:)
    func toggleOriginal(on view: UIView) {
        guard let original = RRTBGetOriginalText(view),
              let translated = RRTBGetTranslatedText(view) else { return }

        let current = RRTBReadTextFromCustomView(view)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let nextText = (current == translated) ? original : translated
        let baseAttr = RRTBReadAttributedFromCustomView(view)

        RRTBPerformApplyingTranslation {
            _ = RRTBApplyTextToCustomView(view, nextText, baseAttr)
        }
        relayoutView(view)
    }

    // MARK: - Network -> Bark Push Bridge

    @objc(handleNetworkResponseData:url:)
    nonisolated func handleNetworkResponseData(_ data: Data, url: URL?) {
        let notifications = InboxNotificationParser.parseUnreadNotifications(from: data)
        guard !notifications.isEmpty else { return }

        Task { @MainActor [weak self] in
            guard let self else { return }
            let store = SettingsStore.shared
            let config = store.barkConfig
            guard config.shouldSendFromApp else { return }

            for item in notifications {
                guard store.markNotificationSeenIfNew(item.id) else { continue }
                var translatedBody: String? = nil
                if config.translateNotificationBody {
                    translatedBody = await AppleTranslationEngine.shared.translateSingle(item.body)
                }
                do {
                    try await self.barkClient.send(item, translatedBody: translatedBody, config: config)
                } catch {
                    // Fail silently in background; users can inspect errors via "Test Push" in Settings.
                }
            }
        }
    }

    // MARK: - Settings UI

    @objc(presentSettingsFromWindow:)
    func presentSettings(from window: UIWindow?) {
        if let existing = presentedSettingsVC, existing.presentingViewController != nil {
            return
        }
        guard let hostWindow = window ?? AppleTranslationEngine.findKeyWindow(),
              let topVC = Self.topViewController(from: hostWindow.rootViewController) else {
            return
        }

        let feedback = UIImpactFeedbackGenerator(style: .medium)
        feedback.impactOccurred()

        let sheet = SettingsSheetView { [weak self] in
            self?.presentedSettingsVC?.dismiss(animated: true)
            self?.presentedSettingsVC = nil
        }
        let hosting = RRTBSettingsHostingController(rootView: sheet)
        hosting.modalPresentationStyle = .pageSheet
        if let presentation = hosting.sheetPresentationController {
            presentation.detents = [.large(), .medium()]
            presentation.prefersGrabberVisible = true
        }
        presentedSettingsVC = hosting
        topVC.present(hosting, animated: true)
    }

    // MARK: - Private Helpers

    private func processView(_ view: UIView, original: String, baseAttributed: NSAttributedString?) {
        RRTBSetOriginalText(view, original)
        let bilingual = SettingsStore.shared.isBilingualMode

        // Fast synchronous path if already cached
        if let cached = AppleTranslationEngine.shared.cache.get(original) {
            let formatted = TranslationFilter.formatOutput(
                original: original,
                translated: cached,
                bilingual: bilingual
            )
            applyTranslated(formatted, to: view, expectedOriginal: original, baseAttributed: baseAttributed)
            return
        }

        weak var weakView = view
        let capturedAttributed = baseAttributed?.copy() as? NSAttributedString

        AppleTranslationEngine.shared.enqueue(original) { [weak self] translated in
            guard let self,
                  let targetView = weakView,
                  let translated,
                  !translated.isEmpty else {
                return
            }

            // Recycled cell check: verify the view still owns this exact original string
            guard RRTBGetOriginalText(targetView) == original else {
                return
            }
            let currentText = RRTBReadTextFromCustomView(targetView)?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let currentText, !currentText.isEmpty, currentText != original {
                return
            }

            let formatted = TranslationFilter.formatOutput(
                original: original,
                translated: translated,
                bilingual: SettingsStore.shared.isBilingualMode
            )
            self.applyTranslated(
                formatted,
                to: targetView,
                expectedOriginal: original,
                baseAttributed: capturedAttributed ?? RRTBReadAttributedFromCustomView(targetView)
            )
        }
    }

    private func applyTranslated(
        _ formatted: String,
        to view: UIView,
        expectedOriginal: String,
        baseAttributed: NSAttributedString?
    ) {
        guard RRTBGetOriginalText(view) == expectedOriginal else { return }
        RRTBSetTranslatedText(view, formatted)

        RRTBPerformApplyingTranslation {
            _ = RRTBApplyTextToCustomView(view, formatted, baseAttributed)
        }
        relayoutView(view)
    }

    private func relayoutView(_ view: UIView) {
        view.invalidateIntrinsicContentSize()
        view.setNeedsLayout()
        view.setNeedsDisplay()

        var cursor = view.superview
        var depth = 0
        while let parent = cursor, depth < 5 {
            parent.setNeedsLayout()
            if parent is UITableViewCell || parent is UICollectionViewCell {
                parent.invalidateIntrinsicContentSize()
                break
            }
            cursor = parent.superview
            depth += 1
        }
    }

    private func shouldExcludeView(_ view: UIView) -> Bool {
        if view is UITextField || view is UISearchBar { return true }
        if let tv = view as? UITextView, tv.isEditable { return true }

        // Walk superviews to skip navigation bars, tab bars, buttons, alerts, and our own Settings UI
        var cursor: UIView? = view
        var depth = 0
        while let current = cursor, depth < 10 {
            if current is UIButton
                || current is UITabBar
                || current is UINavigationBar
                || current is UISearchBar
                || current is UITextField
                || current is UISegmentedControl {
                return true
            }
            if let nextVC = current.next as? UIViewController {
                if nextVC is RRTBSettingsHostingController
                    || nextVC is RRTBTranslationBridgeHostController
                    || nextVC is UIAlertController {
                    return true
                }
            }
            cursor = current.superview
            depth += 1
        }
        return false
    }

    private static func topViewController(from root: UIViewController?) -> UIViewController? {
        guard let root else { return nil }
        if let presented = root.presentedViewController {
            return topViewController(from: presented)
        }
        if let nav = root as? UINavigationController {
            return topViewController(from: nav.visibleViewController)
        }
        if let tab = root as? UITabBarController {
            return topViewController(from: tab.selectedViewController)
        }
        return root
    }
}
