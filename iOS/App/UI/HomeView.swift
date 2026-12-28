import SwiftUI
import UIKit

/// Airy Flagship Home (Typeless-inspired): crisp brand header, 3-tile capability
/// showcase, live engine/stats card, Mac QR sync CTA, and instant trial pad.
struct HomeView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var session: VoiceSession
    @EnvironmentObject private var history: HistoryStore

    @State private var trialText = ""
    @FocusState private var trialFocused: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                topHeader
                capabilityShowcaseCard
                engineAndSyncCard
                quickTryCard
            }
            .padding(.horizontal, 20)
            .padding(.top, 10)
            .padding(.bottom, 104)
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .background(Ink.paper.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
    }

    // MARK: - Top Brand Header

    private var topHeader: some View {
        HStack(alignment: .center) {
            HStack(spacing: 8) {
                ZStack {
                    Image("MarkGlyph")
                        .resizable()
                        .renderingMode(.template)
                        .foregroundStyle(Ink.primary)
                    Image("MarkDot")
                        .resizable()
                }
                .frame(width: 24, height: 24)
                Text("Type4Me")
                    .font(.system(size: 26, weight: .bold))
                    .foregroundStyle(Ink.primary)
            }

            Spacer()

            Button { model.toggleSession() } label: {
                HStack(spacing: 6) {
                    Circle()
                        .fill(statusDotColor)
                        .frame(width: 7, height: 7)
                    Text(statusTitle)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(statusTextColor)
                }
                .padding(.horizontal, 13)
                .frame(height: 34)
                .background(statusBackground, in: Capsule())
            }
            .buttonStyle(TactileTapStyle())
        }
    }

    private var statusDotColor: Color {
        switch session.status {
        case .recording: return Ink.vermilion
        case .idle, .processing: return Ink.forest
        case .off: return Ink.tertiary
        }
    }

    private var statusTextColor: Color {
        switch session.status {
        case .recording: return Ink.vermilion
        case .idle, .processing: return Ink.forest
        case .off: return Ink.primary
        }
    }

    private var statusBackground: Color {
        switch session.status {
        case .recording: return Ink.vermilionSoft
        case .idle, .processing: return Ink.forestSoft
        case .off: return Ink.surface
        }
    }

    private var statusTitle: String {
        switch session.status {
        case .recording: return L("录音中", "Listening")
        case .processing: return L("处理中", "Processing")
        case .idle: return L("待命中", "Armed")
        case .off: return L("开启待命", "Arm Engine")
        }
    }

    // MARK: - 3-Tile Capability Card + Today Summary

    private var capabilityShowcaseCard: some View {
        let savedMins = max(0, Int(round(Double(history.todayCharacterCount) / 130.0)))
        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                capabilityTile(icon: "mic", title: L("口述", "Dictate")) {
                    trialFocused = true
                }
                capabilityTile(icon: "character.book.closed", title: L("翻译", "Translate")) {
                    model.openSettingsRoute(.modes)
                }
                capabilityTile(icon: "wand.and.stars", title: L("说话编辑", "Voice Edit")) {
                    model.tab = .vocabulary
                }
            }
            .padding(18)

            Hairline()

            Button { model.tab = .history } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("今日已口述 \(history.todayCharacterCount) 字", "\(history.todayCharacterCount) chars today"))
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Ink.primary)
                            .monospacedDigit()
                        Text(savedMins > 0
                            ? L("约节省 \(savedMins) 分钟 · 累计 \(history.totalCharacterCount) 字", "~\(savedMins) min saved · \(history.totalCharacterCount) total")
                            : L("累计 \(history.totalCharacterCount) 字 · 点击查看历史记录", "\(history.totalCharacterCount) total · View history"))
                            .font(.system(size: 12.5))
                            .foregroundStyle(Ink.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Ink.tertiary)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
                .background(Ink.surfaceElevated.opacity(0.65))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .clipShape(RoundedRectangle(cornerRadius: Ink.cardRadius, style: .continuous))
        .background(Ink.surface, in: RoundedRectangle(cornerRadius: Ink.cardRadius, style: .continuous))
    }

    private func capabilityTile(icon: String, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(Ink.primary)
                    .frame(width: 54, height: 54)
                    .background(Ink.surfaceElevated, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                    .shadow(color: Color.black.opacity(0.04), radius: 6, y: 2)
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Ink.secondary)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(TactileTapStyle())
    }

    // MARK: - Engine & Mac Sync Hero Card

    private var engineAndSyncCard: some View {
        let asrName = ConfigStore.asr.map { ProviderNames.asr($0.provider) } ?? L("未配置", "Not set")
        let llmName = ConfigStore.llm.map { ProviderNames.llm($0.provider) } ?? L("未配置", "Optional")

        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L("摆脱键盘束缚", "Speak Naturally"))
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(Ink.primary)
                Text(L("直连你自己的云端模型，无月费、零中转。", "Direct BYOK cloud recognition & polishing — zero middleman."))
                    .font(.system(size: 13.5))
                    .foregroundStyle(Ink.secondary)
            }

            HStack(spacing: 10) {
                engineChip(label: L("语音识别", "Speech"), value: asrName, ok: ConfigStore.asr != nil) {
                    model.openSettingsRoute(.asr)
                }
                engineChip(label: L("文本润色", "Polish"), value: llmName, ok: ConfigStore.llm != nil) {
                    model.openSettingsRoute(.llm)
                }
            }

            if let err = session.lastError, !err.isEmpty {
                Text(err)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Ink.vermilion)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Ink.vermilionSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            Button { model.openScanner() } label: {
                Label(L("从 Mac 扫码同步配置与词典", "Sync Config & Dictionary from Mac"), systemImage: "qrcode.viewfinder")
            }
            .buttonStyle(PrimaryInkButtonStyle())
        }
        .editorialCard(padding: 18)
    }

    private func engineChip(label: String, value: String, ok: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Circle().fill(ok ? Ink.forest : Ink.vermilion).frame(width: 6, height: 6)
                    Text(label)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Ink.secondary)
                }
                Text(value)
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(Ink.primary)
                    .lineLimit(1)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Ink.surfaceElevated, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(TactileTapStyle())
    }

    // MARK: - Instant Trial Pad

    private var quickTryCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L("快速试说", "Quick Playground"))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Ink.primary)
                Spacer()
                if !trialText.isEmpty {
                    Button(L("清空", "Clear")) { trialText = "" }
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Ink.secondary)
                }
            }
            TextField(L("点这里切到 Type4Me 键盘试说一句…", "Tap here to test the Type4Me keyboard…"), text: $trialText, axis: .vertical)
                .lineLimit(2...5)
                .font(.system(size: 15))
                .focused($trialFocused)
                .padding(12)
                .background(Ink.surfaceElevated, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .editorialCard(padding: 16)
    }
}

