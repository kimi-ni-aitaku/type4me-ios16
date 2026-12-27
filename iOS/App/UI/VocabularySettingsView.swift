import SwiftUI
import Type4MeTransferCore

/// Unified Editorial Vocabulary Studio: Hotwords + Snippets in one calm workspace.
/// Accessible both from the bottom floating dock and directly from Settings routes.
struct VocabularyStudioView: View {
    enum Tab: Int { case hotwords, snippets }

    @ObservedObject private var store = VocabularyStore.shared
    @State var selectedTab: Tab = .hotwords
    @State private var draftWord = ""
    @State private var notice: String?
    @State private var showsBulkAdd = false
    @State private var editingSnippet: SnippetDraft?
    @FocusState private var wordFieldFocused: Bool

    var embeddedInNavigation: Bool = false

    struct SnippetDraft: Identifiable {
        let id = UUID()
        var originalTrigger: String?
        var trigger: String
        var replacement: String
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if !embeddedInNavigation {
                    HStack(alignment: .firstTextBaseline) {
                        Text(L("词库", "Vocabulary"))
                            .font(Ink.serif(28, weight: .bold))
                            .foregroundStyle(Ink.primary)
                        Spacer()
                        Text(L("\(store.hotwords.count) 热词 · \(store.snippets.count) 替换", "\(store.hotwords.count) hotwords · \(store.snippets.count) snippets"))
                            .font(Ink.mono(11.5))
                            .foregroundStyle(Ink.tertiary)
                    }
                    .padding(.top, 8)
                }

                segmentedBar

