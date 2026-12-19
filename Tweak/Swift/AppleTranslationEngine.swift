import Foundation
import SwiftUI
import UIKit
#if canImport(Translation)
import Translation
#endif

/// Availability state of Apple's on-device English -> Russian translation pack.
public enum TranslationPackStatus: Equatable, Sendable {
    case installed
    case downloadable
    case unsupported
    case unavailableOS
    case unknown

    public var displayTitle: String {
        switch self {
        case .installed: return "Установлена (офлайн готова)"
        case .downloadable: return "Не скачана (нажмите «Скачать модель»)"
        case .unsupported: return "Не поддерживается этим устройством"
        case .unavailableOS: return "Нужна iOS 18.0+"
        case .unknown: return "Проверка..."
        }
    }
}

/// Manages Apple's built-in on-device Translation framework (iOS 18-26+) with debounced batching,
/// request deduplication, persistent caching, and a hidden SwiftUI bridge for iOS 18-25 & model downloads.
@MainActor
final class AppleTranslationEngine: ObservableObject {
    static let shared = AppleTranslationEngine()

    @Published private(set) var packStatus: TranslationPackStatus = .unknown
    @Published private(set) var isDownloadingPack = false
    @Published private(set) var lastErrorMessage: String?

    let cache: TranslationCache

    private var pendingCallbacks: [String: [(String?) -> Void]] = [:]
    private var pendingQueue: [String] = []
    private var flushTask: Task<Void, Never>?
    private var isProcessingBatch = false

    // Hidden SwiftUI host used on iOS 18-25 (where TranslationSession requires .translationTask)
    // and whenever we trigger Apple's native EN -> RU offline language pack download sheet.
    private var bridgeHostController: RRTBTranslationBridgeHostController?
    private let bridgeModel = TranslationBridgeViewModel()

    private init() {
        self.cache = TranslationCache(maxEntries: 2500, storageURL: TranslationCache.defaultStorageURL())
    }

    func refreshPackStatus() async -> TranslationPackStatus {
        #if canImport(Translation)
        let availability = LanguageAvailability()
        let source = Locale.Language(identifier: "en")
        let target = Locale.Language(identifier: "ru")
        let status = await availability.status(from: source, to: target)
        let mapped: TranslationPackStatus
        switch status {
        case .installed:
            mapped = .installed
        case .supported:
            mapped = .downloadable
        case .unsupported:
            mapped = .unsupported
        @unknown default:
            mapped = .unknown
        }
        packStatus = mapped
        return mapped
        #else
        packStatus = .unavailableOS
        return .unavailableOS
        #endif
    }

    /// Triggers Apple's system download dialog for the offline English -> Russian language pack.
    func requestLanguagePackDownload(from anchorWindow: UIWindow? = nil) {
        #if canImport(Translation)
        isDownloadingPack = true
        lastErrorMessage = nil
        ensureBridgeMounted(in: anchorWindow)
        bridgeModel.requestPrepare { [weak self] error in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isDownloadingPack = false
                if let error {
                    self.lastErrorMessage = error.localizedDescription
                }
                _ = await self.refreshPackStatus()
            }
        }
        #endif
    }

    /// Enqueues a single English text for debounced batch translation.
    /// Calls `completion` immediately on cache hit, or asynchronously once the batch finishes.
    func enqueue(_ rawText: String, completion: @escaping @MainActor (String?) -> Void) {
        let key = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else {
            completion(nil)
            return
        }

        if let cached = cache.get(key) {
            completion(cached)
            return
        }

        if pendingCallbacks[key] != nil {
            pendingCallbacks[key]?.append(completion)
        } else {
            pendingCallbacks[key] = [completion]
            pendingQueue.append(key)
        }

        scheduleFlush()
    }

    /// Translates a single string asynchronously (used for optional Bark push preview translation).
    func translateSingle(_ text: String) async -> String? {
        let key = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return nil }
        if let cached = cache.get(key) { return cached }
        guard TranslationFilter.shouldTranslate(key, source: .richBody) else { return nil }

        let status = await refreshPackStatus()
        guard status == .installed else { return nil }

        let results = await translateBatch([key])
        return results[key]
    }

    func clearCache() {
        cache.clear()
    }

    private func scheduleFlush() {
        flushTask?.cancel()
        flushTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 110_000_000) // 110 ms debounce while scrolling
            guard !Task.isCancelled else { return }
            await self?.processPendingQueue()
        }
    }

    private func processPendingQueue() async {
        guard !isProcessingBatch, !pendingQueue.isEmpty else { return }
        isProcessingBatch = true
        defer { isProcessingBatch = false }

        while !pendingQueue.isEmpty {
            let batchCount = min(pendingQueue.count, 20)
            let batch = Array(pendingQueue.prefix(batchCount))
            pendingQueue.removeFirst(batchCount)

            let translatedMap = await translateBatch(batch)

            for key in batch {
                let translated = translatedMap[key]
                if let translated, !translated.isEmpty {
                    cache.set(translated, for: key)
                }
                let callbacks = pendingCallbacks.removeValue(forKey: key) ?? []
                for cb in callbacks {
                    cb(translated)
                }
            }
        }
    }

    private func translateBatch(_ texts: [String]) async -> [String: String] {
        guard !texts.isEmpty else { return [:] }
        #if canImport(Translation)
        let status = packStatus == .unknown ? await refreshPackStatus() : packStatus
        if status == .unsupported {
            return [:]
        }

        // Fast path on iOS 26.0+: direct TranslationSession(installedSource:target:) with zero SwiftUI overhead.
        if #available(iOS 26.0, *), status == .installed {
            do {
                let session = TranslationSession(
                    installedSource: Locale.Language(identifier: "en"),
                    target: Locale.Language(identifier: "ru")
                )
                let requests = texts.enumerated().map { idx, text in
                    TranslationSession.Request(sourceText: text, clientIdentifier: "\(idx)")
                }
                let responses = try await session.translations(from: requests)
                var mapped: [String: String] = [:]
                for response in responses {
                    if let cid = response.clientIdentifier,
                       let index = Int(cid),
                       index >= 0, index < texts.count {
                        mapped[texts[index]] = response.targetText
                    }
                }
                lastErrorMessage = nil
                return mapped
            } catch {
                lastErrorMessage = error.localizedDescription
                // Fall through to bridge if language pack state changed underneath
            }
        }

        // If pack isn't downloaded yet, do not spam download prompts on scroll; let user trigger once in Settings.
        guard status == .installed else {
            return [:]
        }

        // iOS 18.0 - 25.x path: execute via hidden SwiftUI .translationTask bridge.
        ensureBridgeMounted(in: nil)
        return await bridgeModel.translateBatch(texts)
        #else
        return [:]
        #endif
    }

    private func ensureBridgeMounted(in preferredWindow: UIWindow?) {
        if let host = bridgeHostController, host.view.superview != nil {
            return
        }
        guard let window = preferredWindow ?? Self.findKeyWindow(),
              let rootView = window.rootViewController?.view else {
            return
        }
        let host = RRTBTranslationBridgeHostController(rootView: TranslationBridgeView(model: bridgeModel))
        host.view.backgroundColor = .clear
        host.view.isUserInteractionEnabled = false
        host.view.alpha = 0.01
        host.view.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
        rootView.addSubview(host.view)
        bridgeHostController = host
    }

    static func findKeyWindow() -> UIWindow? {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
        for scene in scenes where scene.activationState == .foregroundActive {
            if let key = scene.windows.first(where: { $0.isKeyWindow }) {
                return key
            }
            if let first = scene.windows.first {
                return first
            }
        }
        return scenes.first?.windows.first
    }
}