// MARK: - Dedicated History Tab (Typeless-Style)

struct HistoryTabView: View {
    @EnvironmentObject private var history: HistoryStore
    @ObservedObject private var modes = ModeStore.shared

    @State private var query = ""
    @State private var filter: DictationMode?
    @State private var confirmClear = false

    private var filtered: [HistoryEntry] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return history.entries.filter { entry in
            (filter == nil || entry.mode == filter)
                && (q.isEmpty || entry.finalText.localizedCaseInsensitiveContains(q)
                    || entry.rawText.localizedCaseInsensitiveContains(q))
        }
    }

    private var groupedDays: [(day: Date, entries: [HistoryEntry])] {
        let calendar = Calendar.current
        var groups: [(day: Date, entries: [HistoryEntry])] = []
        for entry in filtered {
            let day = calendar.startOfDay(for: entry.date)
            if groups.last?.day == day {
                groups[groups.count - 1].entries.append(entry)
            } else {
                groups.append((day, [entry]))
            }
        }
        return groups
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .center) {
                    Text(L("历史记录", "History"))
                        .font(.system(size: 32, weight: .bold))
                        .foregroundStyle(Ink.primary)
                    Spacer()
                    if !history.entries.isEmpty {
                        Menu {
                            Button(L("清空全部历史记录", "Clear All History"), role: .destructive) {
                                confirmClear = true
                            }
                        } label: {
                            Image(systemName: "ellipsis")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(Ink.primary)
                                .frame(width: 36, height: 36)
                        }
                    }
                }
                .padding(.top, 8)

                // Privacy & local storage card (matching Typeless History header)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Image(systemName: "lock")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Ink.primary)
                        Text(L("您的数据保持私密", "Your data stays private"))
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Ink.primary)
                        Spacer()
                        Text(L("共 \(history.entries.count) 条", "\(history.entries.count) items"))
                            .font(Ink.mono(11.5))
                            .foregroundStyle(Ink.tertiary)
                    }
                    Text(L("所有听写历史仅保存在本机设备中，不会上传到任何第三方服务器。", "Transcripts are stored exclusively on this iPhone and never leave your device."))
                        .font(.system(size: 13))
                        .foregroundStyle(Ink.secondary)
                        .lineSpacing(2)
                }
                .editorialCard(padding: 16)

                if history.entries.isEmpty {
                    VStack(spacing: 8) {
                        Text(L("尚无听写", "No Dictations Yet"))
                            .font(.system(size: 18, weight: .bold))
                            .foregroundStyle(Ink.primary)
                        Text(L("一旦您在不同应用中进行听写，您的所有听写历史将出现在这里。", "Once you dictate in any app, your transcripts will appear here."))
                            .font(.system(size: 14))
                            .foregroundStyle(Ink.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 20)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 64)
                } else {
                    searchBar
                    filterStrip

                    if groupedDays.isEmpty {
                        VStack(spacing: 10) {
                            Text(L("没有匹配的记录", "No matching entries"))
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(Ink.secondary)
                            Button(L("清除筛选", "Clear Filters")) {
                                query = ""
                                filter = nil
                            }
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(Ink.primary)
                            .padding(.horizontal, 14)
                            .frame(height: 34)
                            .background(Ink.surface, in: Capsule())
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 44)
                    } else {
                        LazyVStack(alignment: .leading, spacing: 18) {
                            ForEach(groupedDays, id: \.day) { group in
                                VStack(alignment: .leading, spacing: 8) {
                                    Text(dayTitle(group.day))
                                        .font(.system(size: 12.5, weight: .semibold))
                                        .foregroundStyle(Ink.tertiary)
                                        .padding(.leading, 4)

                                    LazyVStack(spacing: 0) {
                                        ForEach(Array(group.entries.enumerated()), id: \.element.id) { idx, entry in
                                            if idx > 0 { Hairline() }
                                            HistoryCardRow(entry: entry) {
                                                withAnimation(.easeOut(duration: 0.2)) {
                                                    history.delete(id: entry.id)
                                                }
                                            }
                                        }
                                    }
                                    .editorialCard(padding: 0)
                                }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 104)
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.immediately)
        .background(Ink.paper.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .alert(L("清空全部历史记录？", "Clear all history?"), isPresented: $confirmClear) {
            Button(L("清空", "Clear"), role: .destructive) { history.clear() }
            Button(L("取消", "Cancel"), role: .cancel) {}
        }
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14))
                .foregroundStyle(Ink.tertiary)
            TextField(L("搜索历史听写", "Search transcripts"), text: $query)
                .font(.system(size: 15))
                .textFieldStyle(.plain)
                .submitLabel(.search)
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Ink.tertiary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 42)
        .background(Ink.surface, in: Capsule())
    }

    private var filterStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                filterChip(L("全部", "All"), selected: filter == nil) { filter = nil }
                ForEach(modes.modes.map(DictationMode.init)) { mode in
                    filterChip(mode.title, selected: filter == mode) { filter = mode }
                }
            }
        }
    }

    private func filterChip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            withAnimation(.easeOut(duration: 0.16)) { action() }
        } label: {
            Text(title)
                .font(.system(size: 13.5, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? Ink.paper : Ink.secondary)
                .padding(.horizontal, 14)
                .frame(height: 32)
                .background(selected ? Ink.primary : Ink.surface, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private static var cachedFormatterLocaleID = ""
    private static var cachedThisYearFormatter = DateFormatter()
    private static var cachedWithYearFormatter = DateFormatter()

    private func dayTitle(_ day: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(day) { return L("今天", "Today") }
        if cal.isDateInYesterday(day) { return L("昨天", "Yesterday") }
        let locale = AppLanguage.current.locale
        if Self.cachedFormatterLocaleID != locale.identifier {
            Self.cachedFormatterLocaleID = locale.identifier
            Self.cachedThisYearFormatter.locale = locale
            Self.cachedThisYearFormatter.setLocalizedDateFormatFromTemplate("MMMMd")
            Self.cachedWithYearFormatter.locale = locale
            Self.cachedWithYearFormatter.setLocalizedDateFormatFromTemplate("yMMMMd")
        }
        let sameYear = cal.isDate(day, equalTo: Date(), toGranularity: .year)
        return (sameYear ? Self.cachedThisYearFormatter : Self.cachedWithYearFormatter).string(from: day)
    }
}

private struct TactileTapStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .opacity(configuration.isPressed ? 0.82 : 1)
            .animation(.easeOut(duration: 0.10), value: configuration.isPressed)
    }
}

