import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Priority level understood by Bark (`POST /push` -> `level`).
/// Adapted directly from PaperlessDiary-iOS-bark (`BarkPushClient.swift`).
public enum BarkNotificationLevel: String, CaseIterable, Codable, Identifiable, Sendable {
    case timeSensitive = "timeSensitive"
    case active = "active"
    case passive = "passive"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .timeSensitive: return "Срочно"
        case .active: return "Обычно"
        case .passive: return "Тихо"
        }
    }

    public var subtitle: String {
        switch self {
        case .timeSensitive: return "Поверх фокусирования (timeSensitive)"
        case .active: return "Стандартное уведомление iOS"
        case .passive: return "Без пробуждения экрана"
        }
    }
}

/// Controls whether the in-app Reddit tweak sends Bark pushes directly when inbox updates are observed.
public enum BarkDeliveryMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case inAppAndRelay = "in_app_and_relay"
    case relayOnly = "relay_only"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .inAppAndRelay: return "В приложении + сервер 24/7"
        case .relayOnly: return "Только сервер 24/7"
        }
    }

    public var summary: String {
        switch self {
        case .inAppAndRelay: return "Перехватывает новые ответы при работе Reddit и работает в паре с Linux-релеем."
        case .relayOnly: return "Не слать из самого приложения (все пуши шлёт 24/7 релей на VPS)."
        }
    }
}

/// User configuration for Bark push delivery (App Store id1403753865 / Finb/Bark).
public struct BarkConfiguration: Codable, Equatable, Sendable {
    public static let defaultServerURL = "https://api.day.app"
    public static let defaultIconURL = "https://www.redditstatic.com/desktop2x/img/favicon/android-icon-192x192.png"
    public static let defaultGroup = "Reddit"
    public static let appStoreURL = URL(string: "https://apps.apple.com/app/id1403753865")!

    public var isEnabled: Bool
    public var serverURL: String
    public var deviceKey: String
    public var iconURL: String
    public var group: String
    public var level: BarkNotificationLevel
    public var sound: String
    public var deliveryMode: BarkDeliveryMode
    public var translateNotificationBody: Bool

    public init(
        isEnabled: Bool = false,
        serverURL: String = BarkConfiguration.defaultServerURL,
        deviceKey: String = "",
        iconURL: String = BarkConfiguration.defaultIconURL,
        group: String = BarkConfiguration.defaultGroup,
        level: BarkNotificationLevel = .timeSensitive,
        sound: String = "",
        deliveryMode: BarkDeliveryMode = .inAppAndRelay,
        translateNotificationBody: Bool = true
    ) {
        self.isEnabled = isEnabled
        self.serverURL = serverURL
        self.deviceKey = deviceKey
        self.iconURL = iconURL
        self.group = group
        self.level = level
        self.sound = sound
        self.deliveryMode = deliveryMode
        self.translateNotificationBody = translateNotificationBody
    }

    public var trimmedDeviceKey: String {
        deviceKey
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    public var trimmedGroup: String {
        let cleaned = group.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? Self.defaultGroup : cleaned
    }

    public var trimmedIconURL: String? {
        let cleaned = iconURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty,
              let url = URL(string: cleaned),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              url.host?.isEmpty == false else {
            return nil
        }
        return cleaned
    }

    public var trimmedSound: String? {
        let cleaned = sound.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }

    public var normalizedServerURL: URL? {
        Self.normalizeServerURL(serverURL)
    }

    public var pushEndpointURL: URL? {
        normalizedServerURL?.appendingPathComponent("push")
    }

    public var isConfigured: Bool {
        isEnabled && !trimmedDeviceKey.isEmpty && pushEndpointURL != nil
    }

    public var shouldSendFromApp: Bool {
        isConfigured && deliveryMode != .relayOnly
    }

    public static func normalizeServerURL(_ raw: String) -> URL? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        if !cleaned.contains("://") {
            cleaned = "https://" + cleaned
        }
        while cleaned.hasSuffix("/") {
            cleaned.removeLast()
        }
        if cleaned.lowercased().hasSuffix("/push") {
            cleaned = String(cleaned.dropLast(5))
            while cleaned.hasSuffix("/") {
                cleaned.removeLast()
            }
        }
        guard let url = URL(string: cleaned),
              let scheme = url.scheme?.lowercased(),
              (scheme == "https" || scheme == "http"),
              let host = url.host,
              !host.isEmpty else {
            return nil
        }
        return url
    }

