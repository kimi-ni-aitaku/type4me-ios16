import SwiftUI
import Type4MeTransferCore

@MainActor
final class ModeStore: ObservableObject {
    static let shared = ModeStore()

    @Published private(set) var modes: [ModeDefinition]
    private var configToken: DarwinNotifier.Token?

    private init() {
        ModeLibrary.addIntelliSenseIfNeeded()
        modes = ModeLibrary.all
        configToken = DarwinNotifier.shared.observe(DarwinName.configChanged) { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let latest = ModeLibrary.all
                if self.modes != latest {
                    self.modes = latest
                }
            }
        }
    }

    var keyboardCount: Int { modes.filter(\.onKeyboard).count }

    func update(_ mode: ModeDefinition) {
        if let idx = modes.firstIndex(where: { $0.id == mode.id }) {
            modes[idx] = mode
        } else {
            modes.append(mode)
        }
        persist()
    }

    func delete(id: String) {
        modes.removeAll { $0.id == id && !$0.isBuiltIn }
        persist()
    }

    func move(from source: IndexSet, to destination: Int) {
        modes.move(fromOffsets: source, toOffset: destination)
        persist()
    }

    @discardableResult
    func setOnKeyboard(_ on: Bool, id: String) -> Bool {
        guard let idx = modes.firstIndex(where: { $0.id == id }), modes[idx].onKeyboard != on else { return true }
        if !on, keyboardCount <= 1 { return false }
        modes[idx].onKeyboard = on
        persist()
        return true
    }

    func applySync(_ synced: [Type4MeTransferPayload.Mode]) {
        for item in synced {
            let kind = ModeDefinition.Kind(rawValue: item.kind) ?? .custom
            let id = kind == .custom ? item.id : kind.rawValue
            let prompt = item.prompt?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let idx = modes.firstIndex(where: { $0.id == id }) {
                if kind == .custom || item.name != nil { modes[idx].name = item.name }
                if kind == .translation {
                    modes[idx].targetLanguage = item.targetLanguage.flatMap(TranslationLanguage.init(rawValue:))?.rawValue
                } else if let prompt, !prompt.isEmpty {
                    modes[idx].prompt = prompt
                }
                modes[idx].punctuation = item.punctuation
                modes[idx].shortTextExemption = item.shortTextExemption
            } else if kind == .custom, let prompt, !prompt.isEmpty {
                modes.append(ModeDefinition(
                    id: id,
                    kind: .custom,
                    name: item.name ?? L("Mac 模式", "Mac Mode"),
                    prompt: prompt,
                    onKeyboard: true,
                    punctuation: item.punctuation,
                    shortTextExemption: item.shortTextExemption
                ))
            }
        }
        persist()
    }

    func resetToDefaults() {
        modes = ModeLibrary.defaults
        persist()
    }

    private func persist() {
        ModeLibrary.all = modes
        modes = ModeLibrary.all
    }
}

struct ModeSettingsView: View {
    @ObservedObject private var store = ModeStore.shared
    @State private var notice: String?
    @State private var creating = false

    var body: some View {
        List {
            Section {
                ForEach(store.modes) { mode in
                    NavigationLink {
                        ModeEditorView(mode: mode, isNew: false)
                    } label: {
                        HStack(spacing: 12) {
                            Button {
                                if !store.setOnKeyboard(!mode.onKeyboard, id: mode.id) {
                                    notice = L("键盘上至少保留 1 个模式。", "Keep at least 1 mode on keyboard.")
                                } else {
                                    notice = nil
                                }
                            } label: {
                                Image(systemName: mode.onKeyboard ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 19))
                                    .foregroundStyle(mode.onKeyboard ? Ink.forest : Ink.hairlineStrong)
                            }
                            .buttonStyle(.plain)

                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(mode.displayName)
                                        .font(.system(size: 15, weight: .medium))
                                        .foregroundStyle(Ink.primary)
                                    if mode.isBuiltIn {
                                        T4Badge(text: L("内置", "Built-in"))
                                    }
                                }
                                Text(modeSubtitle(mode))
                                    .font(.system(size: 12))
                                    .foregroundStyle(Ink.secondary)
                                    .lineLimit(1)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
                .onMove { store.move(from: $0, to: $1) }
            } header: {
                Text(L("键盘上显示 \(store.keyboardCount) 个 · 长按拖动排序", "\(store.keyboardCount) on keyboard · Drag to reorder"))
            } footer: {
                if let notice {
                    Text(notice).foregroundStyle(Ink.vermilion)
                }
            }

            Section {
                Button { creating = true } label: {
                    Label(L("新建自定义模式", "New Custom Mode"), systemImage: "plus")
                }
            }
        }
        .editorialPage(title: L("键盘模式", "Modes"))
        .toolbar { EditButton() }
        .sheet(isPresented: $creating) {
            NavigationStack {
                ModeEditorView(mode: ModeDefinition(
                    id: "custom-" + UUID().uuidString.prefix(8).lowercased(),
                    kind: .custom,
                    name: "",
                    prompt: ModePrompts.newModeTemplate,
                    onKeyboard: true
                ), isNew: true)
            }
        }
    }

    private func modeSubtitle(_ mode: ModeDefinition) -> String {
        switch mode.kind {
        case .intelliSense: return L("根据输入框上下文自动适配语气与格式", "Adapts tone and format from field context")
        case .quick: return L("直接输出语音识别原文，最快", "Raw speech transcript without LLM round-trip")
        case .formalWriting: return L("去除口语赘词，整理为流畅书面语", "Polishes spoken drafts into clean prose")
        case .translation: return L("实时翻译为 \(mode.translationTarget.displayName)", "Translates into \(mode.translationTarget.displayName)")
        case .agentMode: return L("将口述指令交给模型直接处理生成", "Treats speech as a task prompt")
        case .custom: return mode.prompt.replacingOccurrences(of: "\n", with: " ")
        }
    }
}

/// Editor for built-in and custom modes. Clamps name on save (never interrupts Pinyin IME).
struct ModeEditorView: View {
    @ObservedObject private var store = ModeStore.shared
    @Environment(\.dismiss) private var dismiss

