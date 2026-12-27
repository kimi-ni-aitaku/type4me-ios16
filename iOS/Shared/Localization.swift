import Foundation

/// Interface language shared by the app and keyboard.
/// Cached in memory so `L(zh, en)` costs a single atomic/lock-free read
/// instead of instantiating `UserDefaults(suiteName:)` on every string lookup.
enum AppLanguage: String, CaseIterable, Identifiable {
    case zh
    case en

    static let storageKey = "tf_language"
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cachedOverride: AppLanguage??

    var id: String { rawValue }

    var displayName: String {
        self == .zh ? "中文" : "English"
    }

    static var systemDefault: AppLanguage {
        (Locale.preferredLanguages.first ?? "en").hasPrefix("zh") ? .zh : .en
    }

    /// Re-reads the stored language override from App Group defaults.
    /// Called on app foreground and keyboard appearance.
    static func reload() {
        let value = SharedContainer.defaults?.string(forKey: storageKey).flatMap(AppLanguage.init(rawValue:))
        lock.lock()
        cachedOverride = .some(value)
        lock.unlock()
    }

    /// nil means "follow the system".
    static var override: AppLanguage? {
        get {
            lock.lock()
            if let cached = cachedOverride {
                lock.unlock()
                return cached
            }
            lock.unlock()
            let value = SharedContainer.defaults?.string(forKey: storageKey).flatMap(AppLanguage.init(rawValue:))
            lock.lock()
            cachedOverride = .some(value)
            lock.unlock()
            return value
        }
        set {
            if let newValue {
                SharedContainer.defaults?.set(newValue.rawValue, forKey: storageKey)
            } else {
                SharedContainer.defaults?.removeObject(forKey: storageKey)
            }
            lock.lock()
            cachedOverride = .some(newValue)
            lock.unlock()
        }
    }

    static var current: AppLanguage { override ?? systemDefault }

    var locale: Locale { Locale(identifier: self == .zh ? "zh_CN" : "en_US") }
}

@inline(__always)
func L(_ zh: String, _ en: String) -> String {
    AppLanguage.current == .zh ? zh : en
}
