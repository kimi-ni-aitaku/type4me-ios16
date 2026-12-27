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
}

enum AppTab: Hashable {
    case home, vocabulary, settings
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
        guard let next = queuedSheet else { return }
        queuedSheet = nil
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(60))
            if self.activeSheet == nil {
                self.activeSheet = next
            }
        }
    }

    func openScanner(seed: String? = nil) {
        present(.scanner(seed: seed))
    }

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
        // Don't interrupt an active import or scanner sheet with AI consent.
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
        if session.isActive {
            session.endSession(reason: L("手动关闭", "turned off manually"))
        } else {
            startSession(trigger: L("首页开启", "home toggle"))
        }
    }

    func answerAIConsent(agreed: Bool) {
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
            startSession(trigger: pending.trigger, confirm: pending.confirm)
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
        // Defer session start until after the ImportView sheet finishes dismissing.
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
    @ObservedObject private var vocabulary = VocabularyStore.shared

    private var showsDock: Bool {
        !(model.tab == .settings && !model.settingsPath.isEmpty)
    }

    var body: some View {
        Group {
            if model.onboardingCompleted {
                ZStack(alignment: .bottom) {
                    Group {
                        switch model.tab {
                        case .home:
                            NavigationStack { HomeView() }
                        case .vocabulary:
                            NavigationStack { VocabularyStudioView() }
                        case .settings:
                            NavigationStack(path: $model.settingsPath) {
                                SettingsView()
                                    .navigationDestination(for: SettingsRoute.self) { $0.destination }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    if showsDock {
                        EditorialFloatingDock(selection: $model.tab, vocabCount: vocabulary.totalCount)
                            .padding(.horizontal, 20)
                            .padding(.bottom, 10)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .animation(.spring(response: 0.28, dampingFraction: 0.86), value: showsDock)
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
}

/// Editorial Ink floating pill dock (navbar.gallery inspired).
private struct EditorialFloatingDock: View {
    @Binding var selection: AppTab
    let vocabCount: Int

    var body: some View {
        HStack(spacing: 4) {
            dockButton(.home, title: L("手稿", "Notes"))
            dockButton(.vocabulary, title: vocabCount > 0 ? L("词库 \(vocabCount)", "Vocab \(vocabCount)") : L("词库", "Vocab"))
            dockButton(.settings, title: L("模型与设置", "Settings"))
        }
        .padding(5)
        .background(Ink.dock, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.08), lineWidth: 0.75))
        .shadow(color: .black.opacity(0.22), radius: 16, y: 6)
    }

    private func dockButton(_ tab: AppTab, title: String) -> some View {
        let active = selection == tab
        return Button {
            withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
                selection = tab
            }
        } label: {
            Text(title)
                .font(.system(size: 13, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? Ink.dock : Ink.dockForeground.opacity(0.76))
                .lineLimit(1)
                .padding(.horizontal, 16)
                .frame(height: 36)
                .background(active ? Ink.dockForeground : Color.clear, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? [.isButton, .isSelected] : .isButton)
    }
}
