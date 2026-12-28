import SwiftUI
import Type4MeTransferCore

enum SettingsRoute: Hashable {
    case asr, llm, modes, hotwords, snippets, appIcon, diagnostics

    @MainActor @ViewBuilder var destination: some View {
        switch self {
        case .asr: ASRSettingsView()
        case .llm: LLMSettingsView()
        case .modes: ModeSettingsView()
        case .hotwords: VocabularyStudioView(selectedTab: .hotwords, embeddedInNavigation: true)
        case .snippets: VocabularyStudioView(selectedTab: .snippets, embeddedInNavigation: true)
        case .appIcon: AppIconSettingsView()
        case .diagnostics: DiagnosticsView()
        }
    }
}

/// Typeless-inspired Settings ("设置"): airy borderless soft-mist cards, live
/// background-engine status banner, and zero per-render Keychain stalls.
struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var session: VoiceSession
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var modes = ModeStore.shared
    @ObservedObject private var appIcon = AppIconStore.shared

    @State private var previewMeter = AudioLevelMeter()

    @State private var timeout = AppSettings.sessionTimeoutMinutes
    @State private var keyHaptics = SharedSettings.keyHaptics
    @State private var keySounds = SharedSettings.keySounds
    @State private var keyboardClipboard = SharedSettings.keyboardClipboard
    @State private var alwaysShowKeyboardLiveText = SharedSettings.alwaysShowKeyboardLiveText
    @State private var orbStyle = SharedSettings.orbStyle
    @State private var intelliSenseContext = SharedSettings.intelliSenseContext
    @State private var language = AppLanguage.override?.rawValue ?? "system"
    @State private var cjkSpacing = TextOutputSettings.cjkSpacing
    @State private var trailingPunctuation = TextOutputSettings.trailingPunctuation
    @State private var cornerQuotes = TextOutputSettings.cornerQuotes
    @State private var confirmClearConfig = false
    @State private var modeNotice: String?
    @State private var memoryBadge = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text(L("设置", "Settings"))
                    .font(.system(size: 32, weight: .bold))
                    .foregroundStyle(Ink.primary)
                    .padding(.top, 8)
                    .accessibilityAddTraits(.isHeader)

                engineStatusBanner
                servicesSection
                modesSection
                syncSection
                textOutputSection
                keyboardSection
                standbyAndPrivacySection
                generalSection
                dangerSection
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 104)
        }
        .scrollIndicators(.hidden)
        .background(Ink.paper.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .onAppear { memoryBadge = SharedLog.memorySummary }
        .t4OnChange(of: model.configVersion) { _, _ in syncLocalState() }
        .alert(L("重置全部配置与词典？", "Reset all settings & dictionary?"), isPresented: $confirmClearConfig) {
            Button(L("重置", "Reset"), role: .destructive) {
                session.endSession(reason: L("重置配置", "configuration reset"))
                ConfigStore.clearAll()
                VocabularyStore.shared.clear()
                ModeStore.shared.resetToDefaults()
                AppSettings.syncedFromMac = false
                model.configVersion += 1
            }
            Button(L("取消", "Cancel"), role: .cancel) {}
        }
    }

    private func syncLocalState() {
        cjkSpacing = TextOutputSettings.cjkSpacing
        trailingPunctuation = TextOutputSettings.trailingPunctuation
        cornerQuotes = TextOutputSettings.cornerQuotes
        timeout = AppSettings.sessionTimeoutMinutes
    }

    // MARK: - Live Session Banner (matching Typeless's top status card)

    private var engineStatusBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Circle()
                    .fill(session.isActive ? Ink.forest : Ink.vermilion)
                    .frame(width: 9, height: 9)
                Text(session.isActive ? L("后台引擎：待命中", "Background Engine: Armed") : L("后台引擎：已关闭", "Background Engine: Off"))
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Ink.primary)
                Spacer()
                Button(session.isActive ? L("关闭", "Stop") : L("开启", "Arm")) {
                    model.toggleSession()
                }
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(Ink.primary)
                .padding(.horizontal, 14)
                .frame(height: 32)
                .background(Ink.surfaceElevated, in: Capsule())
            }
            Text(session.isActive
                ? L("在任意 App 切到 Type4Me 键盘即可秒开语音识别，无需再切回主程序。", "Ready to dictate in any app immediately without switching back.")
                : L("点右上角「开启」，键盘即可在后台直接调用麦克风与云端识别。", "Tap Arm so the keyboard can capture audio seamlessly in the background."))
                .font(.system(size: 13))
                .foregroundStyle(Ink.secondary)
                .lineSpacing(2)
        }
        .editorialCard(padding: 16)
    }

    // MARK: - Sections

    private var servicesSection: some View {
        let asr = ConfigStore.asr
        let llm = ConfigStore.llm
        return VStack(alignment: .leading, spacing: 8) {
            EditorialSectionHeader(title: L("识别与润色模型", "Speech & Text Models"))
            VStack(spacing: 0) {
                navRow(
                    route: .asr,
                    symbol: "waveform",
                    title: L("语音识别服务", "Speech Service"),
                    subtitle: asr.map { "\(ProviderNames.asr($0.provider)) · \(PhoneASR.summary(for: $0))" } ?? L("未配置", "Not configured"),
                    ok: SharedSettings.asrConfigured
                )
                Hairline()
                navRow(
                    route: .llm,
                    symbol: "text.bubble",
                    title: L("文本润色模型", "Text Model"),
                    subtitle: llm.map { "\(ProviderNames.llm($0.provider)) · \($0.fields["model"] ?? "")" } ?? L("可选 · 仅用原文可不填", "Optional"),
                    ok: SharedSettings.llmConfigured
                )
            }
            .editorialCard(padding: 0)
        }
    }

    private var modesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            EditorialSectionHeader(title: L("键盘模式", "Keyboard Modes")) {
                Button(L("排序与管理", "Manage")) {
                    model.settingsPath.append(.modes)
                }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Ink.cobalt)
            }

            VStack(spacing: 0) {
                ForEach(Array(modes.modes.enumerated()), id: \.element.id) { idx, mode in
                    if idx > 0 { Hairline() }
                    Button {
                        if !modes.setOnKeyboard(!mode.onKeyboard, id: mode.id) {
                            modeNotice = L("键盘上至少保留 1 个模式。", "Keep at least 1 mode on the keyboard.")
                        } else {
                            modeNotice = nil
                        }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: mode.onKeyboard ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 19))
                                .foregroundStyle(mode.onKeyboard ? Ink.primary : Ink.hairlineStrong)
                            Text(mode.displayName)
                                .font(.system(size: 15.5, weight: .medium))
                                .foregroundStyle(Ink.primary)
                            Spacer()
                            if mode.onKeyboard {
                                T4Badge(text: L("键盘显示", "Shown"), tint: Ink.forest, fill: Ink.forestSoft)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 13)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .editorialCard(padding: 0)

            if let modeNotice {
                Text(modeNotice).font(.system(size: 12)).foregroundStyle(Ink.vermilion).padding(.horizontal, 4)
            }
        }
    }

    private var syncSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            EditorialSectionHeader(title: L("从 Mac 同步", "Mac Sync"))
            Button { model.openScanner() } label: {
                HStack(spacing: 12) {
                    T4IconBadge(symbol: "qrcode.viewfinder")
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("扫码同步 Mac 配置", "Scan Mac QR Code"))
                            .font(.system(size: 15.5, weight: .medium))
                            .foregroundStyle(Ink.primary)
                        Text(L("一键同步识别服务、模型、模式与词典", "Sync models, modes and dictionary"))
                            .font(.system(size: 12.5))
                            .foregroundStyle(Ink.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Ink.tertiary)
                }
                .padding(14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .editorialCard(padding: 0)
        }
    }

    private var textOutputSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            EditorialSectionHeader(title: L("文本排版", "Typography & Output"))
            VStack(spacing: 0) {
                pickerRow(L("盘古之白", "Pangu Spacing"), selection: $cjkSpacing) {
                    ForEach(CJKSpacingMode.allCases, id: \.self) { Text(TextOutputSettings.name($0)).tag($0) }
                }
                .t4OnChange(of: cjkSpacing) { _, val in TextOutputSettings.cjkSpacing = val }
                Hairline()
                pickerRow(L("去句末标点", "Trailing Punctuation"), selection: $trailingPunctuation) {
                    ForEach([TrailingPunctuationMode.off, .period, .all], id: \.self) { Text(TextOutputSettings.name($0)).tag($0) }
                }
                .t4OnChange(of: trailingPunctuation) { _, val in TextOutputSettings.trailingPunctuation = val }
                Hairline()
                toggleRow(L("用『』代替‘’", "Use 『』 for ‘’"), isOn: $cornerQuotes)
                    .t4OnChange(of: cornerQuotes) { _, val in TextOutputSettings.cornerQuotes = val }
            }
            .editorialCard(padding: 0)
        }
    }

    private var keyboardSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            EditorialSectionHeader(title: L("键盘体验", "Keyboard"))
            VStack(spacing: 0) {
                orbStylePickerRow
                Hairline()
                toggleRow(L("按键震动", "Key Haptics"), isOn: $keyHaptics)
                    .t4OnChange(of: keyHaptics) { _, on in SharedSettings.keyHaptics = on }
                Hairline()
                toggleRow(L("按键音", "Key Sounds"), isOn: $keySounds)
                    .t4OnChange(of: keySounds) { _, on in SharedSettings.keySounds = on }
                Hairline()
                toggleRow(L("剪贴板快捷粘贴", "Clipboard Quick Paste"), isOn: $keyboardClipboard)
                    .t4OnChange(of: keyboardClipboard) { _, on in SharedSettings.keyboardClipboard = on }
                Hairline()
                toggleRow(L("键盘内常驻实时字幕（远程控屏推荐）", "Always Show Caption in Keyboard"), isOn: $alwaysShowKeyboardLiveText)
                .t4OnChange(of: alwaysShowKeyboardLiveText) { _, on in
                    SharedSettings.alwaysShowKeyboardLiveText = on
                    DarwinNotifier.post(DarwinName.configChanged)
                }
                Hairline()
                Button { AppLinks.openKeyboardSettings() } label: {
                    HStack(spacing: 12) {
                        T4IconBadge(symbol: "keyboard", size: 34)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L("系统键盘管理", "System Keyboards"))
                                .font(.system(size: 15.5, weight: .medium))
                                .foregroundStyle(Ink.primary)
                            Text(L("直达「通用 › 键盘 › 键盘」开启或调整顺序", "Jump straight to General › Keyboard › Keyboards"))
                                .font(.system(size: 12.5))
                                .foregroundStyle(Ink.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Ink.tertiary)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .editorialCard(padding: 0)

            if keyboardClipboard {
                HStack {
                    Text(L("如需免弹窗粘贴，请到系统设置开启「从其他 App 粘贴：允许」。", "Set Paste from Other Apps to Allow in Settings to skip prompts."))
                        .font(.system(size: 12))
                        .foregroundStyle(Ink.secondary)
                    Spacer()
                    Button(L("去设置", "Settings")) { AppLinks.openSystemSettings() }
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Ink.cobalt)
                }
                .padding(.horizontal, 4)
            }
        }
    }

    private var orbStylePickerRow: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L("语音球动效风格", "Voice Orb Style"))
                    .font(.system(size: 15.5, weight: .medium))
                    .foregroundStyle(Ink.primary)
                Spacer()
                Text(orbStyle.title)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(Ink.secondary)
            }

            HStack(spacing: 10) {
                ForEach(SharedSettings.OrbStyle.allCases, id: \.self) { style in
                    let selected = orbStyle == style
                    Button {
                        withAnimation(.spring(response: 0.24, dampingFraction: 0.82)) {
                            orbStyle = style
                        }
                        SharedSettings.orbStyle = style
                        DarwinNotifier.post(DarwinName.configChanged)
                    } label: {
                        VStack(spacing: 9) {
                            SignatureVoiceOrb(
                                style: style,
                                meter: previewMeter,
                                mood: style == .skyCloud ? .idle : .locked,
                                diameter: 54,
                                isDark: colorScheme == .dark
                            )
                            .frame(width: 68, height: 68)
                            .allowsHitTesting(false)

                            VStack(spacing: 2) {
                                HStack(spacing: 4) {
                                    Text(style.title)
                                        .font(.system(size: 13.5, weight: .semibold))
                                        .foregroundStyle(Ink.primary)
                                    if selected {
                                        Image(systemName: "checkmark.circle.fill")
                                            .font(.system(size: 12.5, weight: .semibold))
                                            .foregroundStyle(Ink.cobalt)
                                    }
                                }
                                Text(style.subtitle)
                                    .font(.system(size: 11))
                                    .foregroundStyle(Ink.secondary)
                                    .lineLimit(1)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .padding(.horizontal, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(selected ? Ink.cobaltSoft.opacity(0.65) : Ink.paper)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(selected ? Ink.cobalt : Ink.hairline, lineWidth: selected ? 1.5 : 0.75)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    private var standbyAndPrivacySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            EditorialSectionHeader(title: L("后台与隐私", "Standby & Privacy"))
            VStack(spacing: 0) {
                pickerRow(L("闲置自动关闭", "Idle Timeout"), selection: $timeout) {
                    Text(L("15 分钟", "15 min")).tag(15)
                    Text(L("1 小时", "1 hour")).tag(60)
                    Text(L("4 小时", "4 hours")).tag(240)
                    Text(L("一直待命", "Always On")).tag(0)
                }
                .t4OnChange(of: timeout) { _, mins in AppSettings.sessionTimeoutMinutes = mins }
                Hairline()
                toggleRow(L("读取输入框上下文", "Read Field Context"), isOn: $intelliSenseContext)
                    .t4OnChange(of: intelliSenseContext) { _, on in SharedSettings.intelliSenseContext = on }
                if !AppSettings.aiConsentKeys.isEmpty {
                    Hairline()
                    Button(role: .destructive) { model.revokeAIConsent() } label: {
                        Text(L("撤回第三方 AI 服务授权", "Withdraw AI Service Consent"))
                            .font(.system(size: 15))
                            .foregroundStyle(Ink.vermilion)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 13)
                    }
                    .buttonStyle(.plain)
                }
            }
            .editorialCard(padding: 0)
        }
    }

    private var generalSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            EditorialSectionHeader(title: L("通用与诊断", "General"))
            VStack(spacing: 0) {
                pickerRow(L("界面语言", "Language"), selection: $language) {
                    Text(L("跟随系统", "System")).tag("system")
                    Text("中文").tag(AppLanguage.zh.rawValue)
                    Text("English").tag(AppLanguage.en.rawValue)
                }
                .t4OnChange(of: language) { _, raw in
                    model.setLanguage(raw == "system" ? nil : AppLanguage(rawValue: raw))
                }
                if appIcon.isSupported {
                    Hairline()
                    navRow(route: .appIcon, symbol: "app.badge", title: L("应用图标", "App Icon"), subtitle: appIcon.current.title, ok: nil)
                }
                Hairline()
                navRow(route: .diagnostics, symbol: "waveform.path.ecg", title: L("诊断日志", "Diagnostics"), subtitle: memoryBadge.isEmpty ? L("查看运行与连接日志", "View runtime logs") : memoryBadge, ok: nil)
            }
            .editorialCard(padding: 0)
        }
    }

    private var dangerSection: some View {
        Button(role: .destructive) { confirmClearConfig = true } label: {
            Text(L("重置全部配置与词典", "Reset All Configuration"))
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Ink.vermilion)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
        }
        .buttonStyle(.plain)
        .editorialCard(padding: 0)
    }

    private func navRow(route: SettingsRoute, symbol: String, title: String, subtitle: String, ok: Bool?) -> some View {
        Button { model.settingsPath.append(route) } label: {
            HStack(spacing: 12) {
                T4IconBadge(symbol: symbol, size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 15.5, weight: .medium))
                        .foregroundStyle(Ink.primary)
                    Text(subtitle)
                        .font(.system(size: 12.5))
                        .foregroundStyle(ok == false ? Ink.vermilion : Ink.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if let ok {
                    Circle().fill(ok ? Ink.forest : Ink.hairlineStrong).frame(width: 7, height: 7)
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Ink.tertiary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func toggleRow(_ title: String, isOn: Binding<Bool>) -> some View {
        Toggle(title, isOn: isOn)
            .font(.system(size: 15.5))
            .tint(Ink.primary)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
    }

    private func pickerRow<V: Hashable, Content: View>(
        _ title: String,
        selection: Binding<V>,
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack {
            Text(title).font(.system(size: 15.5)).foregroundStyle(Ink.primary)
            Spacer()
            Picker(title, selection: selection) { content() }
                .labelsHidden()
                .tint(Ink.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
    }
}

struct AppIconSettingsView: View {
    @ObservedObject private var store = AppIconStore.shared
    @State private var pending: AppIconChoice?
    @State private var errorMessage: String?

    private let columns = [GridItem(.adaptive(minimum: 74), spacing: 12)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let errorMessage {
                    Text(errorMessage)
                        .font(.system(size: 13))
                        .foregroundStyle(Ink.vermilion)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Ink.vermilionSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                ForEach(AppIconChoice.Group.allCases) { group in
                    VStack(alignment: .leading, spacing: 10) {
                        EditorialSectionHeader(title: group.title)
                        LazyVGrid(columns: columns, spacing: 14) {
                            ForEach(group.choices) { choice in iconTile(choice) }
                        }
                        .editorialCard(padding: 16)
                    }
                }
            }
            .padding(20)
        }
        .editorialPage(title: L("应用图标", "App Icon"))
    }

    private func iconTile(_ choice: AppIconChoice) -> some View {
        let selected = store.current == choice
        let loading = pending == choice
        return Button {
            guard pending == nil else { return }
            pending = choice
            errorMessage = nil
            Task {
                do { try await store.select(choice) } catch { errorMessage = error.localizedDescription }
                pending = nil
            }
        } label: {
            VStack(spacing: 6) {
                ZStack {
                    choice.preview
                        .resizable()
                        .scaledToFill()
                        .frame(width: 58, height: 58)
                        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 13, style: .continuous)
                                .strokeBorder(selected ? Ink.primary : Ink.hairline, lineWidth: selected ? 2.5 : 0.75)
                        )
                    if loading {
                        ProgressView().tint(.white).padding(10).background(.black.opacity(0.45), in: Circle())
                    }
                }
                Text(choice.shortTitle)
                    .font(.system(size: 12, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Ink.primary : Ink.secondary)
                    .lineLimit(1)
            }
        }
        .buttonStyle(.plain)
        .disabled(pending != nil)
    }
}

struct DiagnosticsView: View {
    @State private var rawLog = ""
    @State private var loading = true
    @State private var copied = false

    private var lines: [String] {
        rawLog.split(separator: "\n", omittingEmptySubsequences: true).reversed().prefix(400).map(String.init)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(SharedLog.memorySummary)
                    .font(Ink.mono(11.5))
                    .foregroundStyle(Ink.secondary)
                Spacer()
                Button(copied ? L("已复制", "Copied") : L("复制日志", "Copy")) {
                    UIPasteboard.general.string = rawLog
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        copied = false
                    }
                }
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(copied ? Ink.forest : Ink.primary)

                Button(L("清空", "Clear"), role: .destructive) {
                    SharedLog.clear()
                    rawLog = ""
                }
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Ink.vermilion)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Ink.surface)
            Hairline()

            if loading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if lines.isEmpty {
                Text(L("暂无诊断记录", "No diagnostics yet"))
                    .font(.system(size: 14))
                    .foregroundStyle(Ink.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(Ink.mono(11.5))
                                .foregroundStyle(line.contains("[keyboard]") ? Ink.amber : Ink.primary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(14)
                }
            }
        }
        .editorialPage(title: L("诊断日志", "Diagnostics"))
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button { Task { await reload() } } label: { Image(systemName: "arrow.clockwise") }
            }
        }
        .task { await reload() }
    }

    private func reload() async {
        loading = true
        rawLog = await SharedLog.readAllAsync()
        loading = false
    }
}
