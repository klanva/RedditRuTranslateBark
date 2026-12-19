import Foundation
import Combine

/// Persistent tweak preferences stored in standard UserDefaults (survives app updates).
@MainActor
final class SettingsStore: ObservableObject {
    static let shared = SettingsStore()

    private let defaults = UserDefaults.standard
    private let keyAutoTranslate = "rrtb.autoTranslateEnabled"
    private let keyBilingualMode = "rrtb.bilingualMode"
    private let keyTranslateTitles = "rrtb.translateTitles"
    private let keyBarkConfig = "rrtb.barkConfig"
    private let keySeenNotifIds = "rrtb.seenNotificationIds"
    private let keyRedditUsername = "rrtb.redditUsername"
    private let keyRedditFeedToken = "rrtb.redditFeedToken"

    @Published var isAutoTranslateEnabled: Bool {
        didSet { defaults.set(isAutoTranslateEnabled, forKey: keyAutoTranslate) }
    }

    @Published var isBilingualMode: Bool {
        didSet { defaults.set(isBilingualMode, forKey: keyBilingualMode) }
    }

    @Published var translateTitles: Bool {
        didSet { defaults.set(translateTitles, forKey: keyTranslateTitles) }
    }

    @Published var barkConfig: BarkConfiguration {
        didSet { saveBarkConfig() }
    }

    @Published var redditUsername: String {
        didSet { defaults.set(redditUsername, forKey: keyRedditUsername) }
    }

    @Published var redditFeedToken: String {
        didSet { defaults.set(redditFeedToken, forKey: keyRedditFeedToken) }
    }

    private var seenNotificationIds: [String] = []
    private var seenSet: Set<String> = []

    private init() {
        if defaults.object(forKey: keyAutoTranslate) == nil {
            self.isAutoTranslateEnabled = true
        } else {
            self.isAutoTranslateEnabled = defaults.bool(forKey: keyAutoTranslate)
        }
        self.isBilingualMode = defaults.bool(forKey: keyBilingualMode)
        if defaults.object(forKey: keyTranslateTitles) == nil {
            self.translateTitles = true
        } else {
            self.translateTitles = defaults.bool(forKey: keyTranslateTitles)
        }

        if let data = defaults.data(forKey: keyBarkConfig),
           let decoded = try? JSONDecoder().decode(BarkConfiguration.self, from: data) {
            self.barkConfig = decoded
        } else {
            self.barkConfig = BarkConfiguration()
        }

        self.redditUsername = defaults.string(forKey: keyRedditUsername) ?? ""
        self.redditFeedToken = defaults.string(forKey: keyRedditFeedToken) ?? ""

        let savedIds = defaults.stringArray(forKey: keySeenNotifIds) ?? []
        self.seenNotificationIds = savedIds
        self.seenSet = Set(savedIds)
    }

    func markNotificationSeenIfNew(_ id: String) -> Bool {
        guard !id.isEmpty, !seenSet.contains(id) else { return false }
        seenSet.insert(id)
        seenNotificationIds.append(id)
        if seenNotificationIds.count > 400 {
            let overflow = seenNotificationIds.count - 400
            for old in seenNotificationIds.prefix(overflow) {
                seenSet.remove(old)
            }
            seenNotificationIds.removeFirst(overflow)
        }
        defaults.set(seenNotificationIds, forKey: keySeenNotifIds)
        return true
    }

    private func saveBarkConfig() {
        if let data = try? JSONEncoder().encode(barkConfig) {
            defaults.set(data, forKey: keyBarkConfig)
        }
    }
}
