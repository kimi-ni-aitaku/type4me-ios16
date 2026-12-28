import SwiftUI
import Type4MeTransferCore

enum ConnectionTest {
    enum State: Equatable {
        case idle, running, passed(ms: Int), failed(String)
    }
}

/// Settings › Speech Service (zero Keychain reads per keystroke; cancellable test task).
struct ASRSettingsView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var session: VoiceSession
    @Environment(\.dismiss) private var dismiss

    @State private var provider: ASRProvider
    @State private var values: [String: String]
    @State private var customInput: Set<String> = []
    @State private var test: ConnectionTest.State = .idle
    @State private var testTask: Task<Void, Never>?
    @State private var saveError: String?
    @State private var confirmRemove = false

    // Snapshotted once from cached ConfigStore to avoid Keychain work inside body.
    private let initialEndpoint: Type4MeTransferPayload.Endpoint?
    private let configuredProviders: Set<String>
    private static let hiddenKeys: Set<String> = ["boostingTableID"]
    private static let customTag = "_custom"

    init() {
        let saved = ConfigStore.asr
        initialEndpoint = saved
        configuredProviders = Set(ConfigStore.profiles(.asr).map(\.provider) + [saved?.provider].compactMap { $0 })
        let initialProvider = saved
            .flatMap { ASRProvider(rawValue: $0.provider) }
            .flatMap { PhoneASR.entry(for: $0) != nil ? $0 : nil } ?? .volcano
        _provider = State(initialValue: initialProvider)
        _values = State(initialValue: Self.defaultValues(for: initialProvider))
    }

    private static func defaultValues(for provider: ASRProvider) -> [String: String] {
        if let saved = ConfigStore.profile(for: provider.rawValue, kind: .asr) { return saved.fields }
        var result: [String: String] = [:]
        for field in PhoneASR.entry(for: provider)?.configType.credentialFields ?? [] where !field.defaultValue.isEmpty {
            result[field.key] = field.defaultValue
        }
        return result
    }

    private var entry: PhoneASR.Entry? { PhoneASR.entry(for: provider) }
    private var allFields: [CredentialField] { entry?.configType.credentialFields ?? [] }

    private var effectiveValues: [String: String] {
        var result = values
        for field in allFields where result[field.key] == nil && !field.defaultValue.isEmpty {
            result[field.key] = field.defaultValue
        }
        return result
    }

    private var modeField: CredentialField? {
        allFields.first { $0.key == ASRRecognitionMode.credentialKey }
    }

    private var shownFields: [CredentialField] {
        guard let configType = entry?.configType else { return [] }
        let eff = effectiveValues
        var fields = configType.displayedCredentialFields(for: eff)
            .filter { $0.key != ASRRecognitionMode.credentialKey && !Self.hiddenKeys.contains($0.key) }
        if provider == .volcano {
            let legacy = VolcanoASRConfig.inferredAuthMode(in: eff) == VolcanoASRConfig.authModeLegacy
            fields = fields.filter { field in
                switch field.key {
                case "apiKey": return !legacy
                case "appKey", "accessKey": return legacy
                default: return true
                }
            }
        }
        return fields
    }

    private var endpoint: Type4MeTransferPayload.Endpoint {
        let cleaned = effectiveValues
            .mapValues { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.value.isEmpty }
        return .init(provider: provider.rawValue, fields: cleaned)
    }

    private var isComplete: Bool {
        let fields = endpoint.fields
        let required = shownFields.filter { field in
            if provider == .volcano, ["apiKey", "appKey", "accessKey"].contains(field.key) { return true }
            return !field.isOptional
        }
        return PhoneASR.config(for: endpoint) != nil
            && required.allSatisfy { !(fields[$0.key] ?? "").isEmpty }
    }

    private var isUnchanged: Bool { initialEndpoint == endpoint }

    private var configuredASRList: [ASRProvider] {
        PhoneASR.providers.filter { configuredProviders.contains($0.rawValue) }
    }

    private var otherASRList: [ASRProvider] {
        PhoneASR.providers.filter { !configuredProviders.contains($0.rawValue) }
    }

    var body: some View {
        Form {
            Section {
                Picker(L("服务商", "Provider"), selection: $provider) {
                    ProviderPickerItems(
                        configured: configuredASRList,
                        others: otherASRList
                    ) { (item: ASRProvider) in
                        Text(item.displayName).tag(item)
                    }
                }
                if let modeField {
                    Picker(modeField.label, selection: binding(for: modeField)) {
                        ForEach(modeField.options, id: \.value) { Text($0.label).tag($0.value) }
                    }
                    .pickerStyle(.segmented)
                }
            } header: {
                Text(L("识别引擎", "Speech Engine"))
            }

            if !shownFields.isEmpty {
                Section(L("凭据与参数", "Credentials")) {
                    ForEach(shownFields) { field in fieldRow(field) }
                }
            }

            Section {
                ConnectionTestCard(state: test, isEnabled: isComplete) { runTest() }
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())

            if initialEndpoint?.provider == provider.rawValue {
                Section {
                    Button(L("删除当前识别服务", "Remove Speech Service"), role: .destructive) { confirmRemove = true }
                }
            }
        }
        .editorialPage(title: L("语音识别服务", "Speech Service"))
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(L("保存", "Save")) { save() }
                    .disabled(!isComplete || isUnchanged)
            }
        }
        .t4OnChange(of: provider) { _, next in
            testTask?.cancel()
            test = .idle
            customInput = []
            values = Self.defaultValues(for: next)
        }
        .t4OnChange(of: values) { _, _ in
            if test != .idle {
                testTask?.cancel()
                test = .idle
            }
        }
        .onDisappear { testTask?.cancel() }
        .alert(L("保存失败", "Couldn't Save"), isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })) {
            Button(L("好", "OK"), role: .cancel) {}
        } message: {
            Text(saveError ?? "")
        }
        .alert(L("删除当前识别服务？", "Remove speech service?"), isPresented: $confirmRemove) {
            Button(L("删除", "Remove"), role: .destructive) {
                session.endSession(reason: L("已移除识别服务", "speech service removed"))
                ConfigStore.remove(.asr)
                model.configVersion += 1
                dismiss()
            }
            Button(L("取消", "Cancel"), role: .cancel) {}
        }
    }

    @ViewBuilder
    private func fieldRow(_ field: CredentialField) -> some View {
        let bind = binding(for: field)
        if !field.options.isEmpty && !customInput.contains(field.key) {
            let optionValues = Set(field.options.map(\.value))
            let isCustomVal = !bind.wrappedValue.isEmpty && !optionValues.contains(bind.wrappedValue)
            if isCustomVal {
                HStack {
                    Text(field.label).foregroundStyle(Ink.primary)
                    Spacer()
                    TextField(field.placeholder, text: bind)
                        .multilineTextAlignment(.trailing)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
            } else {
                Picker(field.label, selection: Binding(
                    get: { bind.wrappedValue },
                    set: { next in
                        if next == Self.customTag {
                            customInput.insert(field.key)
                            bind.wrappedValue = ""
                        } else {
                            bind.wrappedValue = next
                        }
                    }
                )) {
                    ForEach(field.options, id: \.value) { Text($0.label).tag($0.value) }
                    if field.allowCustomInput {
                        Text(L("自定义…", "Custom…")).tag(Self.customTag)
                    }
                }
            }
        } else if field.isSecure {
            SecretFieldRow(label: field.label, placeholder: field.placeholder, text: bind)
        } else if field.isMultiline {
            VStack(alignment: .leading, spacing: 4) {
                Text(field.label).font(.caption).foregroundStyle(Ink.secondary)
                TextEditor(text: bind)
                    .font(.system(size: 14, design: .monospaced))
                    .frame(minHeight: 84)
            }
            .padding(.vertical, 2)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Text(field.label).font(.caption).foregroundStyle(Ink.secondary)
                TextField(field.placeholder, text: bind)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            .padding(.vertical, 2)
        }
    }

    private func binding(for field: CredentialField) -> Binding<String> {
        Binding(
            get: { values[field.key] ?? field.defaultValue },
            set: { values[field.key] = $0 }
        )
    }

    private func runTest() {
        testTask?.cancel()
        let current = endpoint
        test = .running
        testTask = Task {
            let result = await PhoneASR.test(current)
            guard !Task.isCancelled else { return }
            test = result
        }
    }

    private func save() {
        do {
            try ConfigStore.save(endpoint, as: .asr)
            model.configVersion += 1
            if !AIConsent.isGranted, session.isActive {
                session.endSession(reason: L("识别服务商已变更，请重新授权", "Speech provider changed; consent required"))
                model.present(.aiConsent)
            } else if model.onboardingCompleted, model.micGranted, !session.isActive, AIConsent.isGranted {
                session.startSession(trigger: L("保存识别服务", "saved speech service"))
            }
            dismiss()
        } catch {
            saveError = error.localizedDescription
        }
    }
}

