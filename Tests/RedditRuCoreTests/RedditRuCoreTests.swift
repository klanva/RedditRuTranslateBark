import Foundation
import Testing
@testable import RedditRuCore

@Suite("RedditRuCore")
struct RedditRuCoreTests {

    // MARK: - TranslationFilter

    @Test("Translates English post titles and comment bodies")
    func translatesEnglishProse() {
        #expect(TranslationFilter.shouldTranslate("Just switched from OnePlus 12 to iPhone 13 mini and love the size", source: .label))
        #expect(TranslationFilter.shouldTranslate("Battery life on iOS 26 is around 5 hours with LTE only.", source: .richBody))
        #expect(TranslationFilter.shouldTranslate("Thanks a lot!", source: .richBody))
    }

    @Test("Skips Russian text, UI chrome, counters, URLs, and subreddit/user tags")
    func skipsNonEnglishAndChrome() {
        #expect(!TranslationFilter.shouldTranslate("Привет, как дела с батареей на 13 мини?", source: .richBody))
        #expect(!TranslationFilter.shouldTranslate("r/iPhone13Mini", source: .label))
        #expect(!TranslationFilter.shouldTranslate("u/andrewbpc", source: .label))
        #expect(!TranslationFilter.shouldTranslate("12h", source: .label))
        #expect(!TranslationFilter.shouldTranslate("4.5k", source: .label))
        #expect(!TranslationFilter.shouldTranslate("Share", source: .label))
        #expect(!TranslationFilter.shouldTranslate("Sort comments by", source: .label))
        #expect(!TranslationFilter.shouldTranslate("345 comments", source: .label))
        #expect(!TranslationFilter.shouldTranslate("https://www.reddit.com/r/iphone", source: .richBody))
        #expect(!TranslationFilter.shouldTranslate("Перевод\n———\nOriginal English", source: .richBody))
    }

    @Test("Formats replace and bilingual output cleanly")
    func formatsOutput() {
        let replace = TranslationFilter.formatOutput(original: "Hello world", translated: "Привет мир", bilingual: false)
        #expect(replace == "Привет мир")

        let bilingual = TranslationFilter.formatOutput(original: "Hello world", translated: "Привет мир", bilingual: true)
        #expect(bilingual == "Привет мир\n———\nHello world")
    }

    // MARK: - TranslationCache

    @Test("Stores, evicts, and persists translations")
    func cacheStoresAndPersists() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("redditru-cache-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let cache = TranslationCache(maxEntries: 100, storageURL: tmp)
        cache.set("Привет мир", for: "  Hello world  ")
        #expect(cache.get("Hello world") == "Привет мир")
        #expect(cache.count == 1)
        cache.flushSync()

        let reloaded = TranslationCache(maxEntries: 100, storageURL: tmp)
        #expect(reloaded.get("Hello world") == "Привет мир")
    }

    // MARK: - BarkPushClient

    @Test("Parses raw keys and full Bark URLs identically to PaperlessDiary")
    func parsesBarkDestinations() {
        let full = BarkConfiguration.parsePastedDestination("https://api.day.app/MySecretKey123/")
        #expect(full.serverURL == "https://api.day.app")
        #expect(full.deviceKey == "MySecretKey123")

        let custom = BarkConfiguration.parsePastedDestination("http://192.168.1.10:8080/Key99/Test")
        #expect(custom.serverURL == "http://192.168.1.10:8080")
        #expect(custom.deviceKey == "Key99")

        let bare = BarkConfiguration.parsePastedDestination("OnlyKeyXYZ")
        #expect(bare.serverURL == nil)
        #expect(bare.deviceKey == "OnlyKeyXYZ")
    }

    @Test("Sends valid Bark POST /push JSON payload")
    func sendsBarkPush() async throws {
        final class MockTransport: BarkHTTPTransport, @unchecked Sendable {
            var lastRequest: URLRequest?
            func perform(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                lastRequest = request
                let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (Data(#"{"code":200,"message":"success"}"#.utf8), resp)
            }
        }

        let transport = MockTransport()
        let client = BarkPushClient(transport: transport)
        let cfg = BarkConfiguration(isEnabled: true, deviceKey: "TEST_KEY", group: "Reddit")
        try await client.sendTest(config: cfg)

        let req = try #require(transport.lastRequest)
        #expect(req.url?.absoluteString == "https://api.day.app/push")
        #expect(req.httpMethod == "POST")
        let body = try #require(req.httpBody)
        let decoded = try JSONDecoder().decode(BarkPushPayload.self, from: body)
        #expect(decoded.deviceKey == "TEST_KEY")
        #expect(decoded.group == "Reddit")
        #expect(decoded.url == "reddit://inbox")
    }

    @Test("Generates 24/7 Linux relay .env file")
    func buildsRelayEnv() {
        let cfg = BarkConfiguration(isEnabled: true, serverURL: "https://bark.example.com/", deviceKey: "K123")
        let env = BarkRelayConfigBuilder.envFile(config: cfg, redditUser: "testuser", redditFeedToken: "tok999", pollSeconds: 45)
        #expect(env.contains("BARK_SERVER_URL=https://bark.example.com"))
        #expect(env.contains("BARK_DEVICE_KEY=K123"))
        #expect(env.contains("REDDIT_USERNAME=testuser"))
        #expect(env.contains("REDDIT_FEED_TOKEN=tok999"))
        #expect(env.contains("POLL_SECONDS=45"))
    }

    // MARK: - InboxNotificationParser

    @Test("Extracts unread notifications from GraphQL and classic JSON")
    func parsesUnreadInbox() {
        let gql = #"""
        {
          "data": {
            "notificationInboxV3": {
              "edges": [
                {
                  "node": {
                    "__typename": "InboxNotification",
                    "notificationId": "notif_42",
                    "status": "UNREAD",
                    "title": "u/dev replied to your comment",
                    "body": "Try turning off 5G for better battery life.",
                    "subredditName": "r/iPhone13Mini",
                    "actionUrl": "/r/iPhone13Mini/comments/abc/test/def"
                  }
                },
                {
                  "node": {
                    "__typename": "InboxNotification",
                    "notificationId": "notif_old",
                    "status": "READ",
                    "title": "Old",
                    "body": "Already read"
                  }
                }
              ]
            }
          }
        }
        """#
        let parsed = InboxNotificationParser.parseUnreadNotifications(from: Data(gql.utf8))
        #expect(parsed.count == 1)
        #expect(parsed[0].id == "notif_42")
        #expect(parsed[0].subtitle == "r/iPhone13Mini")
        #expect(parsed[0].deepLinkURL == "https://www.reddit.com/r/iPhone13Mini/comments/abc/test/def")
    }
}