private struct HistoryCardRow: View {
    let entry: HistoryEntry
    let onDelete: () -> Void

    @State private var copied = false
    @State private var copyTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Text(entry.mode.title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Ink.primary)
                Text(entry.date, format: .dateTime.hour().minute())
                    .font(Ink.mono(11.5))
                    .foregroundStyle(Ink.tertiary)
                if entry.delivered == .copied {
                    T4Badge(text: L("已复制", "Copied"))
                }
                Spacer()
                Button {
                    UIPasteboard.general.string = entry.finalText
                    copied = true
                    copyTask?.cancel()
                    copyTask = Task {
                        try? await Task.sleep(for: .milliseconds(1400))
                        if !Task.isCancelled { copied = false }
                    }
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 13))
                        .foregroundStyle(copied ? Ink.forest : Ink.tertiary)
                        .frame(width: 30, height: 26)
                }
                .buttonStyle(.plain)

                Button(role: .destructive, action: onDelete) {
                    Image(systemName: "trash")
                        .font(.system(size: 13))
                        .foregroundStyle(Ink.tertiary)
                        .frame(width: 30, height: 26)
                }
                .buttonStyle(.plain)
            }

            Text(entry.finalText)
                .font(.system(size: 15))
                .lineSpacing(3.5)
                .foregroundStyle(Ink.primary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)

            if let note = entry.note, !note.isEmpty {
                Text(note)
                    .font(.system(size: 12))
                    .foregroundStyle(Ink.amber)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .onDisappear { copyTask?.cancel() }
    }
}

