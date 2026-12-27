import SwiftUI
import UIKit

/// Editorial Ink Home: archival paper masthead, interactive session status,
/// oversized serif today-count hero, active ASR/LLM readout, and day-grouped
/// manuscript feed.
struct HomeView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var session: VoiceSession
    @EnvironmentObject private var history: HistoryStore
    @ObservedObject private var modes = ModeStore.shared

    @State private var query = ""
    @State private var filter: DictationMode?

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
            VStack(alignment: .leading, spacing: 0) {
                masthead
                    .padding(.bottom, 16)
                Hairline()

                heroBand
                    .padding(.vertical, 18)
                Hairline()

                if !AppSettings.syncedFromMac {
                    syncBanner
                        .padding(.top, 16)
                }

                if let err = session.lastError, !err.isEmpty {
                    errorNotice(err)
                        .padding(.top, 14)
                }

                manuscriptFeed
                    .padding(.top, 18)
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 96)
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.immediately)
        .background(Ink.paper.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
    }

    // MARK: - Masthead

    private var masthead: some View {
        HStack(alignment: .center) {
            Text("Type4Me.")
                .font(Ink.serif(26, weight: .bold))
                .foregroundStyle(Ink.primary)
                .accessibilityAddTraits(.isHeader)

            Spacer()

            Button { model.toggleSession() } label: {
                HStack(spacing: 6) {
                    Circle()
                        .fill(statusDotColor)
                        .frame(width: 7, height: 7)
                    Text(statusTitle)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(statusTextColor)
                }
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background(statusBackground, in: Capsule())
                .overlay(Capsule().strokeBorder(statusBorder, lineWidth: 0.75))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(statusTitle)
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
        case .off: return Ink.secondary
        }
    }

    private var statusBackground: Color {
        switch session.status {
        case .recording: return Ink.vermilionSoft
        case .idle, .processing: return Ink.forestSoft
        case .off: return Ink.surface
        }
    }

    private var statusBorder: Color {
        session.status == .off ? Ink.hairlineStrong : .clear
    }

    private var statusTitle: String {
        switch session.status {
        case .recording: return L("正在录音", "Recording")
        case .processing: return L("正在处理", "Processing")
        case .idle: return L("后台待命中", "Armed")
        case .off: return L("点击开启待命", "Tap to Arm")
        }
    }

    // MARK: - Hero Stats & Active Engine

    private var heroBand: some View {
        let savedMinutes = max(0, Int(round(Double(history.todayCharacterCount) / 130.0)))
        return HStack(alignment: .bottom, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text("\(history.todayCharacterCount)")
                    .font(Ink.serif(44, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(Ink.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(savedMinutes > 0
                    ? L("今日口述成文 · 约省 \(savedMinutes) 分钟", "Today's words · ~\(savedMinutes) min saved")
                    : L("今日口述字数 · 累计 \(history.totalCharacterCount) 字", "Today's words · \(history.totalCharacterCount) total"))
                    .font(.system(size: 12.5))
                    .foregroundStyle(Ink.secondary)
            }

            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: 6) {
                Button { model.openSettingsRoute(.asr) } label: {
                    engineTag(
                        label: L("听写", "ASR"),
                        name: ConfigStore.asr.map { ProviderNames.asr($0.provider) } ?? L("未配置", "Unset"),
                        configured: ConfigStore.asr != nil
                    )
                }
                .buttonStyle(.plain)

                Button { model.openSettingsRoute(.llm) } label: {
                    engineTag(
                        label: L("润色", "LLM"),
                        name: ConfigStore.llm.map { ProviderNames.llm($0.provider) } ?? L("未配置", "Unset"),
                        configured: ConfigStore.llm != nil
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func engineTag(label: String, name: String, configured: Bool) -> some View {
        HStack(spacing: 5) {
            Text(name)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(configured ? Ink.primary : Ink.vermilion)
                .lineLimit(1)
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(Ink.tertiary)
        }
    }

    // MARK: - Sync & Error Banners

    private var syncBanner: some View {
        HStack(spacing: 12) {
            T4IconBadge(symbol: "qrcode.viewfinder", tint: Ink.primary, background: Ink.surfaceMuted, size: 38)
            VStack(alignment: .leading, spacing: 2) {
                Text(L("从 Mac 扫码同步", "Sync from Mac"))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Ink.primary)
                Text(L("一键带入识别模型、热词与片段替换", "Bring over ASR, LLM, hotwords & snippets"))
                    .font(.system(size: 12.5))
                    .foregroundStyle(Ink.secondary)
            }
            Spacer(minLength: 4)
            Button(L("扫码", "Scan")) { model.openScanner() }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Ink.paper)
                .padding(.horizontal, 14)
                .frame(height: 32)
                .background(Ink.primary, in: Capsule())
        }
        .editorialCard(padding: 14)
    }

    private func errorNotice(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(Ink.vermilion)
            Text(message)
                .font(.system(size: 13))
                .foregroundStyle(Ink.vermilion)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Ink.vermilionSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - Manuscript Feed

    @ViewBuilder
    private var manuscriptFeed: some View {
        if history.entries.isEmpty {
            VStack(spacing: 10) {
                Text("“")
                    .font(Ink.serif(44, weight: .regular))
                    .foregroundStyle(Ink.hairlineStrong)
                    .padding(.bottom, -14)
                Text(L("还没有口述手稿", "No dictations yet"))
                    .font(Ink.serif(19, weight: .semibold))
                    .foregroundStyle(Ink.primary)
                Text(L(
                    "在微信、备忘录或任意输入框切换到 Type4Me 键盘，按住胶囊说话即可成文。",
                    "Switch to the Type4Me keyboard in any app and hold the capsule to dictate."
                ))
                .font(.system(size: 13.5))
                .foregroundStyle(Ink.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 12)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 36)
        } else {
            VStack(alignment: .leading, spacing: 12) {
                searchBar
                filterStrip

                if groupedDays.isEmpty {
                    VStack(spacing: 10) {
                        Text(L("没有匹配的记录", "No matching entries"))
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(Ink.secondary)
                        Button(L("清除筛选", "Clear Filters")) {
                            query = ""
                            filter = nil
                        }
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Ink.primary)
                        .padding(.horizontal, 14)
                        .frame(height: 32)
                        .background(Ink.surface, in: Capsule())
                        .overlay(Capsule().strokeBorder(Ink.hairlineStrong, lineWidth: 0.75))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 36)
                } else {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        ForEach(groupedDays, id: \.day) { group in
                            VStack(alignment: .leading, spacing: 0) {
                                Text(dayTitle(group.day))
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(Ink.tertiary)
                                    .tracking(0.5)
                                    .padding(.bottom, 8)
                                    .accessibilityAddTraits(.isHeader)

                                LazyVStack(spacing: 0) {
                                    ForEach(Array(group.entries.enumerated()), id: \.element.id) { idx, entry in
                                        if idx > 0 { Hairline() }
                                        ManuscriptRow(entry: entry) {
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
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14))
                .foregroundStyle(Ink.tertiary)
            TextField(L("检索口述手稿", "Search transcripts"), text: $query)
                .font(.system(size: 15))
                .textFieldStyle(.plain)
                .submitLabel(.search)
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Ink.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L("清除搜索", "Clear search"))
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 40)
        .background(Ink.surface, in: Capsule())
        .overlay(Capsule().strokeBorder(Ink.hairline, lineWidth: 0.75))
    }

    private var filterStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                filterChip(L("全部", "All"), selected: filter == nil) { filter = nil }
                ForEach(modes.modes.map(DictationMode.init)) { mode in
                    filterChip(mode.title, selected: filter == mode) { filter = mode }
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func filterChip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            withAnimation(.easeOut(duration: 0.16)) { action() }
        } label: {
            Text(title)
                .font(.system(size: 13, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? Ink.paper : Ink.secondary)
                .padding(.horizontal, 13)
                .frame(height: 30)
                .background(selected ? Ink.primary : Ink.surface, in: Capsule())
                .overlay(Capsule().strokeBorder(selected ? .clear : Ink.hairline, lineWidth: 0.75))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    private func dayTitle(_ day: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(day) { return L("今天 · TODAY", "TODAY") }
        if cal.isDateInYesterday(day) { return L("昨天 · YESTERDAY", "YESTERDAY") }
        let df = DateFormatter()
        df.locale = AppLanguage.current.locale
        df.setLocalizedDateFormatFromTemplate(cal.isDate(day, equalTo: Date(), toGranularity: .year) ? "MMMMd" : "yMMMMd")
        return df.string(from: day)
    }
}

private struct ManuscriptRow: View {
    let entry: HistoryEntry
    let onDelete: () -> Void

    @State private var copied = false
    @State private var copyTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Text(entry.mode.title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Ink.primary)
                Text("·")
                    .foregroundStyle(Ink.tertiary)
                Text(entry.date, format: .dateTime.hour().minute())
                    .font(Ink.mono(11))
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
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(copied ? Ink.forest : Ink.tertiary)
                        .frame(width: 30, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L("复制全文", "Copy text"))

                Button(role: .destructive, action: onDelete) {
                    Image(systemName: "trash")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Ink.tertiary)
                        .frame(width: 30, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L("删除记录", "Delete entry"))
            }

            Text(entry.finalText)
                .font(.system(size: 15))
                .lineSpacing(3.5)
                .foregroundStyle(Ink.primary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)

            if let note = entry.note, !note.isEmpty {
                Text(note)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Ink.amber)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .onDisappear { copyTask?.cancel() }
    }
}

/// Shown when the keyboard jumped into the app to arm the background voice session.
struct SessionStartedView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var session: VoiceSession
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            Spacer()
            VStack(spacing: 18) {
                ZStack {
                    Circle()
                        .fill(Ink.forestSoft)
                        .frame(width: 84, height: 84)
                    InkWaveVisualizer(meter: session.meter, active: true, processing: false, color: Ink.forest, barCount: 5, maxHeight: 28)
                }
                Text(L("后台语音引擎已就绪", "Voice Engine Armed"))
                    .font(Ink.serif(26, weight: .bold))
                    .foregroundStyle(Ink.primary)
                    .multilineTextAlignment(.center)
                Text(L(
                    "现在切回刚才的 App，在键盘上按住胶囊即可直接口述。",
                    "Return to your previous app and hold the mic capsule on the keyboard."
                ))
                .font(.system(size: 15))
                .foregroundStyle(Ink.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
            }
            Spacer()
            Button(L("留在首页", "Stay on Home")) {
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