/// Settings › Text Model (clean provider switching, strict URL validation, cancellable test).
struct LLMSettingsView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var providerID: String
    @State private var apiKey: String
    @State private var modelName: String
    @State private var baseURL: String
    @State private var useCustomModel = false
    @State private var test: ConnectionTest.State = .idle
    @State private var testTask: Task<Void, Never>?
    @State private var saveError: String?
    @State private var confirmRemove = false

    private let initialEndpoint: Type4MeTransferPayload.Endpoint?
    private let configuredProviders: Set<String>
    private static let customTag = "_custom"

    init() {
        let saved = ConfigStore.llm
        initialEndpoint = saved
        configuredProviders = Set(ConfigStore.profiles(.llm).map(\.provider) + [saved?.provider].compactMap { $0 })
        let preset = LLMProviderPreset.preset(for: saved?.provider ?? LLMProvider.doubao.rawValue)
        let profile = ConfigStore.profile(for: preset.id, kind: .llm) ?? saved
        _providerID = State(initialValue: preset.id)
        _apiKey = State(initialValue: profile?.fields["apiKey"] ?? "")
        let initialModel = profile?.fields["model"] ?? preset.models.first ?? ""
        _modelName = State(initialValue: initialModel)
        _baseURL = State(initialValue: profile?.fields["baseURL"] ?? preset.baseURL)
        _useCustomModel = State(initialValue: !preset.models.isEmpty && !preset.models.contains(initialModel))
    }

    private var preset: LLMProviderPreset { LLMProviderPreset.preset(for: providerID) }

    private var effectiveBaseURL: String {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? preset.baseURL : trimmed
    }

    private var endpoint: Type4MeTransferPayload.Endpoint {
        preset.endpoint(apiKey: apiKey, model: modelName, baseURL: effectiveBaseURL)
    }

    private var hasValidURL: Bool {
        guard let url = URL(string: effectiveBaseURL),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty
        else { return false }
        return true
    }

    private var isComplete: Bool {
        hasValidURL
            && !modelName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (!apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || preset.isCustom)
    }

    private var isUnchanged: Bool { initialEndpoint == endpoint }

    private var configuredLLMList: [LLMProviderPreset] {
        LLMProviderPreset.all.filter { configuredProviders.contains($0.id) }
    }

    private var otherLLMList: [LLMProviderPreset] {
        LLMProviderPreset.all.filter { !configuredProviders.contains($0.id) }
    }

    var body: some View {
        Form {
            Section(L("处理模型", "Text Model")) {
                Picker(L("服务商", "Provider"), selection: $providerID) {
                    ProviderPickerItems(
                        configured: configuredLLMList,
                        others: otherLLMList
                    ) { (item: LLMProviderPreset) in
                        Text(item.name).tag(item.id)
                    }
                }

                if !preset.models.isEmpty && !useCustomModel {
                    Picker(L("模型", "Model"), selection: Binding(
                        get: { modelName },
                        set: { next in
                            if next == Self.customTag {
                                useCustomModel = true
                                modelName = ""
                            } else {
                                modelName = next
                            }
                        }
                    )) {
                        ForEach(preset.models, id: \.self) { Text($0).tag($0) }
                        Text(L("自定义模型…", "Custom Model…")).tag(Self.customTag)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(L("模型名称 / 接入点 ID", "Model / Endpoint ID"))
                                .font(.caption).foregroundStyle(Ink.secondary)
                            Spacer()
                            if !preset.models.isEmpty {
                                Button(L("选择预设", "Presets")) {
                                    useCustomModel = false
                                    modelName = preset.models.first ?? ""
                                }
                                .font(.caption.weight(.semibold))
                            }
                        }
                        TextField("doubao-seed / gemini-2.5-flash", text: $modelName)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                }
            }

            Section(L("凭据与地址", "Credentials & Endpoint")) {
                SecretFieldRow(label: "API Key", placeholder: "sk-...", text: $apiKey)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Base URL").font(.caption).foregroundStyle(Ink.secondary)
                    TextField(preset.baseURL.isEmpty ? "https://api.example.com/v1" : preset.baseURL, text: $baseURL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
            }

            Section {
                ConnectionTestCard(state: test, isEnabled: isComplete) { runTest() }
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())

            if initialEndpoint?.provider == providerID {
                Section {
                    Button(L("删除当前处理模型", "Remove Text Model"), role: .destructive) { confirmRemove = true }
                }
            }
        }
        .editorialPage(title: L("文本润色模型", "Text Model"))
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(L("保存", "Save")) { save() }
                    .disabled(!isComplete || isUnchanged)
            }
        }
        .t4OnChange(of: providerID) { _, nextID in
            testTask?.cancel()
            test = .idle
            let nextPreset = LLMProviderPreset.preset(for: nextID)
            if let saved = ConfigStore.profile(for: nextID, kind: .llm) {
                apiKey = saved.fields["apiKey"] ?? ""
                modelName = saved.fields["model"] ?? nextPreset.models.first ?? ""
                baseURL = saved.fields["baseURL"] ?? nextPreset.baseURL
            } else {
                apiKey = ""
                modelName = nextPreset.models.first ?? ""
                baseURL = nextPreset.baseURL
            }
            useCustomModel = !nextPreset.models.isEmpty && !nextPreset.models.contains(modelName)
        }
        .t4OnChange(of: apiKey + modelName + baseURL) { _, _ in
            if test != .idle {
                testTask?.cancel()
                test = .idle
            }
        }
        .onDisappear { testTask?.cancel() }
        .alert(L("保存失败", "Couldn't Save"), isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })) {
            Button(L("好", "OK"), role: .cancel) {}
        } message: {
            Text(saveError ?? "")
        }
        .alert(L("删除当前处理模型？", "Remove text model?"), isPresented: $confirmRemove) {
            Button(L("删除", "Remove"), role: .destructive) {
                ConfigStore.remove(.llm)
                model.configVersion += 1
                dismiss()
            }
            Button(L("取消", "Cancel"), role: .cancel) {}
        }
    }

    private func runTest() {
        testTask?.cancel()
        guard let cfg = LLMEndpointConfig(endpoint: endpoint) else { return }
        test = .running
        testTask = Task {
            let started = Date()
            do {
                _ = try await ChatClient(config: cfg).complete(system: nil, user: "Hi", timeout: 15)
                guard !Task.isCancelled else { return }
                test = .passed(ms: Int(Date().timeIntervalSince(started) * 1000))
            } catch {
                guard !Task.isCancelled else { return }
                test = .failed(error.localizedDescription)
            }
        }
    }

    private func save() {
        do {
            try ConfigStore.save(endpoint, as: .llm)
            model.configVersion += 1
            if !AIConsent.isGranted, model.session.isActive {
                model.session.endSession(reason: L("处理模型服务商已变更，请重新授权", "Text model provider changed; consent required"))
                model.present(.aiConsent)
            }
            dismiss()
        } catch {
            saveError = error.localizedDescription
        }
    }
}

