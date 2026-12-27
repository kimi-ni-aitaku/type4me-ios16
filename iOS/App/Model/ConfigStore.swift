import Foundation
import Security
import Type4MeTransferCore

/// Speech services and text models, synced from Mac or entered on iPhone.
/// Cached in memory (zero `SecItemCopyMatching` per keystroke/redraw) and stored
/// atomically via `SecItemUpdate` (never deleting existing keys before write).
enum ConfigStore {
    enum Kind: String {
        case asr, llm
    }

    private struct StoredBundle: Codable, Equatable {
        var activeASR: Type4MeTransferPayload.Endpoint?
        var activeLLM: Type4MeTransferPayload.Endpoint?
        var asrProfiles: [Type4MeTransferPayload.Endpoint] = []
        var llmProfiles: [Type4MeTransferPayload.Endpoint] = []
    }

    struct ImportMeta: Codable, Equatable {
        var sourceName: String?
        var importedAt: Date
        var editedAt: Date?
    }

    struct ImportSelection: Equatable {
        var asrs: Set<String>
        var activeASR: String?
        var llms: Set<String>
        var activeLLM: String?
        var modes: Set<String>
        var hotwords: Bool
        var snippets: Bool
        var textOutput: Bool

        init(all payload: Type4MeTransferPayload) {
            asrs = Set(payload.allASRs.map(\.provider))
            activeASR = payload.allASRs.first?.provider
            llms = Set(payload.allLLMs.map(\.provider))
            activeLLM = payload.allLLMs.first?.provider
            modes = Set((payload.modes ?? []).map(\.id))
            hotwords = !(payload.hotwords ?? []).isEmpty
            snippets = !(payload.snippets ?? []).isEmpty
            textOutput = payload.textOutput != nil
        }

        var isEmpty: Bool { asrs.isEmpty && llms.isEmpty && modes.isEmpty && !hotwords && !snippets && !textOutput }
    }

    private static let service = "com.type4me.ios.endpoints"
    private static let bundleAccount = "endpoints.v2"
    private static let metaKey = "importMeta"

    private static let lock = NSLock()
    nonisolated(unsafe) private static var cachedBundle: StoredBundle?
    nonisolated(unsafe) private static var cachedMeta: ImportMeta??

    // MARK: - Reads (In-Memory Cached)

    static var asr: Type4MeTransferPayload.Endpoint? { loadBundle().activeASR }
    static var llm: Type4MeTransferPayload.Endpoint? { loadBundle().activeLLM }

    static func active(_ kind: Kind) -> Type4MeTransferPayload.Endpoint? {
        kind == .asr ? asr : llm
    }

    static func profiles(_ kind: Kind) -> [Type4MeTransferPayload.Endpoint] {
        let bundle = loadBundle()
        let list = kind == .asr ? bundle.asrProfiles : bundle.llmProfiles
        if !list.isEmpty { return list }
        return active(kind).map { [$0] } ?? []
    }

    static var llmProfiles: [Type4MeTransferPayload.Endpoint] { profiles(.llm) }

    static func profile(for provider: String, kind: Kind = .llm) -> Type4MeTransferPayload.Endpoint? {
        profiles(kind).first { $0.provider == provider }
    }

    static var meta: ImportMeta? {
        lock.lock()
        if let cached = cachedMeta {
            lock.unlock()
            return cached
        }
        lock.unlock()
        let decoded = UserDefaults.standard.data(forKey: metaKey)
            .flatMap { try? JSONDecoder().decode(ImportMeta.self, from: $0) }
        lock.lock()
        cachedMeta = .some(decoded)
        lock.unlock()
        return decoded
    }

    // MARK: - Writes (Atomic Update + Cache Invalidation)

    static func save(_ payload: Type4MeTransferPayload) throws {
        try save(payload, selection: ImportSelection(all: payload))
    }

    static func save(_ payload: Type4MeTransferPayload, selection: ImportSelection) throws {
        var bundle = loadBundle()
        let asrs = payload.allASRs.filter { selection.asrs.contains($0.provider) }
        let llms = payload.allLLMs.filter { selection.llms.contains($0.provider) }

        apply(asrs, active: selection.activeASR, to: &bundle.asrProfiles, activeSlot: &bundle.activeASR)
        apply(llms, active: selection.activeLLM, to: &bundle.llmProfiles, activeSlot: &bundle.activeLLM)

        try persist(bundle)
        if !asrs.isEmpty || !llms.isEmpty {
            saveMeta(ImportMeta(sourceName: payload.sourceName, importedAt: Date()))
        }
        refreshSharedFlags()
    }

