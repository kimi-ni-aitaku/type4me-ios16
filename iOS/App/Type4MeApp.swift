import AVFoundation
import SwiftUI
import Type4MeTransferCore

@main
struct Type4MeApp: App {
    @StateObject private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .environmentObject(model.session)
                .environmentObject(model.history)
                .environmentObject(model.log)
                .onOpenURL { model.handle(url: $0) }
                .t4OnChange(of: scenePhase) { _, phase in
                    model.log.add(L("App 状态：\(phase)（会话 \(model.session.status)）", "App phase: \(phase) (\(model.session.status))"))
                    if phase == .active { model.didBecomeActive() }
                    if phase == .background { model.showsSessionStarted = false }
                }
        }
    }
}

enum AppLinks {
    @MainActor
    static func openSystemSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }

    /// Deep-links directly into iOS Settings › General › Keyboard › Keyboards on iOS 16
    /// (falling back cleanly to Type4Me's own Settings page if restricted).
    @MainActor
    static func openKeyboardSettings() {
        let candidates = [
            "App-prefs:General&path=Keyboard/KEYBOARDS",
            "App-prefs:root=General&path=Keyboard/KEYBOARDS",
            UIApplication.openSettingsURLString,
        ]
        openFirstSupported(candidates, index: 0)
    }

    @MainActor
    private static func openFirstSupported(_ urls: [String], index: Int) {
        guard index < urls.count, let url = URL(string: urls[index]) else { return }
        UIApplication.shared.open(url, options: [:]) { success in
            guard !success else { return }
            Task { @MainActor in
                openFirstSupported(urls, index: index + 1)
            }
        }
    }
}

enum AppTab: Hashable {
    case home, history, vocabulary, settings
}

struct PendingImport: Identifiable {
    let id = UUID()
    let payload: Type4MeTransferPayload
}

/// Single modal coordinator preventing iOS 16 simultaneous-sheet presentation drops.
enum ActiveSheet: Identifiable {
    case scanner(seed: String?)
    case importPayload(PendingImport)
    case aiConsent

    var id: String {
        switch self {
        case .scanner(let seed): return "scanner:\(seed ?? "")"
        case .importPayload(let p): return "import:\(p.id.uuidString)"
        case .aiConsent: return "consent"
        }
    }
}

@MainActor
final class AppModel: ObservableObject {
    let history = HistoryStore()
    let log = DiagnosticsLog()
    let session: VoiceSession

    @Published var onboardingCompleted = AppSettings.onboardingCompleted
    @Published var keyboardSeen = SharedSettings.keyboardLastSeen != nil
    @Published var activeSheet: ActiveSheet?
    @Published var showsSessionStarted = false
    @Published var configVersion = 0
    @Published var tab: AppTab = .home
    @Published var settingsPath: [SettingsRoute] = []
    @Published private(set) var language = AppLanguage.current

    private var queuedSheet: ActiveSheet?
    private var pendingSessionStart: (trigger: String, confirm: Bool)?
    private var pendingShowSessionStarted = false
    private var keyboardToken: DarwinNotifier.Token?

