import Foundation

/// Thread-safe in-memory + disk-persisted translation cache (original English -> Russian).
/// Prevents re-translating posts and comments while scrolling and across app restarts.
public final class TranslationCache: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String: String] = [:]
    private var order: [String] = []
    private let maxEntries: Int
    private let storageURL: URL?
    private var isDirty = false
    private var pendingSave: DispatchWorkItem?
    private let ioQueue = DispatchQueue(label: "com.klanva.redditru.cache.io", qos: .utility)

    public init(maxEntries: Int = 2500, storageURL: URL? = nil) {
        self.maxEntries = max(100, maxEntries)
        self.storageURL = storageURL
        loadFromDisk()
    }

    public static func defaultStorageURL() -> URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("RedditRuTranslateCache.json")
    }

    public var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.count
    }

    public func get(_ original: String) -> String? {
        let key = normalizeKey(original)
        lock.lock()
        defer { lock.unlock() }
        return entries[key]
    }

    public func set(_ translated: String, for original: String) {
        let key = normalizeKey(original)
        guard !key.isEmpty, !translated.isEmpty else { return }

        lock.lock()
        if entries[key] == nil {
            order.append(key)
        }
        entries[key] = translated
        if order.count > maxEntries {
            let overflow = order.count - maxEntries
            for k in order.prefix(overflow) {
                entries.removeValue(forKey: k)
            }
            order.removeFirst(overflow)
        }
        isDirty = true
        lock.unlock()

        scheduleSave()
    }

    public func clear() {
        lock.lock()
        entries.removeAll()
        order.removeAll()
        isDirty = false
        pendingSave?.cancel()
        pendingSave = nil
        lock.unlock()

        if let url = storageURL {
            ioQueue.async {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    public func flushSync() {
        guard let url = storageURL else { return }
        lock.lock()
        guard isDirty else {
            lock.unlock()
            return
        }
        let snapshot = entries
        isDirty = false
        lock.unlock()

        if let data = try? JSONEncoder().encode(snapshot) {
            try? data.write(to: url, options: .atomic)
        }
    }

    private func normalizeKey(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func loadFromDisk() {
        guard let url = storageURL,
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([String: String].self, from: data) else {
            return
        }
        lock.lock()
        entries = decoded
        order = Array(decoded.keys)
        if order.count > maxEntries {
            let overflow = order.count - maxEntries
            for k in order.prefix(overflow) {
                entries.removeValue(forKey: k)
            }
            order.removeFirst(overflow)
        }
        lock.unlock()
    }

    private func scheduleSave() {
        guard storageURL != nil else { return }
        lock.lock()
        pendingSave?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.flushSync()
        }
        pendingSave = work
        lock.unlock()
        ioQueue.asyncAfter(deadline: .now() + 2.0, execute: work)
    }
}
