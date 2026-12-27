import SwiftUI
import Type4MeTransferCore

/// Review & selective import sheet for Mac QR sync payloads.
/// Fixes: cached vocabulary preview counts (eliminates O(N×M) body loops),
/// blocks activating incomplete endpoints, and stable index-paired IDs.
struct ImportView: View {
    let payload: Type4MeTransferPayload

    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var selection: ConfigStore.ImportSelection
    @State private var hotwordPreview = VocabularyStore.MergeCount()
    @State private var snippetPreview = VocabularyStore.MergeCount()
    @State private var errorMessage: String?

    init(payload: Type4MeTransferPayload) {
        self.payload = payload
        var initial = ConfigStore.ImportSelection(all: payload)
        // Only auto-select valid endpoints as active so incomplete Mac configs don't break working setup.
        let validASRs = payload.allASRs.filter { PhoneASR.config(for: $0) != nil }
        initial.asrs = Set(validASRs.map(\.provider))
        initial.activeASR = validASRs.first?.provider
        let validLLMs = payload.allLLMs.filter { LLMEndpointConfig(endpoint: $0) != nil }
        initial.llms = Set(validLLMs.map(\.provider))
        initial.activeLLM = validLLMs.first?.provider
        _selection = State(initialValue: initial)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("确认同步内容", "Review Mac Sync"))
                        .font(Ink.serif(24, weight: .bold))
                        .foregroundStyle(Ink.primary)
                    Text(L("来自 \(payload.sourceName ?? "Mac") · 勾选需要导入的项目", "From \(payload.sourceName ?? "Mac") · Choose items to import"))
                        .font(.system(size: 13.5))
                        .foregroundStyle(Ink.secondary)
                }

                if !payload.allASRs.isEmpty {
                    endpointSection(
                        title: L("语音识别服务", "Speech Services"),
                        items: payload.allASRs,
                        selected: $selection.asrs,
                        active: $selection.activeASR,
                        name: { ProviderNames.asr($0.provider) },
                        detail: { PhoneASR.summary(for: $0) },
                        isValid: { PhoneASR.config(for: $0) != nil }
                    )
                }

                if !payload.allLLMs.isEmpty {
                    endpointSection(
                        title: L("文本润色模型", "Text Models"),
                        items: payload.allLLMs,
                        selected: $selection.llms,
                        active: $selection.activeLLM,
                        name: { ProviderNames.llm($0.provider) },
                        detail: { $0.fields["model"] ?? "" },
                        isValid: { LLMEndpointConfig(endpoint: $0) != nil }
                    )
                }

                if let modes = payload.modes, !modes.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        EditorialSectionHeader(title: L("模式（\(modes.count) 个）", "Modes (\(modes.count))"))
                        VStack(spacing: 0) {
                            ForEach(Array(modes.enumerated()), id: \.offset) { idx, item in
                                if idx > 0 { Hairline() }
                                let isOn = selection.modes.contains(item.id)
                                checkRow(
                                    title: item.name ?? ModeDefinition.builtInName(ModeDefinition.Kind(rawValue: item.kind) ?? .custom),
                                    detail: item.targetLanguage ?? "",
                                    checked: isOn
                                ) {
                                    if isOn { selection.modes.remove(item.id) } else { selection.modes.insert(item.id) }
                                }
                            }
                        }
                        .editorialCard(padding: 0)
                    }
                }

                vocabularyAndOutputSection
            }
            .padding(20)
        }
        .scrollIndicators(.hidden)
        .background(Ink.paper.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(L("取消", "Cancel")) { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(L("导入", "Import")) { importNow() }
                    .disabled(selection.isEmpty)
            }
        }
        .onAppear {
            hotwordPreview = VocabularyStore.shared.preview(hotwords: payload.hotwords ?? [])
            snippetPreview = VocabularyStore.shared.preview(snippets: payload.snippets ?? [])
        }
        .alert(L("导入失败", "Import Failed"), isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button(L("好", "OK"), role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func endpointSection(
        title: String,
        items: [Type4MeTransferPayload.Endpoint],
        selected: Binding<Set<String>>,
        active: Binding<String?>,
        name: @escaping (Type4MeTransferPayload.Endpoint) -> String,
        detail: @escaping (Type4MeTransferPayload.Endpoint) -> String,
        isValid: @escaping (Type4MeTransferPayload.Endpoint) -> Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            EditorialSectionHeader(title: title)
            VStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.offset) { idx, ep in
                    if idx > 0 { Hairline() }
                    let valid = isValid(ep)
                    let isOn = selected.wrappedValue.contains(ep.provider)
                    let isActive = active.wrappedValue == ep.provider
                    HStack(spacing: 12) {
                        Button {
                            guard valid else { return }
                            if isOn {
                                selected.wrappedValue.remove(ep.provider)
                                if isActive { active.wrappedValue = selected.wrappedValue.first }
                            } else {
                                selected.wrappedValue.insert(ep.provider)
                                if active.wrappedValue == nil { active.wrappedValue = ep.provider }
                            }
                        } label: {
                            Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 19))
                                .foregroundStyle(valid ? (isOn ? Ink.forest : Ink.hairlineStrong) : Ink.hairline)
                        }
                        .buttonStyle(.plain)
                        .disabled(!valid)
                        .accessibilityLabel(name(ep))
                        .accessibilityValue(isOn ? L("已选", "Selected") : L("未选", "Unselected"))

                        VStack(alignment: .leading, spacing: 2) {
                            Text(name(ep))
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(valid ? Ink.primary : Ink.tertiary)
                            Text(valid ? detail(ep) : L("配置不完整，无法导入", "Incomplete credentials"))
                                .font(.system(size: 12))
                                .foregroundStyle(valid ? Ink.secondary : Ink.vermilion)
                        }
                        Spacer()
                        if isOn && items.count > 1 {
                            Button(isActive ? L("默认", "Default") : L("设为默认", "Set Default")) {
                                active.wrappedValue = ep.provider
                            }
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(isActive ? Ink.forest : Ink.secondary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(isActive ? Ink.forestSoft : Ink.surfaceMuted, in: Capsule())
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
            }
            .editorialCard(padding: 0)
        }
    }

    @ViewBuilder
    private var vocabularyAndOutputSection: some View {
        let hasHotwords = !(payload.hotwords ?? []).isEmpty
        let hasSnippets = !(payload.snippets ?? []).isEmpty
        let hasOutput = payload.textOutput != nil
        if hasHotwords || hasSnippets || hasOutput {
            VStack(alignment: .leading, spacing: 8) {
                EditorialSectionHeader(title: L("词库与排版", "Vocabulary & Output"))
                VStack(spacing: 0) {
                    if hasHotwords {
                        checkRow(
                            title: L("热词（\(payload.hotwords?.count ?? 0) 个）", "Hotwords (\(payload.hotwords?.count ?? 0))"),
                            detail: L("新增 \(hotwordPreview.added) 个，保留本机已有热词", "Adds \(hotwordPreview.added) new"),
                            checked: selection.hotwords
                        ) { selection.hotwords.toggle() }
                    }
                    if hasSnippets {
                        if hasHotwords { Hairline() }
                        checkRow(
                            title: L("片段替换（\(payload.snippets?.count ?? 0) 条）", "Snippets (\(payload.snippets?.count ?? 0))"),
                            detail: L("新增 \(snippetPreview.added) 条，更新 \(snippetPreview.updated) 条", "Adds \(snippetPreview.added), updates \(snippetPreview.updated)"),
                            checked: selection.snippets
                        ) { selection.snippets.toggle() }
                    }
                    if let output = payload.textOutput {
                        if hasHotwords || hasSnippets { Hairline() }
                        checkRow(
                            title: L("文本排版设置", "Text Output Settings"),
                            detail: TextOutputSettings.summary(output),
                            checked: selection.textOutput
                        ) { selection.textOutput.toggle() }
                    }
                }
                .editorialCard(padding: 0)
            }
        }
    }

    private func checkRow(title: String, detail: String, checked: Bool, toggle: @escaping () -> Void) -> some View {
        Button(action: toggle) {
            HStack(spacing: 12) {
                Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 19))
                    .foregroundStyle(checked ? Ink.forest : Ink.hairlineStrong)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Ink.primary)
                    if !detail.isEmpty {
                        Text(detail)
                            .font(.system(size: 12))
                            .foregroundStyle(Ink.secondary)
                    }
                }
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(checked ? [.isButton, .isSelected] : .isButton)
    }

    private func importNow() {
        do {
            try model.importConfig(payload, selection: selection)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