    /// Parses either a raw Bark device key (`AbCdEf123`) or a full URL copied from the Bark app
    /// (e.g. `https://api.day.app/AbCdEf123/` or `https://bark.myhost.ru:8080/AbCdEf123/Hello`).
    public static func parsePastedDestination(_ raw: String) -> (serverURL: String?, deviceKey: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return (nil, "") }

        if trimmed.contains("://"),
           let components = URLComponents(string: trimmed),
           let scheme = components.scheme?.lowercased(),
           (scheme == "http" || scheme == "https"),
           let host = components.host, !host.isEmpty {
            var base = "\(scheme)://\(host)"
            if let port = components.port {
                base += ":\(port)"
            }
            let segments = components.path
                .split(separator: "/")
                .map(String.init)
                .filter { !$0.isEmpty }

            if let first = segments.first, first.lowercased() != "push" {
                return (base, first)
            }
            return (base, "")
        }

        if trimmed.contains("/") {
            let parts = trimmed.split(separator: "/").map(String.init).filter { !$0.isEmpty }
            if parts.count >= 2, parts[0].contains(".") {
                let server = "https://\(parts[0])"
                let key = parts[1].lowercased() == "push" ? "" : parts[1]
                return (server, key)
            }
            if let first = parts.first {
                return (nil, first)
            }
        }

        return (nil, trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
    }
}

/// Official Bark `POST /push` JSON payload.
public struct BarkPushPayload: Codable, Equatable, Sendable {
    public let deviceKey: String
    public let title: String
    public let subtitle: String?
    public let body: String
    public let icon: String?
    public let url: String?
    public let level: String
    public let group: String
    public let sound: String?
    public let isArchive: Int

    enum CodingKeys: String, CodingKey {
        case deviceKey = "device_key"
        case title
        case subtitle
        case body
        case icon
        case url
        case level
        case group
        case sound
        case isArchive
    }

    public init(
        deviceKey: String,
        title: String,
        subtitle: String? = nil,
        body: String,
        icon: String? = nil,
        url: String? = nil,
        level: String = BarkNotificationLevel.timeSensitive.rawValue,
        group: String = BarkConfiguration.defaultGroup,
        sound: String? = nil,
        isArchive: Int = 1
    ) {
        self.deviceKey = deviceKey
        self.title = title
        self.subtitle = subtitle
        self.body = body
        self.icon = icon
        self.url = url
        self.level = level
        self.group = group
        self.sound = sound
        self.isArchive = isArchive
    }

    public static func from(
        _ item: RedditInboxNotification,
        translatedBody: String? = nil,
        config: BarkConfiguration
    ) -> BarkPushPayload {
        let finalBody = (translatedBody?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? translatedBody!
            : item.body
        return BarkPushPayload(
            deviceKey: config.trimmedDeviceKey,
            title: item.title,
            subtitle: item.subtitle,
            body: finalBody,
            icon: config.trimmedIconURL,
            url: item.deepLinkURL,
            level: config.level.rawValue,
            group: config.trimmedGroup,
            sound: config.trimmedSound,
            isArchive: 1
        )
    }

    public static func sampleTest(config: BarkConfiguration) -> BarkPushPayload {
        BarkPushPayload(
            deviceKey: config.trimmedDeviceKey,
            title: "Reddit · Новый ответ",
            subtitle: "Проверка Bark · r/iPhone13Mini",
            body: "Твик RedditRuTranslateBark подключён. Нажмите, чтобы открыть Reddit.",
            icon: config.trimmedIconURL,
            url: "reddit://inbox",
            level: config.level.rawValue,
            group: config.trimmedGroup,
            sound: config.trimmedSound,
            isArchive: 1
        )
    }
}

public enum BarkPushError: LocalizedError, Equatable, Sendable {
    case notConfigured
    case invalidServerURL
    case invalidResponse
    case serverRejected(code: Int, message: String)
    case transport(String)

    public var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "Укажите ключ устройства Bark."
        case .invalidServerURL:
            return "Проверьте адрес сервера Bark (например, https://api.day.app)."
        case .invalidResponse:
            return "Сервер Bark вернул неожиданный ответ."
        case .serverRejected(let code, let message):
            let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "Сервер Bark отклонил запрос (код \(code))." : "Bark (\(code)): \(trimmed)"
        case .transport(let detail):
            return "Нет связи с сервером Bark: \(detail)"
        }
    }
}

private struct BarkAPIResponse: Decodable {
    let code: Int?
    let message: String?
}

public protocol BarkHTTPTransport: Sendable {
    func perform(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

private struct URLSessionBarkTransport: BarkHTTPTransport {
    let session: URLSession

    func perform(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw BarkPushError.invalidResponse
        }
        return (data, http)
    }
}

/// Async HTTP client for Finb/Bark (`POST <server>/push`).
public struct BarkPushClient: Sendable {
    private let transport: any BarkHTTPTransport

