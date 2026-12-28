import Foundation

/// One dictation mode stored in the shared App Group library.
struct ModeDefinition: Codable, Identifiable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        case intelliSense
        case quick
        case formalWriting
        case translation = "translateEnglish"
        case agentMode
        case custom
    }

    var id: String
    var kind: Kind
    var name: String?
    var prompt: String = ""
    var onKeyboard: Bool
    var targetLanguage: String?
    var punctuation: String?
    var shortTextExemption: Int?

    var translationTarget: TranslationLanguage {
        targetLanguage.flatMap(TranslationLanguage.init(rawValue:)) ?? .english
    }

    var isBuiltIn: Bool { kind != .custom }

    var displayName: String {
        if let name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return name }
        return Self.builtInName(kind, target: translationTarget)
    }

    static func builtInName(_ kind: Kind, target: TranslationLanguage) -> String {
        guard kind == .translation else { return builtInName(kind) }
        return builtInName(kind) + " · " + target.shortTag
    }

    static func builtInName(_ kind: Kind) -> String {
        switch kind {
        case .intelliSense: return L("智能感知", "Intelli Sense")
        case .quick: return L("快速", "Quick")
        case .formalWriting: return L("语音润色", "Voice Polish")
        case .translation: return L("翻译", "Translate")
        case .agentMode: return L("代办", "Handle It")
        case .custom: return L("自定义模式", "Custom Mode")
        }
    }

    static func builtIn(_ kind: Kind, onKeyboard: Bool = true) -> ModeDefinition {
        ModeDefinition(id: kind.rawValue, kind: kind, name: nil, onKeyboard: onKeyboard)
    }
}

/// Shared mode library with in-memory caching invalidated on write or explicit reload.
enum ModeLibrary {
    private static let key = "modes.v1"
    private static let genKey = "modes.v1.gen"
    private static let migrationKey = "modes.intelliSenseAdded"
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cachedModes: [ModeDefinition]?
    nonisolated(unsafe) private static var cachedByID: [String: ModeDefinition] = [:]
    nonisolated(unsafe) private static var cachedGen: Int = -1

    static let defaults: [ModeDefinition] = [
        .builtIn(.intelliSense),
        .builtIn(.quick),
        .builtIn(.translation),
        .builtIn(.agentMode),
        .builtIn(.formalWriting, onKeyboard: false),
    ]

    static func invalidateCache() {
        lock.lock()
        cachedModes = nil
        cachedByID.removeAll(keepingCapacity: true)
        cachedGen = -1
        lock.unlock()
    }

    static func addIntelliSenseIfNeeded() {
        guard let store = SharedContainer.defaults, !store.bool(forKey: migrationKey) else { return }
        store.set(true, forKey: migrationKey)
        guard store.data(forKey: key) != nil else { return }
        var modes = all
        var intelli = modes.first { $0.kind == .intelliSense } ?? .builtIn(.intelliSense)
        modes.removeAll { $0.kind == .intelliSense }
        intelli.onKeyboard = true
        modes.insert(intelli, at: 0)
        if let polish = modes.firstIndex(where: { $0.kind == .formalWriting && $0.onKeyboard }) {
            modes[polish].onKeyboard = false
        }
        all = modes
    }

    static var all: [ModeDefinition] {
        get {
            // Generation counter auto-invalidates cache across App <-> Keyboard processes
            // whenever either process updates modes (e.g. changing translation target language).
            let currentGen = SharedContainer.defaults?.integer(forKey: genKey) ?? 0
            lock.lock()
            if let cached = cachedModes, cachedGen == currentGen {
                lock.unlock()
                return cached
            }
            lock.unlock()

            let resolved: [ModeDefinition]
            if let data = SharedContainer.defaults?.data(forKey: key),
               let decoded = try? JSONDecoder().decode([StoredMode].self, from: data) {
                resolved = repaired(decoded.compactMap(\.mode))
            } else {
                resolved = defaults
            }
            storeCache(resolved, gen: currentGen)
            return resolved
        }
        set {
            let clean = repaired(newValue)
            let nextGen = (SharedContainer.defaults?.integer(forKey: genKey) ?? 0) &+ 1
            if let data = try? JSONEncoder().encode(clean) {
                SharedContainer.defaults?.set(data, forKey: key)
                SharedContainer.defaults?.set(nextGen, forKey: genKey)
            }
            storeCache(clean, gen: nextGen)
            DarwinNotifier.post(DarwinName.configChanged)
        }
    }