    @State private var draft: ModeDefinition
    @State private var nameText: String
    @State private var promptText: String
    @State private var targetLanguage: TranslationLanguage
    @State private var punctuation: ModePunctuationMode
    @State private var exemption: Int
    @State private var confirmDelete = false

    let isNew: Bool
    private static let nameLimit = 12

    init(mode: ModeDefinition, isNew: Bool) {
        self.isNew = isNew
        _draft = State(initialValue: mode)
        _nameText = State(initialValue: mode.name ?? (mode.isBuiltIn ? "" : mode.displayName))
        let defaultP = ModePrompts.defaultPrompt(for: mode.kind) ?? ""
        _promptText = State(initialValue: mode.prompt.isEmpty ? defaultP : mode.prompt)
        _targetLanguage = State(initialValue: mode.translationTarget)
        _punctuation = State(initialValue: mode.punctuation.flatMap(ModePunctuationMode.init(rawValue:)) ?? .inherit)
        _exemption = State(initialValue: mode.shortTextExemption ?? 0)
    }

    private var hasEditablePrompt: Bool {
        draft.kind == .custom || draft.kind == .formalWriting || draft.kind == .agentMode
    }

    private var canSave: Bool {
        if !draft.isBuiltIn {
            let n = nameText.trimmingCharacters(in: .whitespacesAndNewlines)
            let p = promptText.trimmingCharacters(in: .whitespacesAndNewlines)
            return !n.isEmpty && !p.isEmpty
        }
        return true
    }

    var body: some View {
        Form {
            Section {
                TextField(
                    draft.isBuiltIn ? ModeDefinition.builtInName(draft.kind, target: targetLanguage) : L("模式名称（最多 12 字）", "Mode name (max 12 chars)"),
                    text: $nameText
                )
                if draft.kind == .translation {
                    Picker(L("目标语言", "Target Language"), selection: $targetLanguage) {
                        ForEach(TranslationLanguage.allCases, id: \.self) { lang in
                            Text(lang.displayName).tag(lang)
                        }
                    }
                }
            } header: {
                Text(L("基本设置", "Basics"))
            }

            if hasEditablePrompt {
                Section {
                    TextEditor(text: $promptText)
                        .font(.system(size: 14.5))
                        .frame(minHeight: 180)
                    HStack {
                        if !promptText.contains("{text}") {
                            Button(L("插入 {text} 占位符", "Insert {text}")) {
                                promptText += promptText.hasSuffix("\n") ? "{text}" : "\n{text}"
                            }
                            .font(.system(size: 12.5, weight: .semibold))
                        }
                        Spacer()
                        Text("\(promptText.count)")
                            .font(Ink.mono(11.5))
                            .foregroundStyle(Ink.tertiary)
                    }
                } header: {
                    Text(L("提示词", "Prompt"))
                } footer: {
                    Text(L("包含 {text} 时会替换为口述原文；不包含时作为系统提示发送。", "If {text} is present, it is replaced with your transcript; otherwise sent as system prompt."))
                }
            }

            Section(L("输出规则", "Output Rules")) {
                Picker(L("标点处理", "Punctuation"), selection: $punctuation) {
                    ForEach(ModePunctuationMode.allCases, id: \.self) { Text(TextOutputSettings.name($0)).tag($0) }
                }
                if draft.kind != .quick {
                    Stepper(
                        exemption == 0
                            ? L("短文本跳过润色：关闭", "Short-text skip: Off")
                            : L("少于 \(exemption) 字跳过润色", "Skip LLM under \(exemption) chars"),
                        value: $exemption,
                        in: 0...40,
                        step: 2
                    )
                }
            }

            if !isNew && !draft.isBuiltIn {
                Section {
                    Button(L("删除此模式", "Delete Mode"), role: .destructive) { confirmDelete = true }
                }
            }
        }
        .editorialPage(title: isNew ? L("新建模式", "New Mode") : draft.displayName)
        .toolbar {
            if isNew {
                ToolbarItem(placement: .cancellationAction) { Button(L("取消", "Cancel")) { dismiss() } }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(L("保存", "Save")) { save() }.disabled(!canSave)
            }
        }
        .alert(L("删除这个自定义模式？", "Delete custom mode?"), isPresented: $confirmDelete) {
            Button(L("删除", "Delete"), role: .destructive) {
                store.delete(id: draft.id)
                dismiss()
            }
            Button(L("取消", "Cancel"), role: .cancel) {}
        }
    }

    private func save() {
        var updated = draft
        let cleanName = String(nameText.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.nameLimit))
        updated.name = cleanName.isEmpty ? nil : cleanName
        if hasEditablePrompt {
            let cleanPrompt = promptText.trimmingCharacters(in: .whitespacesAndNewlines)
            let defaultP = ModePrompts.defaultPrompt(for: updated.kind)?.trimmingCharacters(in: .whitespacesAndNewlines)
            updated.prompt = (updated.isBuiltIn && cleanPrompt == defaultP) ? "" : cleanPrompt
        }
        if updated.kind == .translation {
            updated.targetLanguage = targetLanguage.rawValue
        }
        updated.punctuation = punctuation == .inherit ? nil : punctuation.rawValue
        updated.shortTextExemption = exemption > 0 ? exemption : nil
        store.update(updated)
        dismiss()
    }
}