    static func save(_ endpoint: Type4MeTransferPayload.Endpoint, as kind: Kind) throws {
        var bundle = loadBundle()
        if kind == .asr {
            bundle.activeASR = endpoint
            upsert(endpoint, into: &bundle.asrProfiles)
        } else {
            bundle.activeLLM = endpoint
            upsert(endpoint, into: &bundle.llmProfiles)
        }
        try persist(bundle)
        var current = self.meta ?? ImportMeta(sourceName: nil, importedAt: Date())
        current.editedAt = Date()
        saveMeta(current)
        refreshSharedFlags()
    }

    static func remove(_ kind: Kind) {
        var bundle = loadBundle()
        if kind == .asr {
            if let provider = bundle.activeASR?.provider {
                bundle.asrProfiles.removeAll { $0.provider == provider }
            }
            bundle.activeASR = nil
        } else {
            if let provider = bundle.activeLLM?.provider {
                bundle.llmProfiles.removeAll { $0.provider == provider }
            }
            bundle.activeLLM = nil
        }
        try? persist(bundle)
        if bundle.activeASR == nil, bundle.activeLLM == nil {
            saveMeta(nil)
        }
        refreshSharedFlags()
    }

    static func clearAll() {
        SecItemDelete(query(account: bundleAccount) as CFDictionary)
        for legacy in ["asr", "llm", "asr.profiles", "llm.profiles"] {
            SecItemDelete(query(account: legacy) as CFDictionary)
        }
        lock.lock()
        cachedBundle = StoredBundle()
        lock.unlock()
        saveMeta(nil)
        refreshSharedFlags()
    }

    static func refreshSharedFlags() {
        SharedSettings.asrConfigured = asr.flatMap(PhoneASR.config(for:)) != nil
        SharedSettings.llmConfigured = llm.flatMap(LLMEndpointConfig.init(endpoint:)) != nil
        DarwinNotifier.post(DarwinName.configChanged)
    }

    // MARK: - Private Helpers

    private static func apply(
        _ incoming: [Type4MeTransferPayload.Endpoint],
        active: String?,
        to list: inout [Type4MeTransferPayload.Endpoint],
        activeSlot: inout Type4MeTransferPayload.Endpoint?
    ) {
        for item in incoming { upsert(item, into: &list) }
        if let picked = incoming.first(where: { $0.provider == active }) ?? incoming.first {
            activeSlot = picked
        }
    }

    private static func upsert(_ endpoint: Type4MeTransferPayload.Endpoint, into list: inout [Type4MeTransferPayload.Endpoint]) {
        list.removeAll { $0.provider == endpoint.provider }
        list.append(endpoint)
    }

    private static func saveMeta(_ value: ImportMeta?) {
        if let value, let data = try? JSONEncoder().encode(value) {
            UserDefaults.standard.set(data, forKey: metaKey)
        } else {
            UserDefaults.standard.removeObject(forKey: metaKey)
        }
        lock.lock()
        cachedMeta = .some(value)
        lock.unlock()
    }

