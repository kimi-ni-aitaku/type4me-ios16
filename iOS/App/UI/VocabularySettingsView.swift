import SwiftUI
import Type4MeTransferCore

/// Typeless-inspired Dictionary ("词典"): airy segmented filter pill,
/// inline search, clean cards, and a floating matte-black `+` FAB.
struct VocabularyStudioView: View {
    enum Tab: Int { case hotwords, snippets }

    @ObservedObject private var store = VocabularyStore.shared
    @State var selectedTab: Tab = .hotwords
    @State private var query = ""
    @State private var showsSearch = false
    @State private var showsAddHotword = false
    @State private var showsBulkAdd = false
    @State private var pendingBulkAdd = false
    @State private var editingSnippet: SnippetDraft?

    var embeddedInNavigation: Bool = false

    struct SnippetDraft: Identifiable {
        let id = UUID()
        var originalTrigger: String?
        var trigger: String
        var replacement: String
    }

    private var filteredHotwords: [String] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return store.hotwords }
        return store.hotwords.filter { $0.localizedCaseInsensitiveContains(q) }
    }

    private var filteredSnippets: [VocabularyStore.Snippet] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return store.snippets }
        return store.snippets.filter {
            $0.trigger.localizedCaseInsensitiveContains(q) || $0.replacement.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if !embeddedInNavigation {
                        HStack(alignment: .center) {
                            Text(L("词典", "Dictionary"))
                                .font(.system(size: 32, weight: .bold))
                                .foregroundStyle(Ink.primary)
                            Spacer()
                            Button {
                                withAnimation(.easeOut(duration: 0.18)) {
                                    showsSearch.toggle()
                                    if !showsSearch { query = "" }
                                }
                            } label: {
                                Image(systemName: "magnifyingglass")
                                    .font(.system(size: 18, weight: .medium))
                                    .foregroundStyle(Ink.primary)
                                    .frame(width: 38, height: 38)
                            }
                            .buttonStyle(.plain)

                            Menu {
                                Button { showsAddHotword = true } label: {
                                    Label(L("添加单个热词", "Add Hotword"), systemImage: "plus")
                                }
                                Button { showsBulkAdd = true } label: {
                                    Label(L("批量粘贴热词", "Bulk Paste Hotwords"), systemImage: "list.clipboard")
                                }
                                Button {
                                    selectedTab = .snippets
                                    editingSnippet = SnippetDraft(originalTrigger: nil, trigger: "", replacement: "")
                                } label: {
                                    Label(L("新建片段替换", "New Snippet Rule"), systemImage: "arrow.left.arrow.right")
                                }
                            } label: {
                                Image(systemName: "ellipsis")
                                    .font(.system(size: 18, weight: .medium))
                                    .foregroundStyle(Ink.primary)
                                    .frame(width: 34, height: 38)
                            }
                        }
                        .padding(.top, 8)
                    }

                    segmentedPill

                    if showsSearch {
                        HStack(spacing: 8) {
                            Image(systemName: "magnifyingglass").foregroundStyle(Ink.tertiary)
                            TextField(L("搜索热词或替换规则", "Search dictionary"), text: $query)
                                .textFieldStyle(.plain)
                            if !query.isEmpty {
                                Button { query = "" } label: {
                                    Image(systemName: "xmark.circle.fill").foregroundStyle(Ink.tertiary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 14)
                        .frame(height: 40)
                        .background(Ink.surface, in: Capsule())
                    }

                    if selectedTab == .hotwords {
                        hotwordsList
                    } else {
                        snippetsList
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, embeddedInNavigation ? 12 : 0)
                .padding(.bottom, embeddedInNavigation ? 88 : 148)
            }
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.immediately)

            // Floating matte-black `+` FAB matching Typeless Dictionary
            Button {
                if selectedTab == .hotwords {
                    showsAddHotword = true
                } else {
                    editingSnippet = SnippetDraft(originalTrigger: nil, trigger: "", replacement: "")
                }
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(Ink.paper)
                    .frame(width: 54, height: 54)
                    .background(Ink.primary, in: Circle())
                    .shadow(color: Color.black.opacity(0.18), radius: 12, y: 4)
            }
            .buttonStyle(.plain)
            .padding(.trailing, 20)
            .padding(.bottom, embeddedInNavigation ? 20 : 80)
            .accessibilityLabel(selectedTab == .hotwords ? L("添加热词", "Add hotword") : L("新建片段替换", "New snippet"))
        }
        .background(Ink.paper.ignoresSafeArea())
        .toolbar(embeddedInNavigation ? .visible : .hidden, for: .navigationBar)
        .navigationTitle(embeddedInNavigation ? (selectedTab == .hotwords ? L("热词", "Hotwords") : L("片段替换", "Snippets")) : "")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showsAddHotword, onDismiss: {
            if pendingBulkAdd {
                pendingBulkAdd = false
                showsBulkAdd = true
            }
        }) {
            NavigationStack { HotwordAddSheet(onOpenBulk: {
                pendingBulkAdd = true
                showsAddHotword = false
            }) }
            .presentationDetents([.medium])
        }
        .sheet(isPresented: $showsBulkAdd) {
            NavigationStack { HotwordBulkAddView() }
        }
        .sheet(item: $editingSnippet) { draft in
            NavigationStack { SnippetEditorView(draft: draft) }
                .presentationDetents([.medium])
        }
    }

    private var segmentedPill: some View {
        HStack(spacing: 4) {
            pillButton(.hotwords, symbol: "sparkles", tint: Ink.forest, title: L("热词 \(store.hotwords.count)", "Hotwords \(store.hotwords.count)"))
            pillButton(.snippets, symbol: "arrow.left.arrow.right", tint: Ink.cobalt, title: L("片段替换 \(store.snippets.count)", "Snippets \(store.snippets.count)"))
        }
        .padding(4)
        .background(Ink.surface, in: Capsule())
    }

    private func pillButton(_ tab: Tab, symbol: String, tint: Color, title: String) -> some View {
        let active = selectedTab == tab
        return Button {
            withAnimation(.easeOut(duration: 0.16)) { selectedTab = tab }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(active ? tint : Ink.tertiary)
                Text(title)
                    .font(.system(size: 13.5, weight: active ? .semibold : .medium))
                    .foregroundStyle(active ? Ink.primary : Ink.secondary)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 34)
            .background(active ? Ink.surfaceElevated : Color.clear, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var hotwordsList: some View {
        if filteredHotwords.isEmpty {
            emptyState(
                title: query.isEmpty ? L("尚无热词", "No Hotwords Yet") : L("没有匹配的热词", "No Matches"),
                detail: L("Type4Me 会把这些专有名词优先交给语音模型识别，点右下角「+」即可添加。", "Add names, products and terms so speech recognition gets them right.")
            )
        } else {
            LazyVStack(spacing: 0) {
                ForEach(Array(filteredHotwords.enumerated()), id: \.element) { idx, word in
                    if idx > 0 { Hairline() }
                    HStack {
                        Text(word)
                            .font(.system(size: 15.5, weight: .medium))
                            .foregroundStyle(Ink.primary)
                        Spacer()
                        Button {
                            withAnimation(.easeOut(duration: 0.18)) { store.deleteHotword(word) }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 12.5, weight: .medium))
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

    @ViewBuilder
    private var snippetsList: some View {
        if filteredSnippets.isEmpty {
            emptyState(
                title: query.isEmpty ? L("尚无片段替换", "No Snippets Yet") : L("没有匹配的规则", "No Matches"),
                detail: L("把常被听错的词自动改写（如 接麦奶 → Gemini），点右下角「+」新建规则。", "Automatically rewrite misheard words before polishing.")
            )
        } else {
            LazyVStack(spacing: 0) {
                ForEach(Array(filteredSnippets.enumerated()), id: \.element.trigger) { idx, snippet in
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
                                    .font(.system(size: 14.5))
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
                                .font(.system(size: 13))
                                .foregroundStyle(Ink.tertiary)
                                .frame(width: 30, height: 30)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 13)
                }
            }
            .editorialCard(padding: 0)
        }
    }

    private func emptyState(title: String, detail: String) -> some View {
        VStack(spacing: 8) {
            Text(title)
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(Ink.primary)
            Text(detail)
                .font(.system(size: 14))
                .foregroundStyle(Ink.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 64)
    }
}

private struct HotwordAddSheet: View {
    @ObservedObject private var store = VocabularyStore.shared
    @Environment(\.dismiss) private var dismiss
    let onOpenBulk: () -> Void

    @State private var draft = ""
    @State private var duplicate = false

    private var canAdd: Bool { !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            TextField(L("输入专有名词、人名或英文术语…", "Enter name, product or term…"), text: $draft)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .onSubmit(addNow)
                .padding(14)
                .background(Ink.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            if duplicate {
                Text(L("这个热词已经在词典里了。", "Already in your dictionary."))
                    .font(.system(size: 13))
                    .foregroundStyle(Ink.vermilion)
            }

            Button(L("添加热词", "Add Hotword"), action: addNow)
                .buttonStyle(PrimaryInkButtonStyle(
                    accent: canAdd ? Ink.primary : Ink.surfaceMuted,
                    foreground: canAdd ? Ink.paper : Ink.tertiary
                ))
                .disabled(!canAdd)

            Button(L("需要一次粘贴多个？点此批量添加", "Paste multiple lines at once"), action: onOpenBulk)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(Ink.secondary)
                .frame(maxWidth: .infinity)
                .padding(.top, 4)
            Spacer()
        }
        .padding(20)
        .background(Ink.paper.ignoresSafeArea())
        .navigationTitle(L("添加热词", "Add Hotword"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button(L("取消", "Cancel")) { dismiss() } }
        }
        .t4OnChange(of: draft) { _, _ in duplicate = false }
    }

    private func addNow() {
        guard canAdd else { return }
        if store.addHotword(draft) { dismiss() } else { duplicate = true }
    }
}

private struct HotwordBulkAddView: View {
    @ObservedObject private var store = VocabularyStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var addedCount: Int?

    private var lines: [String] { text.components(separatedBy: .newlines) }

    var body: some View {
        let previewCount = addedCount ?? store.newHotwords(in: lines).count
        VStack(alignment: .leading, spacing: 10) {
            Text(L("每行一个热词，自动去重", "One hotword per line; duplicates are skipped"))
                .font(.system(size: 13))
                .foregroundStyle(Ink.secondary)
            TextEditor(text: $text)
                .font(.system(size: 15))
                .scrollContentBackground(.hidden)
                .padding(12)
                .background(Ink.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            Text(previewCount > 0 ? L("将新增 \(previewCount) 个热词", "Will add \(previewCount) hotwords") : L("粘贴后点击右上角添加", "Paste words then tap Add"))
                .font(.system(size: 12.5))
                .foregroundStyle(previewCount > 0 ? Ink.forest : Ink.tertiary)
        }
        .padding(18)
        .background(Ink.paper.ignoresSafeArea())
        .navigationTitle(L("批量添加热词", "Bulk Add"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button(L("取消", "Cancel")) { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button(L("添加", "Add")) {
                    addedCount = store.addHotwords(lines)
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
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(L("替换为", "Replace With"))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Ink.secondary)
                TextField(L("例如：Gemini", "e.g. me@example.com"), text: $draft.replacement, axis: .vertical)
                    .lineLimit(2...5)
                    .padding(12)
                    .background(Ink.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            if clash {
                Text(L("已经存在相同触发词的规则。", "A rule with this trigger already exists."))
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
            ToolbarItem(placement: .cancellationAction) { Button(L("取消", "Cancel")) { dismiss() } }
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