    public init(transport: any BarkHTTPTransport) {
        self.transport = transport
    }

    public init(session: URLSession? = nil) {
        let resolvedSession: URLSession
        if let session {
            resolvedSession = session
        } else {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = 12
            cfg.timeoutIntervalForResource = 20
            cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
            resolvedSession = URLSession(configuration: cfg)
        }
        self.transport = URLSessionBarkTransport(session: resolvedSession)
    }

    public func send(_ payload: BarkPushPayload, to endpoint: URL) async throws {
        guard !payload.deviceKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw BarkPushError.notConfigured
        }

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONEncoder().encode(payload)

        let data: Data
        let http: HTTPURLResponse
        do {
            (data, http) = try await transport.perform(request)
        } catch let err as BarkPushError {
            throw err
        } catch {
            throw BarkPushError.transport(error.localizedDescription)
        }

        let decoded = try? JSONDecoder().decode(BarkAPIResponse.self, from: data)
        if !(200...299).contains(http.statusCode) {
            throw BarkPushError.serverRejected(
                code: decoded?.code ?? http.statusCode,
                message: decoded?.message ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
            )
        }

        if let apiCode = decoded?.code, apiCode != 200 {
            throw BarkPushError.serverRejected(
                code: apiCode,
                message: decoded?.message ?? ""
            )
        }
    }

    public func send(
        _ notification: RedditInboxNotification,
        translatedBody: String? = nil,
        config: BarkConfiguration
    ) async throws {
        guard !config.trimmedDeviceKey.isEmpty else {
            throw BarkPushError.notConfigured
        }
        guard let endpoint = config.pushEndpointURL else {
            throw BarkPushError.invalidServerURL
        }
        let payload = BarkPushPayload.from(notification, translatedBody: translatedBody, config: config)
        try await send(payload, to: endpoint)
    }

    public func sendTest(config: BarkConfiguration) async throws {
        guard !config.trimmedDeviceKey.isEmpty else {
            throw BarkPushError.notConfigured
        }
        guard let endpoint = config.pushEndpointURL else {
            throw BarkPushError.invalidServerURL
        }
        let payload = BarkPushPayload.sampleTest(config: config)
        try await send(payload, to: endpoint)
    }
}

/// Generates ready-to-paste `.env` and one-line installer command for the 24/7 Linux Reddit -> Bark relay.
public enum BarkRelayConfigBuilder {
    public static let quickInstallCommand = """
    git clone --depth 1 https://github.com/klanva/RedditRuTranslateBark.git ~/reddit-bark-relay && cd ~/reddit-bark-relay/server/reddit-bark-relay && bash install.sh
    """

    public static func envFile(
        config: BarkConfiguration,
        redditUser: String = "",
        redditFeedToken: String = "",
        pollSeconds: Int = 60
    ) -> String {
        let server = config.normalizedServerURL?.absoluteString ?? BarkConfiguration.defaultServerURL
        let key = config.trimmedDeviceKey.isEmpty ? "PASTE_YOUR_BARK_DEVICE_KEY" : config.trimmedDeviceKey
        let icon = config.trimmedIconURL ?? BarkConfiguration.defaultIconURL
        let group = config.trimmedGroup
        let user = redditUser.trimmingCharacters(in: .whitespacesAndNewlines)
        let token = redditFeedToken.trimmingCharacters(in: .whitespacesAndNewlines)

        var lines: [String] = [
            "# Reddit -> Bark 24/7 Relay (.env)",
            "BARK_SERVER_URL=\(server)",
            "BARK_DEVICE_KEY=\(key)",
            "BARK_LEVEL=\(config.level.rawValue)",
            "BARK_GROUP=\(group)",
            "BARK_ICON_URL=\(icon)"
        ]
        if let sound = config.trimmedSound {
            lines.append("BARK_SOUND=\(sound)")
        }
        lines.append("")
        lines.append("# Приватный RSS-токен Reddit: https://old.reddit.com/prefs/feeds/ -> \"your unread messages\" -> JSON")
        lines.append("REDDIT_USERNAME=\(user.isEmpty ? "YOUR_REDDIT_USERNAME" : user)")
        lines.append("REDDIT_FEED_TOKEN=\(token.isEmpty ? "PASTE_FEED_TOKEN_FROM_PREFS_FEEDS" : token)")
        lines.append("POLL_SECONDS=\(max(20, pollSeconds))")
        lines.append("OPEN_IN_APP_SCHEME=reddit://")
        return lines.joined(separator: "\n") + "\n"
    }
}