    init() {
        session = VoiceSession(history: history, log: log)
        ConfigStore.refreshSharedFlags()
        ModeLibrary.addIntelliSenseIfNeeded()
        keyboardToken = DarwinNotifier.shared.observe(DarwinName.keyboardAppeared) { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.keyboardSeen = true
                if self.session.status == .recording || self.session.status == .processing {
                    self.log.add(L("\(self.session.status) 时键盘重新出现", "Keyboard reappeared during \(self.session.status)"))
                }
            }
        }
    }

    var hasConfig: Bool { ConfigStore.asr != nil }
    var micGranted: Bool { AVAudioSession.sharedInstance().recordPermission == .granted }

    func present(_ sheet: ActiveSheet) {
        if activeSheet != nil {
            queuedSheet = sheet
            activeSheet = nil
        } else {
            activeSheet = sheet
        }
    }

    func sheetDismissed() {
        if let next = queuedSheet {
            queuedSheet = nil
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(60))
                if self.activeSheet == nil { self.activeSheet = next }
            }
            return
        }
        if pendingShowSessionStarted {
            pendingShowSessionStarted = false
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(60))
                if self.activeSheet == nil, self.session.isActive {
                    self.showsSessionStarted = true
                }
            }
        }
    }

    func openScanner(seed: String? = nil) { present(.scanner(seed: seed)) }

    func finishScan(payload: Type4MeTransferPayload) {
        present(.importPayload(PendingImport(payload: payload)))
    }

    func handle(url: URL) {
        guard url.scheme?.lowercased() == SharedContainer.urlScheme else { return }
        switch url.host?.lowercased() {
        case Type4MeTransferCodec.urlHost.lowercased():
            if let payload = try? Type4MeTransferCodec.decode(url.absoluteString) {
                present(.importPayload(PendingImport(payload: payload)))
            } else {
                openScanner(seed: url.absoluteString)
            }
        case "session":
            startSession(trigger: L("从键盘跳转", "opened from keyboard"), confirm: true)
        case "settings":
            tab = .settings
            settingsPath = []
        default:
            break
        }
    }

    func setLanguage(_ override: AppLanguage?) {
        AppLanguage.override = override
        language = AppLanguage.current
        DarwinNotifier.post(DarwinName.configChanged)
    }

    func didBecomeActive() {
        AppLanguage.reload()
        if language != AppLanguage.current { language = AppLanguage.current }
        keyboardSeen = SharedSettings.keyboardLastSeen != nil
        history.refreshDayRollover()
        session.appDidBecomeActive()
        guard onboardingCompleted, hasConfig, micGranted, !session.isActive else { return }
        guard activeSheet == nil else { return }
        startSession(trigger: L("打开 App", "app opened"))
    }

    func startSession(trigger: String, confirm: Bool = false) {
        guard AIConsent.isGranted else {
            pendingSessionStart = (trigger, confirm)
            present(.aiConsent)
            return
        }
        session.startSession(trigger: trigger)
        if confirm, session.isActive { showsSessionStarted = true }
    }

    func toggleSession() {
        let gen = UIImpactFeedbackGenerator(style: .light)
        gen.impactOccurred()
        // Yield one frame so the button press visual settles before AVAudioSession XPC runs.
        Task { @MainActor in
            await Task.yield()
            if self.session.isActive {
                self.session.endSession(reason: L("手动关闭", "turned off manually"))
            } else {
                self.startSession(trigger: L("手动开启", "manual toggle"))
            }
        }
    }

    func answerAIConsent(agreed: Bool) {
        let wasPresentingSheet = (activeSheet != nil)
        activeSheet = nil
        let pending = pendingSessionStart
        pendingSessionStart = nil
        guard agreed else { return }
        AIConsent.grant()
        log.add(L(
            "已同意向 \(AIConsent.recipients.map(\.name).joined(separator: "、")) 发送语音与文本",
            "Granted AI consent for \(AIConsent.recipients.map(\.name).joined(separator: ", "))"
        ))
        if let pending, micGranted, !session.isActive {
            // Defer `.fullScreenCover` presentation until the consent sheet finishes dismissing on iOS 16.
            session.startSession(trigger: pending.trigger)
            if pending.confirm, session.isActive {
                if wasPresentingSheet {
                    pendingShowSessionStarted = true
                } else {
                    showsSessionStarted = true
                }
            }
        }
    }

    func revokeAIConsent() {
        AIConsent.revokeAll()
        session.endSession(reason: L("撤回第三方 AI 服务授权", "third-party AI consent withdrawn"))
        configVersion += 1
    }

    func completeOnboarding() {
        AppSettings.onboardingCompleted = true
        onboardingCompleted = true
        didBecomeActive()
    }

    func importConfig(_ payload: Type4MeTransferPayload, selection: ConfigStore.ImportSelection) throws {
        try ConfigStore.save(payload, selection: selection)
        let modes = (payload.modes ?? []).filter { selection.modes.contains($0.id) }
        if !modes.isEmpty { ModeStore.shared.applySync(modes) }
        let hotwords = selection.hotwords ? (payload.hotwords ?? []) : []
        let snippets = selection.snippets ? (payload.snippets ?? []) : []
        if !hotwords.isEmpty || !snippets.isEmpty {
            VocabularyStore.shared.applySync(hotwords: hotwords, snippets: snippets)
        }
        if selection.textOutput, let textOutput = payload.textOutput {
            TextOutputSettings.apply(textOutput)
        }
        AppSettings.syncedFromMac = true
        configVersion += 1
        let asrCount = payload.allASRs.filter { selection.asrs.contains($0.provider) }.count
        let llmCount = payload.allLLMs.filter { selection.llms.contains($0.provider) }.count
        log.add(L(
            "已从 \(payload.sourceName ?? "Mac") 同步：识别 \(asrCount)、模型 \(llmCount)、模式 \(modes.count)、热词 \(hotwords.count)、替换 \(snippets.count)",
            "Synced from \(payload.sourceName ?? "Mac"): \(asrCount) ASR, \(llmCount) LLM, \(modes.count) modes, \(hotwords.count) hotwords, \(snippets.count) snippets"
        ))
        if onboardingCompleted, hasConfig, micGranted, !session.isActive {
            if AIConsent.isGranted {
                session.startSession(trigger: L("导入配置", "after import"))
            } else {
                pendingSessionStart = (L("导入配置", "after import"), false)
                queuedSheet = .aiConsent
            }
        }
    }

    func openSettingsRoute(_ route: SettingsRoute) {
        tab = .settings
        settingsPath = [route]
    }
}

