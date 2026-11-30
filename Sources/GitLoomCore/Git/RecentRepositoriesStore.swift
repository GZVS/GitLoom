import Foundation

/// Persists recently opened local repository paths in `UserDefaults`.
public final class RecentRepositoriesStore: @unchecked Sendable {
    private let defaults: UserDefaults
    private let storageKey: String
    private let maxEntries: Int
    private let lock = NSLock()

    public init(
        suiteName: String? = nil,
        storageKey: String = "GitLoom.recentRepositoryPaths",
        maxEntries: Int = 10
    ) {
        if let suiteName, let suiteDefaults = UserDefaults(suiteName: suiteName) {
            self.defaults = suiteDefaults
        } else {
            self.defaults = .standard
        }
        self.storageKey = storageKey
        self.maxEntries = max(1, maxEntries)
    }

    public func loadPaths() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return defaults.stringArray(forKey: storageKey) ?? []
    }

    public func recordOpenedPath(_ path: String) {
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        lock.lock()
        defer { lock.unlock() }
        var current = defaults.stringArray(forKey: storageKey) ?? []
        current.removeAll { $0 == standardized }
        current.insert(standardized, at: 0)
        if current.count > maxEntries {
            current = Array(current.prefix(maxEntries))
        }
        defaults.set(current, forKey: storageKey)
    }

    public func removePath(_ path: String) {
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        lock.lock()
        defer { lock.unlock() }
        var current = defaults.stringArray(forKey: storageKey) ?? []
        current.removeAll { $0 == standardized || $0 == path }
        defaults.set(current, forKey: storageKey)
    }

    public func clear() {
        lock.lock()
        defer { lock.unlock() }
        defaults.removeObject(forKey: storageKey)
    }
}