    private static func loadBundle() -> StoredBundle {
        lock.lock()
        if let cached = cachedBundle {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let resolved: StoredBundle
        if let data = readKeychainData(account: bundleAccount),
           let decoded = try? JSONDecoder().decode(StoredBundle.self, from: data) {
            resolved = decoded
        } else {
            // Migrate seamlessly from legacy 4-item Keychain layout.
            let legacy = StoredBundle(
                activeASR: readKeychainJSON(Type4MeTransferPayload.Endpoint.self, account: "asr"),
                activeLLM: readKeychainJSON(Type4MeTransferPayload.Endpoint.self, account: "llm"),
                asrProfiles: readKeychainJSON([Type4MeTransferPayload.Endpoint].self, account: "asr.profiles") ?? [],
                llmProfiles: readKeychainJSON([Type4MeTransferPayload.Endpoint].self, account: "llm.profiles") ?? []
            )
            if legacy.activeASR != nil || legacy.activeLLM != nil || !legacy.asrProfiles.isEmpty || !legacy.llmProfiles.isEmpty {
                try? writeKeychainData(JSONEncoder().encode(legacy), account: bundleAccount)
            }
            resolved = legacy
        }

        lock.lock()
        cachedBundle = resolved
        lock.unlock()
        return resolved
    }

    private static func persist(_ bundle: StoredBundle) throws {
        let data = try JSONEncoder().encode(bundle)
        try writeKeychainData(data, account: bundleAccount)
        lock.lock()
        cachedBundle = bundle
        lock.unlock()
    }

    private static func query(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    private static func writeKeychainData(_ data: Data, account: String) throws {
        let base = query(account: account)
        let update: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = SecItemUpdate(base as CFDictionary, update as CFDictionary)
        if status == errSecSuccess { return }
        if status == errSecItemNotFound {
            var item = base
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let addStatus = SecItemAdd(item as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw NSError(domain: NSOSStatusErrorDomain, code: Int(addStatus))
            }
            return
        }
        throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
    }

    private static func readKeychainData(account: String) -> Data? {
        var req = query(account: account)
        req[kSecReturnData as String] = true
        req[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(req as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    private static func readKeychainJSON<T: Decodable>(_ type: T.Type, account: String) -> T? {
        guard let data = readKeychainData(account: account) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}

enum ProviderNames {
    static func asr(_ id: String) -> String { PhoneASR.name(id) }
    static func llm(_ id: String) -> String { LLMProvider(rawValue: id)?.displayName ?? id }
}

/// Settings › Text Output, backed by the Mac-compatible keys read by `TextOutputFormatter`.
enum TextOutputSettings {
    static let trailingPunctuationKey = "tf_stripTrailingPunctuation"

    static var cjkSpacing: CJKSpacingMode {
        get { CJKSpacingMode.current() }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: CJKSpacingMode.storageKey) }
    }

    static var trailingPunctuation: TrailingPunctuationMode {
        get { UserDefaults.standard.string(forKey: trailingPunctuationKey).flatMap(TrailingPunctuationMode.init(rawValue:)) ?? .off }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: trailingPunctuationKey) }
    }

    static var cornerQuotes: Bool {
        get { UserDefaults.standard.object(forKey: CornerQuotePreference.storageKey) as? Bool ?? CornerQuotePreference.defaultValue }
        set { UserDefaults.standard.set(newValue, forKey: CornerQuotePreference.storageKey) }
    }

    static func apply(_ synced: Type4MeTransferPayload.TextOutput) {
        if let mode = synced.cjkSpacing.flatMap(CJKSpacingMode.init(rawValue:)) { cjkSpacing = mode }
        if let mode = synced.trailingPunctuation.flatMap(TrailingPunctuationMode.init(rawValue:)) { trailingPunctuation = mode }
        if let on = synced.cornerQuotes { cornerQuotes = on }
    }

    static func format(_ text: String, mode: ModeDefinition?) -> String {
        let punctuation = mode?.punctuation.flatMap(ModePunctuationMode.init(rawValue:)) ?? .inherit
        return TextOutputFormatter.format(text, options: .current(modePunctuation: punctuation))
    }

    static func name(_ mode: CJKSpacingMode) -> String {
        switch mode {
        case .pangu: return L("开启", "On")
        case .off: return L("关闭", "Off")
        case .remove: return L("移除空格", "Remove Spaces")
        }
    }

    static func name(_ mode: TrailingPunctuationMode) -> String {
        switch mode {
        case .off: return L("不去掉", "Off")
        case .period: return L("去掉句号", "Periods Only")
        case .all: return L("去掉所有标点", "All Punctuation")
        }
    }

    static func name(_ mode: ModePunctuationMode) -> String {
        switch mode {
        case .inherit: return L("跟随文本输出设置", "Follow Text Output")
        case .preserve: return L("保留全部标点", "Keep All Punctuation")
        case .stripTrailing: return L("去掉句末标点", "Remove Trailing Punctuation")
        case .questionsAndExclamationsOnly: return L("仅保留问号和感叹号", "Keep Only ? and !")
        case .removeAll: return L("去掉全部标点", "Remove All Punctuation")
        }
    }

    static func summary(_ synced: Type4MeTransferPayload.TextOutput) -> String {
        var parts: [String] = []
        if let mode = synced.cjkSpacing.flatMap(CJKSpacingMode.init(rawValue:)) {
            parts.append(L("盘古之白：", "Pangu spacing: ") + name(mode))
        }
        if let mode = synced.trailingPunctuation.flatMap(TrailingPunctuationMode.init(rawValue:)) {
            parts.append(L("句末标点：", "Trailing punctuation: ") + name(mode))
        }
        if synced.cornerQuotes == true { parts.append(L("『』代替‘’", "『』 for ‘’")) }
        return parts.joined(separator: L("，", ", "))
    }
}