                if selectedTab == .hotwords {
                    hotwordsPane
                } else {
                    snippetsPane
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, embeddedInNavigation ? 12 : 4)
            .padding(.bottom, embeddedInNavigation ? 32 : 96)
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.immediately)
        .background(Ink.paper.ignoresSafeArea())
        .toolbar(embeddedInNavigation ? .visible : .hidden, for: .navigationBar)
        .navigationTitle(embeddedInNavigation ? (selectedTab == .hotwords ? L("热词", "Hotwords") : L("片段替换", "Snippets")) : "")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showsBulkAdd) {
            NavigationStack { HotwordBulkAddView() }
        }
        .sheet(item: $editingSnippet) { draft in
            NavigationStack {
                SnippetEditorView(draft: draft)
            }
            .presentationDetents([.medium])
        }
    }

    private var segmentedBar: some View {
        HStack(spacing: 4) {
            segButton(.hotwords, title: L("热词 (\(store.hotwords.count))", "Hotwords (\(store.hotwords.count))"))
            segButton(.snippets, title: L("片段替换 (\(store.snippets.count))", "Snippets (\(store.snippets.count))"))
        }
        .padding(4)
        .background(Ink.surfaceMuted, in: Capsule())
        .overlay(Capsule().strokeBorder(Ink.hairline, lineWidth: 0.5))
    }

    private func segButton(_ tab: Tab, title: String) -> some View {
        let active = selectedTab == tab
        return Button {
            withAnimation(.easeOut(duration: 0.16)) { selectedTab = tab }
        } label: {
            Text(title)
                .font(.system(size: 13.5, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? Ink.primary : Ink.secondary)
                .frame(maxWidth: .infinity)
                .frame(height: 34)
                .background(active ? Ink.surface : Color.clear, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Hotwords

    private var hotwordsPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    TextField(L("输入专有名词、人名或英文词…", "Add name, term or jargon…"), text: $draftWord)
                        .font(.system(size: 15))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .focused($wordFieldFocused)
                        .onSubmit(addWord)
                    Button(action: addWord) {
                        Text(L("添加", "Add"))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(canAddWord ? Ink.paper : Ink.tertiary)
                            .padding(.horizontal, 12)
                            .frame(height: 30)
                            .background(canAddWord ? Ink.primary : Ink.surfaceMuted, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(!canAddWord)
                }
                Hairline()
                Button {
                    wordFieldFocused = false
                    showsBulkAdd = true
                } label: {
                    HStack(spacing: 10) {
                        T4IconBadge(symbol: "list.clipboard", size: 30)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(L("批量粘贴热词", "Bulk Paste Hotwords"))
                                .font(.system(size: 14.5, weight: .medium))
                                .foregroundStyle(Ink.primary)
                            Text(L("每行一个，自动去重", "One per line, auto-deduplicated"))
                                .font(.system(size: 12))
                                .foregroundStyle(Ink.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Ink.tertiary)
                    }
                }
                .buttonStyle(.plain)
            }
            .editorialCard(padding: 14)

            if let notice {
                Text(notice)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Ink.vermilion)
                    .padding(.horizontal, 4)
            }

            if store.hotwords.isEmpty {
                emptyBlock(
                    title: L("还没有热词", "No hotwords yet"),
                    detail: L("加入豆包或英文术语（如 Gemini、何意味、Codex）可显著提高语音命中率。", "Add domain names and technical terms to improve ASR accuracy.")
                )
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(Array(store.hotwords.enumerated()), id: \.element) { idx, word in
                        if idx > 0 { Hairline() }
                        HStack {
                            Text(word)
                                .font(.system(size: 15))
                                .foregroundStyle(Ink.primary)
                            Spacer()
                            Button {
                                withAnimation(.easeOut(duration: 0.18)) { store.deleteHotword(word) }
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(Ink.tertiary)
                                    .frame(width: 30, height: 30)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(L("删除 \(word)", "Delete \(word)"))
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                    }
                }
                .editorialCard(padding: 0)
            }
        }
        .t4OnChange(of: draftWord) { _, _ in notice = nil }
    }

    private var canAddWord: Bool {
        !draftWord.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func addWord() {
        guard canAddWord else { return }
        if store.addHotword(draftWord) {
            draftWord = ""
            wordFieldFocused = true
        } else {
            notice = L("这个热词已经在列表里了。", "Already in hotwords.")
        }
    }

    // MARK: - Snippets

    private var snippetsPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            Button {
                editingSnippet = SnippetDraft(originalTrigger: nil, trigger: "", replacement: "")
            } label: {
                Label(L("新建片段替换规则", "New Snippet Rule"), systemImage: "plus")
            }
            .buttonStyle(PrimaryInkButtonStyle())

            if store.snippets.isEmpty {
                emptyBlock(
                    title: L("还没有片段替换", "No snippets yet"),
                    detail: L("把常听错的音译词自动替换成正确写法（如 接麦奶 → Gemini）。", "Automatically rewrite misheard triggers before LLM polishing.")
                )
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(Array(store.snippets.enumerated()), id: \.element.trigger) { idx, snippet in
                        if idx > 0 { Hairline() }
                        HStack(spacing: 12) {
                            Button {
                                editingSnippet = SnippetDraft(
                                    originalTrigger: snippet.trigger,
                                    trigger: snippet.trigger,
                                    replacement: snippet.replacement
                                )
                            } label: {
                                HStack(spacing: 8) {
                                    Text(snippet.trigger)
                                        .font(.system(size: 14.5, weight: .medium))
                                        .foregroundStyle(Ink.secondary)
                                    Image(systemName: "arrow.right")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(Ink.tertiary)
                                    Text(snippet.replacement)
                                        .font(.system(size: 14.5, weight: .semibold))
                                        .foregroundStyle(Ink.primary)
                                        .lineLimit(2)
                                    Spacer()
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            Button {
                                withAnimation(.easeOut(duration: 0.18)) {
                                    store.deleteSnippet(trigger: snippet.trigger)
                                }
                            } label: {
                                Image(systemName: "trash")
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(Ink.tertiary)
                                    .frame(width: 30, height: 30)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                    }
                }
                .editorialCard(padding: 0)
            }
        }
    }

    private func emptyBlock(title: String, detail: String) -> some View {
        VStack(spacing: 6) {
            Text(title)
                .font(Ink.serif(17, weight: .semibold))
                .foregroundStyle(Ink.primary)
            Text(detail)
                .font(.system(size: 13))
                .foregroundStyle(Ink.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
        .padding(.horizontal, 16)
        .editorialCard()
    }
}

private struct HotwordBulkAddView: View {
    @ObservedObject private var store = VocabularyStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var addedCount: Int?

    private var lines: [String] {
        text.components(separatedBy: .newlines)
    }

    var body: some View {
        let previewCount = addedCount ?? store.newHotwords(in: lines).count
        VStack(alignment: .leading, spacing: 10) {
            Text(L("每行一个热词，自动忽略空行与重复项", "One hotword per line; blanks and duplicates are ignored"))
                .font(.system(size: 13))
                .foregroundStyle(Ink.secondary)
            TextEditor(text: $text)
                .font(.system(size: 15))
                .scrollContentBackground(.hidden)
                .padding(12)
                .background(Ink.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Ink.hairline, lineWidth: 0.75))
            Text(previewCount > 0
                ? L("将新增 \(previewCount) 个热词", "Will add \(previewCount) hotwords")
                : L("输入或粘贴热词后点击右上角添加", "Paste or type hotwords to add"))
                .font(.system(size: 12.5))
                .foregroundStyle(previewCount > 0 ? Ink.forest : Ink.tertiary)
        }
        .padding(16)
        .background(Ink.paper.ignoresSafeArea())
        .navigationTitle(L("批量添加热词", "Bulk Add Hotwords"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(L("取消", "Cancel")) { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(L("添加", "Add")) {
                    let n = store.addHotwords(lines)
                    addedCount = n
                    dismiss()
                }
                .disabled(previewCount == 0)
            }
        }
    }
}

private struct SnippetEditorView: View {
    @ObservedObject private var store = VocabularyStore.shared
    @Environment(\.dismiss) private var dismiss

    @State var draft: VocabularyStudioView.SnippetDraft
    @State private var clash = false

    private var canSave: Bool {
        !draft.trigger.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !draft.replacement.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text(L("说出的触发词", "Spoken Trigger"))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Ink.secondary)
                TextField(L("例如：接麦奶", "e.g. my email"), text: $draft.trigger)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(12)
                    .background(Ink.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Ink.hairline, lineWidth: 0.75))
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(L("替换为", "Replace With"))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Ink.secondary)
                TextField(L("例如：Gemini", "e.g. me@example.com"), text: $draft.replacement, axis: .vertical)
                    .lineLimit(2...5)
                    .padding(12)
                    .background(Ink.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Ink.hairline, lineWidth: 0.75))
            }

            if clash {
                Text(L("已经存在相同触发词的规则。", "A snippet with this trigger already exists."))
                    .font(.system(size: 12.5))
                    .foregroundStyle(Ink.vermilion)
            }
            Spacer()
        }
        .padding(18)
        .background(Ink.paper.ignoresSafeArea())
        .navigationTitle(draft.originalTrigger == nil ? L("新建片段替换", "New Snippet") : L("编辑片段替换", "Edit Snippet"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(L("取消", "Cancel")) { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(L("保存", "Save")) {
                    let ok = store.saveSnippet(
                        .init(trigger: draft.trigger, replacement: draft.replacement),
                        replacingTrigger: draft.originalTrigger
                    )
                    if ok { dismiss() } else { clash = true }
                }
                .disabled(!canSave)
            }
        }
        .t4OnChange(of: draft.trigger) { _, _ in clash = false }
    }
}