/// Marker subclass so our ObjC view hooks skip the hidden translation host completely.
final class RRTBTranslationBridgeHostController: UIHostingController<TranslationBridgeView> {}

@MainActor
final class TranslationBridgeViewModel: ObservableObject {
    struct PendingWork: Sendable {
        let texts: [String]
        let prepareOnly: Bool
        let completion: @MainActor @Sendable ([String: String], (any Error)?) -> Void
    }

    @Published var triggerToken: Int = 0
    private var activeWork: PendingWork?
    private var queuedWork: [PendingWork] = []

    var hasPendingWork: Bool {
        activeWork != nil
    }

    func requestPrepare(completion: @escaping @MainActor @Sendable ((any Error)?) -> Void) {
        let work = PendingWork(texts: [], prepareOnly: true) { _, error in
            completion(error)
        }
        enqueueWork(work)
    }

    func translateBatch(_ texts: [String]) async -> [String: String] {
        await withCheckedContinuation { continuation in
            let work = PendingWork(texts: texts, prepareOnly: false) { results, _ in
                continuation.resume(returning: results)
            }
            enqueueWork(work)
        }
    }

    private func enqueueWork(_ work: PendingWork) {
        if activeWork == nil {
            activeWork = work
            triggerToken &+= 1
        } else {
            queuedWork.append(work)
        }
    }

    func takeActiveWork() -> PendingWork? {
        activeWork
    }

    func finishActiveWork() {
        activeWork = nil
        if !queuedWork.isEmpty {
            activeWork = queuedWork.removeFirst()
            triggerToken &+= 1
        }
    }
}

struct TranslationBridgeView: View {
    @ObservedObject var model: TranslationBridgeViewModel

    #if canImport(Translation)
    @State private var config: TranslationSession.Configuration?
    #endif

    var body: some View {
        #if canImport(Translation)
        Color.clear
            .frame(width: 1, height: 1)
            .onAppear {
                if model.hasPendingWork {
                    triggerConfig()
                }
            }
            .onChange(of: model.triggerToken) { _, _ in
                triggerConfig()
            }
            .translationTask(config) { session in
                guard let work = await MainActor.run(body: { model.takeActiveWork() }) else {
                    return
                }
                do {
                    if work.prepareOnly {
                        try await session.prepareTranslation()
                        await MainActor.run {
                            work.completion([:], nil)
                            model.finishActiveWork()
                        }
                    } else {
                        let requests = work.texts.enumerated().map { idx, text in
                            TranslationSession.Request(sourceText: text, clientIdentifier: "\(idx)")
                        }
                        let responses = try await session.translations(from: requests)
                        var mapped: [String: String] = [:]
                        for response in responses {
                            if let cid = response.clientIdentifier,
                               let index = Int(cid),
                               index >= 0, index < work.texts.count {
                                mapped[work.texts[index]] = response.targetText
                            }
                        }
                        await MainActor.run {
                            work.completion(mapped, nil)
                            model.finishActiveWork()
                        }
                    }
                } catch {
                    await MainActor.run {
                        work.completion([:], error)
                        model.finishActiveWork()
                    }
                }
            }
        #else
        Color.clear.frame(width: 1, height: 1)
        #endif
    }

    #if canImport(Translation)
    private func triggerConfig() {
        if config == nil {
            config = TranslationSession.Configuration(
                source: Locale.Language(identifier: "en"),
                target: Locale.Language(identifier: "ru")
            )
        } else {
            config?.invalidate()
        }
    }
    #endif
}