struct RootView: View {
    @EnvironmentObject private var model: AppModel

    private var showsDock: Bool {
        !(model.tab == .settings && !model.settingsPath.isEmpty)
    }

    var body: some View {
        Group {
            if model.onboardingCompleted {
                ZStack(alignment: .bottom) {
                    // Keep all 4 NavigationStacks mounted so switching tabs is instant (<2 ms)
                    // with zero UINavigationController teardown/recreation stutter.
                    ZStack {
                        tabContainer(.home) {
                            NavigationStack { HomeView() }
                        }
                        tabContainer(.history) {
                            NavigationStack { HistoryTabView() }
                        }
                        tabContainer(.vocabulary) {
                            NavigationStack { VocabularyStudioView() }
                        }
                        tabContainer(.settings) {
                            NavigationStack(path: $model.settingsPath) {
                                SettingsView()
                                    .navigationDestination(for: SettingsRoute.self) { $0.destination }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    FloatingTabPill(selection: $model.tab)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 8)
                        .offset(y: showsDock ? 0 : 96)
                        .opacity(showsDock ? 1 : 0)
                        .allowsHitTesting(showsDock)
                        .animation(.easeOut(duration: 0.20), value: showsDock)
                }
            } else {
                OnboardingView()
            }
        }
        .tint(Ink.primary)
        .id(model.language)
        .environment(\.locale, model.language.locale)
        .sheet(item: $model.activeSheet, onDismiss: { model.sheetDismissed() }) { sheet in
            switch sheet {
            case .scanner(let seed):
                ConfigScannerSheet(seed: seed) { payload in
                    model.finishScan(payload: payload)
                }
            case .importPayload(let pending):
                NavigationStack { ImportView(payload: pending.payload) }
            case .aiConsent:
                AIConsentView()
                    .interactiveDismissDisabled()
            }
        }
        .fullScreenCover(isPresented: $model.showsSessionStarted) {
            SessionStartedView()
        }
    }

    @ViewBuilder
    private func tabContainer<Content: View>(_ tab: AppTab, @ViewBuilder content: () -> Content) -> some View {
        let active = model.tab == tab
        content()
            .opacity(active ? 1 : 0)
            .allowsHitTesting(active)
            .accessibilityHidden(!active)
            .zIndex(active ? 1 : 0)
    }
}

/// Crisp floating 4-tab capsule bar with single-pass material and matched-geometry pill glide.
private struct FloatingTabPill: View {
    @Binding var selection: AppTab
    @Namespace private var pillNS

    private static let selectionHaptic = UISelectionFeedbackGenerator()

    var body: some View {
        HStack(spacing: 2) {
            tabItem(.home, icon: "house", activeIcon: "house.fill", title: L("首页", "Home"))
            tabItem(.history, icon: "clock.arrow.circlepath", activeIcon: "clock.arrow.circlepath", title: L("历史记录", "History"))
            tabItem(.vocabulary, icon: "book.closed", activeIcon: "book.closed.fill", title: L("词典", "Dictionary"))
            tabItem(.settings, icon: "gearshape", activeIcon: "gearshape.fill", title: L("设置", "Settings"))
        }
        .padding(5)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Ink.hairline.opacity(0.65), lineWidth: 0.5))
        .shadow(color: Color.black.opacity(0.08), radius: 10, y: 4)
    }

    private func tabItem(_ tab: AppTab, icon: String, activeIcon: String, title: String) -> some View {
        let active = selection == tab
        return Button {
            guard selection != tab else { return }
            Self.selectionHaptic.selectionChanged()
            // Switch tab immediately; only the pill highlight slides smoothly.
            selection = tab
        } label: {
            ZStack {
                if active {
                    Capsule()
                        .fill(Ink.dockActivePill)
                        .matchedGeometryEffect(id: "activeTabPill", in: pillNS)
                }
                VStack(spacing: 3) {
                    Image(systemName: active ? activeIcon : icon)
                        .font(.system(size: 17, weight: active ? .semibold : .regular))
                    Text(title)
                        .font(.system(size: 10.5, weight: active ? .semibold : .medium))
                        .lineLimit(1)
                }
                .foregroundStyle(active ? Ink.primary : Ink.secondary)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 48)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .animation(.interactiveSpring(response: 0.24, dampingFraction: 0.86), value: selection)
        .accessibilityAddTraits(active ? [.isButton, .isSelected] : .isButton)
    }
}
