import Foundation

/// Normalized Reddit inbox / reply notification extracted from Reddit GraphQL or JSON feeds.
public struct RedditInboxNotification: Equatable, Sendable {
    public let id: String
    public let title: String
    public let subtitle: String?
    public let body: String
    public let deepLinkURL: String

    public init(
        id: String,
        title: String,
        subtitle: String?,
        body: String,
        deepLinkURL: String
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.body = body
        self.deepLinkURL = deepLinkURL
    }
}

/// Extracts unread inbox notifications from Reddit iOS GraphQL (`notificationInboxV3` / `notificationInboxV2`
/// / `GetInboxNotificationFeed`) and classic Reddit JSON responses.
public enum InboxNotificationParser {
    public static func parseUnreadNotifications(from data: Data) -> [RedditInboxNotification] {
        guard !data.isEmpty, data.count <= 2_500_000 else { return [] }
        guard let root = try? JSONSerialization.jsonObject(with: data, options: []) else {
            return []
        }

        var results: [RedditInboxNotification] = []
        var seenIds = Set<String>()
        walk(root, into: &results, seenIds: &seenIds, depth: 0)
        return results
    }

    private static func walk(
        _ node: Any,
        into results: inout [RedditInboxNotification],
        seenIds: inout Set<String>,
        depth: Int
    ) {
        guard depth < 14, results.count < 25 else { return }

        if let array = node as? [Any] {
            for element in array {
                walk(element, into: &results, seenIds: &seenIds, depth: depth + 1)
            }
            return
        }

        guard let dict = node as? [String: Any] else { return }

        if let parsed = extractNotification(from: dict), !seenIds.contains(parsed.id) {
            seenIds.insert(parsed.id)
            results.append(parsed)
        }

        for value in dict.values {
            if value is [String: Any] || value is [Any] {
                walk(value, into: &results, seenIds: &seenIds, depth: depth + 1)
            }
        }
    }

    private static func extractNotification(from dict: [String: Any]) -> RedditInboxNotification? {
        let typename = (dict["__typename"] as? String) ?? ""
        let looksLikeGraphQLNotif = typename.contains("InboxNotification")
            || typename.contains("NotificationV2")
            || typename.contains("InboxRow")
            || dict["notificationId"] != nil
            || dict["notificationID"] != nil

        // Classic Reddit Listing child (`{"kind": "t1"|"t4", "data": {...}}`)
        if let kind = dict["kind"] as? String,
           (kind == "t1" || kind == "t4"),
           let inner = dict["data"] as? [String: Any] {
            return extractClassicItem(kind: kind, data: inner)
        }

        guard looksLikeGraphQLNotif else { return nil }

        // Skip explicitly read items
        if let status = (dict["status"] as? String)?.lowercased(),
           status == "read" || status == "seen" {
            return nil
        }
        if let isRead = dict["isRead"] as? Bool, isRead {
            return nil
        }
        if let isNew = dict["isNew"] as? Bool, !isNew {
            return nil
        }

        let rawId = (dict["notificationId"] as? String)
            ?? (dict["notificationID"] as? String)
            ?? (dict["id"] as? String)
            ?? ""
        let id = rawId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { return nil }

        let title = firstNonEmptyString(dict, keys: ["title", "subject", "heading"]) ?? "Reddit"
        let body = firstNonEmptyString(dict, keys: ["body", "bodyText", "message", "text", "snippet"]) ?? ""
        guard !body.isEmpty || title != "Reddit" else { return nil }

        let sub = firstNonEmptyString(dict, keys: ["subredditName", "subreddit", "contextTitle"])
        let rawLink = firstNonEmptyString(dict, keys: ["actionUrl", "url", "permalink", "deepLink", "link"])
        let deepLink = normalizeDeepLink(rawLink)

        return RedditInboxNotification(
            id: id,
            title: title,
            subtitle: sub,
            body: body.isEmpty ? title : body,
            deepLinkURL: deepLink
        )
    }

    private static func extractClassicItem(kind: String, data: [String: Any]) -> RedditInboxNotification? {
        if let isNew = data["new"] as? Bool, !isNew {
            return nil
        }
        let id = (data["name"] as? String) ?? (data["id"] as? String) ?? ""
        guard !id.isEmpty else { return nil }

        let author = (data["author"] as? String).flatMap { $0.isEmpty ? nil : "u/\($0)" }
        let subreddit = (data["subreddit_name_prefixed"] as? String)
            ?? (data["subreddit"] as? String).flatMap { $0.isEmpty ? nil : "r/\($0)" }
        let subject = (data["subject"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let body = (data["body"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !body.isEmpty else { return nil }

        let title: String
        if let author {
            title = kind == "t4" ? "Сообщение от \(author)" : "Ответ от \(author)"
        } else if !subject.isEmpty {
            title = subject
        } else {
            title = "Reddit · Новое уведомление"
        }

        let subtitleParts = [subreddit, subject.isEmpty ? nil : subject].compactMap { $0 }
        let subtitle = subtitleParts.isEmpty ? nil : subtitleParts.joined(separator: " · ")
        let rawLink = (data["context"] as? String) ?? (data["permalink"] as? String)

        return RedditInboxNotification(
            id: id,
            title: title,
            subtitle: subtitle,
            body: String(body.prefix(400)),
            deepLinkURL: normalizeDeepLink(rawLink)
        )
    }

    private static func firstNonEmptyString(_ dict: [String: Any], keys: [String]) -> String? {
        for key in keys {
            if let s = dict[key] as? String {
                let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
        }
        return nil
    }

    public static func normalizeDeepLink(_ raw: String?) -> String {
        guard let raw else { return "reddit://inbox" }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "reddit://inbox" }
        if trimmed.hasPrefix("reddit://") || trimmed.hasPrefix("https://") || trimmed.hasPrefix("http://") {
            return trimmed
        }
        if trimmed.hasPrefix("/") {
            return "https://www.reddit.com\(trimmed)"
        }
        return "https://www.reddit.com/\(trimmed)"
    }
}