/// Calm full-screen confirmation when the keyboard wakes the host app.
struct SessionStartedView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var session: VoiceSession
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            // Subtle top-left visual nudge pointing right toward iOS's system back breadcrumb
            HStack {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.up.left")
                        .font(.system(size: 12, weight: .bold))
                    Text(L("点左上角秒回刚才的 App", "Tap top-left to jump back"))
                        .font(.system(size: 12.5, weight: .semibold))
                }
                .foregroundStyle(Ink.forest)
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background(Ink.forestSoft, in: Capsule())
                Spacer()
            }
            .padding(.horizontal, 18)
            .padding(.top, 10)

            Spacer()
            VStack(spacing: 18) {
                ZStack {
                    Circle()
                        .fill(Ink.forestSoft)
                        .frame(width: 110, height: 110)
                    Circle()
                        .fill(Ink.primary)
                        .frame(width: 86, height: 86)
                    Image(systemName: "checkmark")
                        .font(.system(size: 32, weight: .bold))
                        .foregroundStyle(Ink.paper)
                }
                Text(L("后台语音引擎已就绪", "Voice Engine Armed"))
                    .font(.system(size: 24, weight: .bold))
                    .foregroundStyle(Ink.primary)
                Text(L("直接切回刚才的 App，按住键盘中央圆钮即可秒开语音。\n在「设置 › 闲置自动关闭」选「一直待命」可避免重复唤醒。", "Switch back to your previous app and hold the mic orb to speak.\nSet Idle Timeout to Always On in Settings to stay armed."))
                    .font(.system(size: 14.5))
                    .foregroundStyle(Ink.secondary)
                    .multilineTextAlignment(.center)
                    .lineSpacing(3.5)
                    .padding(.horizontal, 28)
            }
            Spacer()
            Button(L("留在 Type4Me", "Stay in Type4Me")) {
                model.showsSessionStarted = false
                dismiss()
            }
            .buttonStyle(SecondaryPaperButtonStyle())
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Ink.paper.ignoresSafeArea())
    }
}