// MARK: - Shared Form Primitives

private struct ProviderPickerItems<Item: Hashable, Label: View>: View {
    let configured: [Item]
    let others: [Item]
    @ViewBuilder var label: (Item) -> Label

    var body: some View {
        if !configured.isEmpty {
            Section(L("已配置", "Configured")) {
                ForEach(configured, id: \.self) { label($0) }
            }
            Section(L("更多服务商", "More Providers")) {
                ForEach(others, id: \.self) { label($0) }
            }
        } else {
            ForEach(others, id: \.self) { label($0) }
        }
    }
}

private struct SecretFieldRow: View {
    let label: String
    let placeholder: String
    @Binding var text: String
    @State private var revealed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption).foregroundStyle(Ink.secondary)
            HStack(spacing: 8) {
                Group {
                    if revealed {
                        TextField(placeholder, text: $text)
                    } else {
                        SecureField(placeholder, text: $text)
                    }
                }
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                Button { revealed.toggle() } label: {
                    Image(systemName: revealed ? "eye.slash" : "eye")
                        .font(.system(size: 14))
                        .foregroundStyle(Ink.secondary)
                        .frame(width: 44, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(revealed ? L("隐藏密钥", "Hide key") : L("显示密钥", "Show key"))
            }
        }
        .padding(.vertical, 2)
    }
}

private struct ConnectionTestCard: View {
    let state: ConnectionTest.State
    let isEnabled: Bool
    let action: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            Button(action: action) {
                HStack(spacing: 8) {
                    if state == .running {
                        ProgressView().tint(Ink.paper)
                    }
                    Text(state == .running ? L("正在测试连接…", "Testing Connection…") : L("测试连接", "Test Connection"))
                }
            }
            .buttonStyle(PrimaryInkButtonStyle(
                accent: isEnabled ? Ink.primary : Ink.surfaceMuted,
                foreground: isEnabled ? Ink.paper : Ink.tertiary
            ))
            .disabled(!isEnabled || state == .running)

            switch state {
            case .passed(let ms):
                Label(L("连接正常（\(ms) ms）", "Connected (\(ms) ms)"), systemImage: "checkmark.circle.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Ink.forest)
            case .failed(let msg):
                Text(msg)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Ink.vermilion)
                    .multilineTextAlignment(.center)
            case .idle, .running:
                EmptyView()
            }
        }
        .padding(.vertical, 4)
    }
}
