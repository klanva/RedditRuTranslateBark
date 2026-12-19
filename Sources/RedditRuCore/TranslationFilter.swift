import Foundation

/// Heuristic filter that decides whether a rendered Reddit string is English post/comment prose
/// worth sending to Apple's on-device Translation framework, while keeping UI chrome untouched.
public enum TranslationFilter {
    public enum TextSource: Sendable {
        /// Post body or comment body rendered via RedditTextKit.RichTextView or UITextView.
        case richBody
        /// Title or general UILabel / AttributedLabelRegular.
        case label
    }

    private static let uiChromeBlacklist: Set<String> = [
        "home", "popular", "watch", "latest", "news", "games", "explore", "inbox", "chat",
        "create", "search", "profile", "settings", "notifications", "activity", "messages",
        "share", "reply", "vote", "upvote", "downvote", "award", "save", "saved", "hide",
        "report", "block", "join", "joined", "follow", "following", "subscribe", "subscribed",
        "comments", "comment", "best", "top", "new", "hot", "rising", "controversial", "old",
        "sort by", "sort comments by", "add a comment", "promoted", "sponsored", "advertisement",
        "nsfw", "spoiler", "oc", "ama", "mod", "op", "pinned", "archived", "locked",
        "view all comments", "single comment thread", "more replies", "continue this thread",
        "load more comments", "collapse thread", "show more", "show less", "read more",
        "open in app", "copy text", "copy link", "crosspost", "edit", "delete", "cancel",
        "done", "close", "back", "next", "skip", "ok", "yes", "no", "retry", "refresh",
        "reddit", "moesreddit", "open moesreddit settings", "reddit ru + bark",
        "auto", "dark", "light", "system", "all", "today", "this week", "this month", "this year",
        "now", "just now", "online", "members", "visitors", "active", "posted by", "commented on",
        "replied to your comment", "replied to your post", "upvoted your comment", "upvoted your post",
        "community highlights", "related posts", "related answers", "ask reddit answers",
        "translate", "see original", "original"
    ]

    /// Returns true if the text should be automatically translated from English to Russian.
    public static func shouldTranslate(_ raw: String, source: TextSource = .label) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        // Already translated bilingual block marker
        if trimmed.contains("\n———\n") { return false }

        // Skip URLs, subreddits, usernames, hashtags, mentions
        let lower = trimmed.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("www.") {
            return false
        }
        if lower.hasPrefix("r/") || lower.hasPrefix("/r/") || lower.hasPrefix("u/") || lower.hasPrefix("/u/") {
            // Allow if it's a long sentence that merely starts with r/something ...
            if trimmed.count < 36 || trimmed.split(whereSeparator: \.isWhitespace).count < 5 {
                return false
            }
        }

        if uiChromeBlacklist.contains(lower) {
            return false
        }

        // Skip Reddit relative timestamps / counters like "12h", "3d", "4.5k", "12 mo. ago", "1,234"
        if isCounterOrTimestamp(lower) {
            return false
        }

        var latinCount = 0
        var cyrillicCount = 0
        var letterCount = 0

        for scalar in trimmed.unicodeScalars {
            let v = scalar.value
            if (0x0041...0x005A).contains(v) || (0x0061...0x007A).contains(v) {
                latinCount += 1
                letterCount += 1
            } else if (0x0400...0x04FF).contains(v) {
                cyrillicCount += 1
                letterCount += 1
            } else if CharacterSet.letters.contains(scalar) {
                letterCount += 1
            }
        }

        guard letterCount > 0, latinCount > 0 else { return false }

        // Skip text that is already primarily Russian/Cyrillic
        let cyrillicRatio = Double(cyrillicCount) / Double(letterCount)
        if cyrillicRatio >= 0.25 {
            return false
        }

        // Require mostly Latin script (avoid translating Japanese/Chinese/etc. with occasional English terms)
        let latinRatio = Double(latinCount) / Double(letterCount)
        if latinRatio < 0.55 {
            return false
        }

        let words = trimmed.split(whereSeparator: { $0.isWhitespace || $0.isNewline })
        let wordCount = words.count

        switch source {
        case .richBody:
            // Post bodies & comments can be short ("Thanks a lot!", "Same here", "This is awesome")
            if trimmed.count < 6 { return false }
            if wordCount == 1 && trimmed.count < 10 { return false }
            return latinCount >= 4
        case .label:
            // Labels include post titles + UI chrome; be stricter to avoid translating menus/tabs
            if trimmed.count < 16 { return false }
            if wordCount < 3 { return false }
            if latinCount < 10 { return false }
            // Skip "12.4k members", "345 comments", "5 hr. ago", "Sorted by Best"
            if lower.hasSuffix(" ago") && wordCount <= 4 { return false }
            if (lower.hasSuffix(" comments") || lower.hasSuffix(" replies") || lower.hasSuffix(" members") || lower.hasSuffix(" upvotes")) && wordCount <= 3 {
                return false
            }
            if lower.hasPrefix("posted by ") && wordCount <= 4 { return false }
            return true
        }
    }

    /// Formats the final display text based on user display mode.
    public static func formatOutput(
        original: String,
        translated: String,
        bilingual: Bool
    ) -> String {
        let cleanTranslated = translated.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTranslated.isEmpty else { return original }
        if !bilingual {
            return cleanTranslated
        }
        if cleanTranslated.caseInsensitiveCompare(original.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame {
            return original
        }
        return "\(cleanTranslated)\n———\n\(original)"
    }

    private static func isCounterOrTimestamp(_ lower: String) -> Bool {
        // Matches: "5m", "12h", "3d", "2w", "1y", "14.2k", "99+", "12:34", "2026-12-19", "4mo"
        var hasLetter = false
        var hasDigit = false
        for ch in lower {
            if ch.isNumber { hasDigit = true }
            else if ch.isLetter { hasLetter = true }
        }
        if !hasLetter { return true }
        if hasDigit && lower.count <= 10 {
            let compact = lower.replacingOccurrences(of: " ", with: "")
            let suffixes = ["s", "m", "h", "d", "w", "mo", "yr", "y", "k", "m+", "k+", "min", "hr", "hrs", "ago"]
            for s in suffixes where compact.hasSuffix(s) {
                let prefix = compact.dropLast(s.count)
                if !prefix.isEmpty && prefix.allSatisfy({ $0.isNumber || $0 == "." || $0 == "," || $0 == "•" || $0 == "·" }) {
                    return true
                }
            }
        }
        return false
    }
}