    static var keyboardModes: [ModeDefinition] { all.filter(\.onKeyboard) }

    static func definition(for id: String) -> ModeDefinition? {
        _ = all
        lock.lock()
        let def = cachedByID[id]
        lock.unlock()
        return def
    }

    private static func storeCache(_ modes: [ModeDefinition], gen: Int) {
        let map = Dictionary(uniqueKeysWithValues: modes.map { ($0.id, $0) })
        lock.lock()
        cachedModes = modes
        cachedByID = map
        cachedGen = gen
        lock.unlock()
    }

    private static func repaired(_ modes: [ModeDefinition]) -> [ModeDefinition] {
        var seen = Set<String>()
        var result = modes.filter { seen.insert($0.id).inserted }
        for builtIn in defaults where !seen.contains(builtIn.id) {
            var restored = builtIn
            restored.onKeyboard = false
            result.append(restored)
        }
        if !result.contains(where: \.onKeyboard),
           let idx = result.firstIndex(where: { $0.kind == .quick }) {
            result[idx].onKeyboard = true
        }
        return result
    }
}

private struct StoredMode: Decodable {
    let mode: ModeDefinition?
    init(from decoder: Decoder) throws { mode = try? ModeDefinition(from: decoder) }
}

/// Stable ID reference to a mode across IPC, keyboard, and history.
struct DictationMode: RawRepresentable, Hashable, Codable, Identifiable, Sendable {
    let rawValue: String

    init?(rawValue: String) {
        guard !rawValue.isEmpty else { return nil }
        self.rawValue = rawValue
    }

    init(_ definition: ModeDefinition) { rawValue = definition.id }
    private init(id: String) { rawValue = id }

    static let intelliSense = DictationMode(id: ModeDefinition.Kind.intelliSense.rawValue)
    static let quick = DictationMode(id: ModeDefinition.Kind.quick.rawValue)
    static let formalWriting = DictationMode(id: ModeDefinition.Kind.formalWriting.rawValue)
    static let translation = DictationMode(id: ModeDefinition.Kind.translation.rawValue)
    static let agentMode = DictationMode(id: ModeDefinition.Kind.agentMode.rawValue)

    var id: String { rawValue }
    var definition: ModeDefinition? { ModeLibrary.definition(for: rawValue) }
    var kind: ModeDefinition.Kind { definition?.kind ?? ModeDefinition.Kind(rawValue: rawValue) ?? .custom }
    var usesLLM: Bool { kind != .quick }

    var title: String {
        if let definition { return definition.displayName }
        if let kind = ModeDefinition.Kind(rawValue: rawValue), kind != .custom {
            return ModeDefinition.builtInName(kind)
        }
        return L("已删除的模式", "Deleted Mode")
    }

    var processingLabel: String {
        switch kind {
        case .intelliSense: return L("整理中", "Polishing")
        case .quick: return L("识别中", "Recognizing")
        case .formalWriting: return L("润色中", "Polishing")
        case .translation: return L("翻译中", "Translating")
        case .agentMode: return L("处理中", "Handling")
        case .custom: return L("处理中", "Processing")
        }
    }

    static var keyboardOrder: [DictationMode] { ModeLibrary.keyboardModes.map(DictationMode.init) }
    static var allModes: [DictationMode] { ModeLibrary.all.map(DictationMode.init) }
}

extension TranslationLanguage {
    var shortTag: String {
        switch self {
        case .simplifiedChinese: return L("简中", "ZH")
        case .traditionalChinese: return L("繁中", "ZH-TW")
        case .brazilianPortuguese: return "PT"
        default: return rawValue.uppercased()
        }
    }
}
