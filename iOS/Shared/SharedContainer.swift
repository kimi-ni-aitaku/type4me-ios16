import Foundation

/// Identifiers and cached storage shared by the app and keyboard extension.
/// All filesystem URLs and the App Group `UserDefaults` suite are resolved once
/// to avoid repeated `containermanagerd` XPC and `stat()` syscalls on hot paths.
enum SharedContainer {
    static let appGroupID: String = {
        Bundle.main.object(forInfoDictionaryKey: "T4MAppGroup") as? String
            ?? "group.com.type4me.ios"
    }()

    static let urlScheme: String = {
        (Bundle.main.object(forInfoDictionaryKey: "T4MURLScheme") as? String ?? "type4me").lowercased()
    }()

    /// Cached App Group container root. Resolved lazily once per process.
    static let url: URL? = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID)

    static let ipcDirectory: URL? = {
        guard let url else { return nil }
        let dir = url.appendingPathComponent("ipc", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    static let commandsDirectory: URL? = {
        guard let ipc = ipcDirectory else { return nil }
        let dir = ipc.appendingPathComponent("commands", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    static let libraryDirectory: URL? = {
        guard let url else { return nil }
        let dir = url.appendingPathComponent("Library", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    static let stateFile: URL? = ipcDirectory?.appendingPathComponent("state.json")
    static let telemetryFile: URL? = ipcDirectory?.appendingPathComponent("telemetry.shm")

    /// Single cached `UserDefaults` instance for the App Group.
    static let defaults: UserDefaults? = UserDefaults(suiteName: appGroupID)

    enum Link {
        static let startSession = URL(string: "\(urlScheme)://session?start=1")!
        static let settings = URL(string: "\(urlScheme)://settings")!
    }
}

/// Small cross-process flags stored in the App Group defaults.
enum SharedSettings {
    private enum Key {
        static let selectedMode = "selectedMode"
        static let llmConfigured = "llmConfigured"
        static let asrConfigured = "asrConfigured"
        static let keyboardLastSeen = "keyboardLastSeen"
        static let keyHaptics = "keyHaptics"
        static let keySounds = "keySounds"
        static let fullWidthPunctuation = "fullWidthPunctuation"
        static let intelliSenseContext = "intelliSenseContext"
        static let keyboardClipboard = "keyboardClipboard"
        static let alwaysShowKeyboardLiveText = "alwaysShowKeyboardLiveText"
    }

    static var alwaysShowKeyboardLiveText: Bool {
        get { SharedContainer.defaults?.bool(forKey: Key.alwaysShowKeyboardLiveText) ?? false }
        set { SharedContainer.defaults?.set(newValue, forKey: Key.alwaysShowKeyboardLiveText) }
    }

    static var keyboardClipboard: Bool {
        get { SharedContainer.defaults?.bool(forKey: Key.keyboardClipboard) ?? false }
        set { SharedContainer.defaults?.set(newValue, forKey: Key.keyboardClipboard) }
    }

    static var intelliSenseContext: Bool {
        get { SharedContainer.defaults?.object(forKey: Key.intelliSenseContext) as? Bool ?? true }
        set { SharedContainer.defaults?.set(newValue, forKey: Key.intelliSenseContext) }
    }

    static var keyHaptics: Bool {
        get { SharedContainer.defaults?.object(forKey: Key.keyHaptics) as? Bool ?? true }
        set { SharedContainer.defaults?.set(newValue, forKey: Key.keyHaptics) }
    }

    static var keySounds: Bool {
        get { SharedContainer.defaults?.object(forKey: Key.keySounds) as? Bool ?? true }
        set { SharedContainer.defaults?.set(newValue, forKey: Key.keySounds) }
    }

    static var fullWidthPunctuation: Bool? {
        get { SharedContainer.defaults?.object(forKey: Key.fullWidthPunctuation) as? Bool }
        set { SharedContainer.defaults?.set(newValue, forKey: Key.fullWidthPunctuation) }
    }

    static var selectedMode: DictationMode {
        get {
            let shown = DictationMode.keyboardOrder
            if let raw = SharedContainer.defaults?.string(forKey: Key.selectedMode),
               let mode = DictationMode(rawValue: raw), shown.contains(mode) {
                return mode
            }
            return shown.first ?? .quick
        }
        set { SharedContainer.defaults?.set(newValue.rawValue, forKey: Key.selectedMode) }
    }

    static var llmConfigured: Bool {
        get { SharedContainer.defaults?.bool(forKey: Key.llmConfigured) ?? false }
        set { SharedContainer.defaults?.set(newValue, forKey: Key.llmConfigured) }
    }

    static var asrConfigured: Bool {
        get { SharedContainer.defaults?.bool(forKey: Key.asrConfigured) ?? false }
        set { SharedContainer.defaults?.set(newValue, forKey: Key.asrConfigured) }
    }

    static var keyboardLastSeen: Date? {
        get { SharedContainer.defaults?.object(forKey: Key.keyboardLastSeen) as? Date }
        set { SharedContainer.defaults?.set(newValue, forKey: Key.keyboardLastSeen) }
    }
}
