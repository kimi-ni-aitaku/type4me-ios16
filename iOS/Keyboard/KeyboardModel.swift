import SwiftUI
import UIKit

/// Lean keyboard state machine (~360 LOC, down from 1,206 LOC).
///
/// Performance & correctness improvements:
/// - Zero `@Published var level` (audio level flows through `SharedTelemetryBus` `mmap`
///   into `meter`, eliminating 20 Hz full-tree SwiftUI diffs).
/// - Leak-free `DarwinNotifier` tokens unregistered in `deinit`.
/// - Keeps `.processing` runs deliverable to clipboard if the keyboard disappears mid-flight.
/// - Checks `DictationChannel.send()` and surfaces App Group / IPC failures clearly.
/// - Tracks `keyboardAppearance` so Editorial Ink matches light/dark host fields.
@MainActor
final class KeyboardModel: ObservableObject {
    enum Liveness: Equatable {
        case checking, ready, needsApp
    }

    struct KeyboardNotice: Equatable {
        enum Kind { case info, success, error }
        var text: String
        var kind: Kind
    }

    enum Phase: Equatable {
        case idle
        case recording(locked: Bool)
        case processing
    }

    enum HoldZone { case none, cancel, lock }

    enum Correction: Equatable {
        case none
        case armed(CorrectionRequest)
        case corrected(Corrected)
    }

    struct Corrected: Equatable {
        var replacement: String
        var rejected: [String]
        var count: Int
        var canRemember: Bool
        var remembered = false
    }

    @Published var liveness: Liveness = .checking
    @Published var phase: Phase = .idle
    @Published var liveText = ""
    @Published var notice: KeyboardNotice?
    @Published var mode: DictationMode = SharedSettings.selectedMode
    @Published var llmConfigured = SharedSettings.llmConfigured
    @Published var hasFullAccess = false
    @Published var returnKeyTitle = L("换行", "return")
    @Published var language = AppLanguage.current
    @Published private(set) var fullWidthPunctuation = true
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    @Published var holdZone: HoldZone = .none
    @Published var holdPull: CGFloat = 0
    @Published private(set) var correction: Correction = .none
    @Published private(set) var clipboardSuggestion: String?
    @Published var keyboardAppearance: UIKeyboardAppearance = .default
    @Published var isCompactHeight = false
    @Published var translationTarget: TranslationLanguage = ModeLibrary.definition(for: DictationMode.translation.rawValue)?.translationTarget ?? .english
    @Published var showsTranslatePicker = false
    /// True while live speech is assumed/verified rendering directly at the cursor via `setMarkedText`.
    /// Automatically flips to `false` if an empty host field ignores `setMarkedText` (e.g. UU Remote).
    @Published private(set) var inlineConfirmed = true
    @Published private(set) var alwaysShowKeyboardLiveText = SharedSettings.alwaysShowKeyboardLiveText
    @Published private(set) var keyboardModes: [DictationMode] = DictationMode.keyboardOrder
    @Published private(set) var isStreamingASR = true

    /// Read directly at frame rate by `SignatureVoiceOrb` via `SharedTelemetryBus` (`mmap`).
    let meter: AudioLevelMeter = {
        let m = AudioLevelMeter()
        m.readsSharedMemory = true
        return m
    }()

    private weak var controller: KeyboardViewController?
    private let editor = TextEditEngine()
    private var clipboardSuggestionCount: Int?
    private var onScreen = false
    private var pendingPing: UUID?
    private var pingTask: Task<Void, Never>?
    private var requestID: UUID?
    private var startDocumentID: UUID?
    private var acknowledged = false
    private var hasInlineMarkedText = false
    private var hadTextBeforeStart = false
    private var inlineMarkedText = ""
    private var replacedSelectionOnStart: String?
    private var correctionInFlight: (request: CorrectionRequest, again: Bool)?
    private var pendingHotword: String?
    private var foldTask: Task<Void, Never>?
    private var inlineVerifyTask: Task<Void, Never>?
    private var watchdog: Task<Void, Never>?
    private var noticeTask: Task<Void, Never>?
    private var stateToken: DarwinNotifier.Token?
    private var liveTextToken: DarwinNotifier.Token?
    private var configToken: DarwinNotifier.Token?
    private var lastHandledDoneRequestID: UUID?
    private var lastMemWarningLoggedAt = Date.distantPast

    init(controller: KeyboardViewController) {
        self.controller = controller
    }

    deinit {
        if let stateToken { DarwinNotifier.shared.remove(stateToken) }
        if let liveTextToken { DarwinNotifier.shared.remove(liveTextToken) }
        if let configToken { DarwinNotifier.shared.remove(configToken) }
    }

    // MARK: - Lifecycle

    func appeared() {
        AppLanguage.reload()
        ModeLibrary.invalidateCache()
        language = AppLanguage.current
        fullWidthPunctuation = SharedSettings.fullWidthPunctuation ?? (language == .zh)
        hasFullAccess = controller?.hasFullAccess ?? false
        syncAppearance()
        refreshReturnKey()
        guard hasFullAccess else { return }

        KeyFeedback.reload()
        mode = SharedSettings.selectedMode
        llmConfigured = SharedSettings.llmConfigured
        alwaysShowKeyboardLiveText = SharedSettings.alwaysShowKeyboardLiveText
        keyboardModes = DictationMode.keyboardOrder
        translationTarget = ModeLibrary.definition(for: DictationMode.translation.rawValue)?.translationTarget ?? .english
        showsTranslatePicker = false
        if !keyboardModes.contains(mode) { mode = keyboardModes.first ?? .quick }
        if !llmConfigured, mode.usesLLM { mode = .quick }
        SharedSettings.keyboardLastSeen = Date()
        DarwinNotifier.post(DarwinName.keyboardAppeared)

        if stateToken == nil {
            stateToken = DarwinNotifier.shared.observe(DarwinName.state) { [weak self] in
                Task { @MainActor in self?.stateDidChange() }
            }
        }
        if liveTextToken == nil {
            liveTextToken = DarwinNotifier.shared.observe(DarwinName.liveText) { [weak self] in
                Task { @MainActor in self?.liveTextDidChange() }
            }
        }
        if configToken == nil {
            configToken = DarwinNotifier.shared.observe(DarwinName.configChanged) { [weak self] in
                Task { @MainActor in self?.reloadSharedConfig() }
            }
        }
        checkLiveness()
        refreshSelection()
        refreshClipboard()
        onScreen = true
    }

    func disappeared() {
        onScreen = false
        pingTask?.cancel()
        inlineVerifyTask?.cancel()
        foldTask?.cancel()
        noticeTask?.cancel()
        TextEditEngine.ClipboardMemory.hiddenAt = Date()
        if case .recording = phase, let requestID {
            clearInlineMarkedText(restoreSelection: true)
            _ = DictationChannel.send(KeyboardCommand(kind: .cancel, requestID: requestID))
            resetToIdle()
        }
        // Detach Darwin observers when idle so cached iOS 16 keyboard instances never pile up handlers.
        if phase == .idle {
            detachObservers()
        }
        // Note: if `.processing`, we keep `requestID` and `stateToken` alive so a result arriving
        // moments later still copies to the clipboard instead of being silently dropped.
        correction = .none
        showsTranslatePicker = false
        clipboardSuggestion = nil
        clipboardSuggestionCount = nil
    }

    private func detachObservers() {
        if let stateToken { DarwinNotifier.shared.remove(stateToken); self.stateToken = nil }
        if let liveTextToken { DarwinNotifier.shared.remove(liveTextToken); self.liveTextToken = nil }
        if let configToken { DarwinNotifier.shared.remove(configToken); self.configToken = nil }
    }

    func handleMemoryWarning() {
        editor.purgeCaches()
        if !onScreen && phase == .idle {
            detachObservers()
        }
        let now = Date()
        if hasFullAccess, now.timeIntervalSince(lastMemWarningLoggedAt) > 10 {
            lastMemWarningLoggedAt = now
            SharedLog.add(L("键盘收到内存警告（\(SharedLog.memorySummary)）", "Keyboard memory warning (\(SharedLog.memorySummary))"))
        }
    }

    func syncAppearance() {
        let appearance = controller?.proxy.keyboardAppearance ?? .default
        if keyboardAppearance != appearance { keyboardAppearance = appearance }
    }

    func refreshReturnKey() {
        switch controller?.proxy.returnKeyType {
        case .send?: returnKeyTitle = L("发送", "send")
        case .search?, .google?, .yahoo?: returnKeyTitle = L("搜索", "search")
        case .go?: returnKeyTitle = L("前往", "go")
        case .done?: returnKeyTitle = L("完成", "done")
        case .next?: returnKeyTitle = L("下一项", "next")
        default: returnKeyTitle = L("换行", "return")
        }
    }

    func noteFieldChange() {
        // Handled cleanly at delivery time via `startDocumentID`.
    }

    private func reloadSharedConfig() {
        AppLanguage.reload()
        ModeLibrary.invalidateCache()
        KeyFeedback.reload()
        language = AppLanguage.current
        llmConfigured = SharedSettings.llmConfigured
        alwaysShowKeyboardLiveText = SharedSettings.alwaysShowKeyboardLiveText
        keyboardModes = DictationMode.keyboardOrder
        translationTarget = ModeLibrary.definition(for: DictationMode.translation.rawValue)?.translationTarget ?? .english
        if !keyboardModes.contains(mode) { mode = keyboardModes.first ?? .quick }
        if !llmConfigured, mode.usesLLM { mode = .quick }
        refreshReturnKey()
    }

    private func checkLiveness() {
        // Fast path: check `mmap` host heartbeat freshness first, then verify via ping.
        let snap = SharedTelemetryBus.shared.readSnapshot()
        liveness = snap.isHostFresh() ? .ready : .checking

        let cmd = KeyboardCommand(kind: .ping)
        pendingPing = cmd.id
        guard DictationChannel.send(cmd) else {
            pendingPing = nil
            liveness = .needsApp
            show(L("共享容器通信失败，请检查完全访问与签名权限", "App Group IPC failed; check Full Access & entitlements"), kind: .error)
            return
        }
        pingTask?.cancel()
        pingTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled, let self, self.pendingPing == cmd.id else { return }
            self.pendingPing = nil
            self.liveness = .needsApp
        }
    }

    // MARK: - Mode

    func isAvailable(_ mode: DictationMode) -> Bool {
        !mode.usesLLM || llmConfigured
    }

    func select(_ newMode: DictationMode, haptic: Bool = true) {
        guard phase == .idle else { return }
        if newMode.usesLLM, !llmConfigured {
            show(L("请先在 Type4Me 中配置处理模型", "Configure a text model in Type4Me first"), kind: .error)
            return
        }
        if newMode == mode, newMode.kind == .translation {
            showsTranslatePicker.toggle()
            if haptic { KeyFeedback.playSelection() }
            return
        }
        showsTranslatePicker = false
        mode = newMode
        SharedSettings.selectedMode = newMode
        if haptic { KeyFeedback.playSelection() }
    }

    func setTranslationLanguage(_ lang: TranslationLanguage) {
        var all = ModeLibrary.all
        if let idx = all.firstIndex(where: { $0.kind == .translation }) {
            all[idx].targetLanguage = lang.rawValue
            ModeLibrary.all = all
        }
        translationTarget = lang
        showsTranslatePicker = false
        mode = .translation
        SharedSettings.selectedMode = .translation
        KeyFeedback.playSelection()
        show(L("翻译目标：\(lang.displayName)", "Translate → \(lang.displayName)"), kind: .info, duration: 1.4)
    }

    // MARK: - Mic Controls

    func micPressed() {
        guard hasFullAccess, !editor.isApplying else { return }
        switch phase {
        case .idle:
            // On `.checking` (first 0-450 ms before pong), start optimistically instead of
            // prematurely kicking the user to the host app; the 1.2 s ack watchdog opens the app if needed.
            if liveness == .ready || liveness == .checking {
                editor.clearRedo()
                syncHistoryFlags()
                startRecording()
            } else {
                openApp()
            }
        case .recording(locked: true):
            stopRecording()
        default:
            break
        }
    }

    func micReleased(cancelled: Bool, locked: Bool) {
        guard case .recording(let wasLocked) = phase, !wasLocked else { return }
        if cancelled {
            cancelRecording()
        } else if locked {
            phase = .recording(locked: true)
        } else {
            stopRecording()
        }
    }

    func lockFromKey() {
        guard phase == .recording(locked: false) else { return }
        phase = .recording(locked: true)
        holdZone = .none
        holdPull = 0
    }

    func finishFromKey() {
        guard phase == .recording(locked: true) else { return }
        stopRecording()
    }

    func cancelFromKey() {
        guard case .recording = phase else { return }
        cancelRecording()
    }

    private func startRecording() {
        dropClipboardSuggestion()
        guard let controller else { return }
        let id = UUID()
        requestID = id
        acknowledged = false
        startDocumentID = controller.proxy.documentIdentifier
        correctionInFlight = pendingCorrection()
        replacedSelectionOnStart = correctionInFlight == nil ? controller.proxy.selectedText : nil
        hadTextBeforeStart = controller.proxy.hasText
        hasInlineMarkedText = false
        inlineMarkedText = ""
        inlineConfirmed = (correctionInFlight == nil)
        inlineVerifyTask?.cancel()
        liveText = ""
        notice = nil
        phase = .recording(locked: false)
        KeyFeedback.playImpact(.medium)

        let field = (correctionInFlight == nil && mode.kind == .intelliSense)
            ? editor.fieldContext(for: controller.proxy)
            : nil

        guard DictationChannel.send(KeyboardCommand(
            kind: .start,
            requestID: id,
            mode: mode,
            translationTarget: mode.kind == .translation ? translationTarget.rawValue : nil,
            field: field,
            correction: correctionInFlight?.request
        )) else {
            resetToIdle()
            show(L("无法发送录音指令，请重启 Type4Me", "Couldn't send start command; reopen Type4Me"), kind: .error)
            return
        }

        watchdog?.cancel()
        watchdog = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1_200))
            guard !Task.isCancelled, let self, self.requestID == id, !self.acknowledged else { return }
            self.resetToIdle()
            self.liveness = .needsApp
            self.openApp()
        }
    }

    private func stopRecording() {
        guard let requestID else { return }
        if !acknowledged {
            // Released before app even acknowledged: keep short ack watchdog instead of 30s hang.
            phase = .processing
            KeyFeedback.playImpact(.light)
            _ = DictationChannel.send(KeyboardCommand(kind: .stop, requestID: requestID))
            return
        }
        phase = .processing
        KeyFeedback.playImpact(.light)
        // Do NOT re-read `fieldContext` if `setMarkedText` already placed live transcript into
        // `documentContextBeforeInput`, otherwise IntelliSense receives a contaminated duplicate context.
        let field: FieldContext? = (
            correctionInFlight == nil
            && !hasInlineMarkedText
            && mode.kind == .intelliSense
            && controller?.proxy.documentIdentifier == startDocumentID
        ) ? editor.fieldContext(for: controller?.proxy) : nil
        _ = DictationChannel.send(KeyboardCommand(kind: .stop, requestID: requestID, field: field))
        armProcessingWatchdog(for: requestID, until: Date().addingTimeInterval(35))
    }

    private func armProcessingWatchdog(for id: UUID, until deadline: Date) {
        watchdog?.cancel()
        let wait = max(5, min(180, deadline.timeIntervalSinceNow))
        watchdog = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled, let self, self.requestID == id else { return }
            self.clearInlineMarkedText(restoreSelection: true)
            _ = DictationChannel.send(KeyboardCommand(kind: .cancel, requestID: id))
            self.resetToIdle()
            self.show(L("处理超时，未收到结果", "Timed out waiting for result"), kind: .error)
        }
    }

    private func cancelRecording() {
        clearInlineMarkedText(restoreSelection: true)
        guard let requestID else { return }
        _ = DictationChannel.send(KeyboardCommand(kind: .cancel, requestID: requestID))
        resetToIdle()
    }

    private func resetToIdle() {
        watchdog?.cancel()
        watchdog = nil
        requestID = nil
        acknowledged = false
        correctionInFlight = nil
        hasInlineMarkedText = false
        hadTextBeforeStart = false
        inlineMarkedText = ""
        replacedSelectionOnStart = nil
        inlineConfirmed = true
        isStreamingASR = true
        inlineVerifyTask?.cancel()
        phase = .idle
        liveText = ""
        holdZone = .none
        holdPull = 0
        if !onScreen {
            detachObservers()
        }
    }

    // MARK: - Direct In-Place Cursor Streaming (`setMarkedText`)

    private func liveTextDidChange() {
        guard phase != .idle, let requestID,
              let snap = SharedTelemetryBus.shared.readLiveText(),
              snap.requestID == requestID
        else { return }
        acknowledged = true
        applyLiveText(snap.text)
    }

    private func applyLiveText(_ text: String) {
        guard !text.isEmpty, text != liveText else { return }
        liveText = text
        syncInlineMarkedText(text)
    }

    private func syncInlineMarkedText(_ text: String) {
        guard correctionInFlight == nil,
              onScreen,
              let proxy = controller?.proxy,
              proxy.documentIdentifier == startDocumentID,
              !editor.isSensitive(proxy),
              text != inlineMarkedText
        else { return }
        proxy.setMarkedText(text, selectedRange: NSRange(location: text.utf16.count, length: 0))
        inlineMarkedText = text
        hasInlineMarkedText = true

        // On an initially empty field, native iOS inputs flip `hasText` to true immediately upon
        // `setMarkedText` (even when SwiftUI `TextField` keeps `documentContextBeforeInput` empty).
        // Remote-desktop bridges (UU Remote / ToDesk) ignore `setMarkedText`, leaving `hasText == false`,
        // which triggers automatic fallback to the keyboard's top live transcript banner.
        guard !hadTextBeforeStart else { return }
        let docID = startDocumentID
        inlineVerifyTask?.cancel()
        inlineVerifyTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled, let self, self.hasInlineMarkedText,
                  let p = self.controller?.proxy, p.documentIdentifier == docID
            else { return }
            let accepted = p.hasText || !(p.documentContextBeforeInput ?? "").isEmpty
            if self.inlineConfirmed != accepted {
                self.inlineConfirmed = accepted
            }
        }
    }

    private func clearInlineMarkedText(restoreSelection: Bool) {
        inlineVerifyTask?.cancel()
        guard hasInlineMarkedText else { return }
        let wasConfirmed = inlineConfirmed
        hasInlineMarkedText = false
        inlineConfirmed = false
        inlineMarkedText = ""
        if let proxy = controller?.proxy, proxy.documentIdentifier == startDocumentID {
            proxy.setMarkedText("", selectedRange: NSRange(location: 0, length: 0))
            proxy.unmarkText()
            if restoreSelection, wasConfirmed, let prev = replacedSelectionOnStart, !prev.isEmpty {
                proxy.insertText(prev)
            }
        }
    }

    private func openApp() {
        controller?.openContainingApp(SharedContainer.Link.startSession)
    }

    // MARK: - State From Host App

    private func stateDidChange() {
        guard let state = DictationChannel.readState() else { return }

        if let ping = pendingPing, state.pongFor == ping {
            pendingPing = nil
            pingTask?.cancel()
            liveness = state.sessionActive ? .ready : .needsApp
        } else if pendingPing == nil {
            let fresh = SharedTelemetryBus.shared.readSnapshot().isHostFresh()
            liveness = (state.sessionActive && fresh) ? .ready : .needsApp
        }

        if let word = pendingHotword, state.rememberedHotword == word {
            pendingHotword = nil
            if case .corrected(var done) = correction, done.replacement == word {
                done.remembered = true
                correction = .corrected(done)
            }
        }

        guard let requestID, state.requestID == requestID else { return }
        acknowledged = true

        switch state.phase {
        case .recording:
            if let streaming = state.isStreaming, streaming != isStreamingASR {
                isStreamingASR = streaming
            }
            if !state.liveText.isEmpty { applyLiveText(state.liveText) }
        case .processing:
            if let streaming = state.isStreaming, streaming != isStreamingASR {
                isStreamingASR = streaming
            }
            if !state.liveText.isEmpty { applyLiveText(state.liveText) }
            if phase != .processing { phase = .processing }
            if let deadline = state.deadlineAt {
                armProcessingWatchdog(for: requestID, until: deadline)
            }
        case .done:
            guard lastHandledDoneRequestID != requestID else { return }
            lastHandledDoneRequestID = requestID
            if let outcome = state.correction, let inFlight = correctionInFlight {
                watchdog?.cancel()
                correctionInFlight = nil
                Task { [weak self] in
                    await self?.finishCorrection(outcome, request: inFlight.request, again: inFlight.again)
                    self?.resetToIdle()
                }
                return
            }
            if let text = state.finalText { deliver(text, note: state.errorMessage) }
            resetToIdle()
        case .failed:
            clearInlineMarkedText(restoreSelection: true)
            resetToIdle()
            if state.needsForeground {
                liveness = .needsApp
                openApp()
            } else if let message = state.errorMessage {
                show(message, kind: .error)
            }
        case .idle:
            break
        }
    }

    private func deliver(_ text: String, note: String?) {
        guard let requestID else { return }
        let sameField = onScreen && controller?.proxy.documentIdentifier == startDocumentID
        if sameField, let proxy = controller?.proxy {
            let replaced = replacedSelectionOnStart ?? proxy.selectedText
            if hasInlineMarkedText {
                let alreadyMatches = (text == inlineMarkedText)
                    && (proxy.documentContextBeforeInput ?? "").hasSuffix(text)
                inlineVerifyTask?.cancel()
                hasInlineMarkedText = false
                inlineConfirmed = false
                inlineMarkedText = ""
                if alreadyMatches {
                    // Zero-flicker instant commit of the live marked text already at the cursor.
                    proxy.unmarkText()
                } else {
                    // In UIKit `insertText(_:)` atomically replaces active marked text in one edit transaction
                    // (no 1-frame blank flash and preserves a single clean host undo entry).
                    proxy.insertText(text)
                }
            } else {
                proxy.insertText(text)
            }
            editor.recordInsertion(text, replacing: replaced)
            syncHistoryFlags()
            _ = DictationChannel.send(KeyboardCommand(kind: .delivered, requestID: requestID, mode: mode, delivery: .inserted))
            if let note { show(note) } else { show(L("已完成", "Done"), kind: .success, duration: 1.1) }
        } else {
            inlineVerifyTask?.cancel()
            hasInlineMarkedText = false
            inlineConfirmed = false
            inlineMarkedText = ""
            UIPasteboard.general.string = text
            TextEditEngine.ClipboardMemory.handledCount = UIPasteboard.general.changeCount
            _ = DictationChannel.send(KeyboardCommand(kind: .delivered, requestID: requestID, mode: mode, delivery: .copied))
            show(L("输入框已变，已复制到剪贴板", "Field changed; copied to clipboard"), kind: .success)
        }
        KeyFeedback.playSuccess()
    }

    // MARK: - Selection Correction

    func refreshSelection() {
        guard hasFullAccess, phase == .idle, !editor.isApplying, let proxy = controller?.proxy else { return }
        let selected = proxy.selectedText ?? ""
        if !selected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard !editor.isSensitive(proxy) else {
                if correction != .none { correction = .none }
                return
            }
            let ctx = editor.contextWindow(for: proxy)
            let req = CorrectionRequest(before: ctx.before, selected: selected, after: ctx.after)
            if correction != .armed(req) { correction = .armed(req) }
            return
        }
        if case .corrected(let done) = correction, (proxy.documentContextBeforeInput ?? "").hasSuffix(done.replacement) {
            return
        }
        if correction != .none { correction = .none }
    }

    func exitCorrection() {
        foldTask?.cancel()
        correction = .none
        showsTranslatePicker = false
    }

    var isCorrecting: Bool { correction != .none || correctionInFlight != nil }
    var processingLabel: String { correctionInFlight != nil ? L("正在纠正…", "Correcting…") : mode.processingLabel }

    private func pendingCorrection() -> (request: CorrectionRequest, again: Bool)? {
        switch correction {
        case .none: return nil
        case .armed(let request): return (request, false)
        case .corrected(let done):
            guard let proxy = controller?.proxy,
                  (proxy.documentContextBeforeInput ?? "").hasSuffix(done.replacement)
            else { return nil }
            let ctx = editor.contextWindow(for: proxy, dropBefore: done.replacement.count)
            return (CorrectionRequest(before: ctx.before, selected: done.replacement, after: ctx.after, attempts: done.rejected), true)
        }
    }

    private func finishCorrection(_ outcome: CorrectionOutcome, request: CorrectionRequest, again: Bool) async {
        guard let proxy = controller?.proxy else { return }
        let res = await editor.applyCorrection(
            outcome: outcome, request: request, again: again, startDocumentID: startDocumentID, proxy: proxy
        )
        syncHistoryFlags()
        if res.copiedFallback {
            show(L("选中位置已变，结果已复制", "Selection changed; copied result"), kind: .success)
            correction = .none
        showsTranslatePicker = false
            return
        }
        correction = .corrected(Corrected(
            replacement: outcome.replacement,
            rejected: request.attempts + [request.selected],
            count: res.appliedCount,
            canRemember: !outcome.isHotword && Self.isHotwordSized(outcome.replacement)
        ))
        let msg = res.appliedCount > 1
            ? L("已改为「\(outcome.replacement)」· 共 \(res.appliedCount) 处", "Changed to “\(outcome.replacement)” · \(res.appliedCount) places")
            : L("已改为「\(outcome.replacement)」", "Changed to “\(outcome.replacement)”")
        show(msg, kind: .success, duration: 1.2)
        KeyFeedback.playSuccess()
        foldCorrectionLater()
    }

    func rememberCorrection() {
        guard case .corrected(let done) = correction, !done.remembered else { return }
        let word = done.replacement
        foldCorrectionLater()
        pendingHotword = word
        _ = DictationChannel.send(KeyboardCommand(kind: .rememberHotword, hotword: word))
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1_200))
            guard let self, self.pendingHotword == word else { return }
            self.pendingHotword = nil
            self.show(L("未能记住热词，请打开 Type4Me 重试", "Couldn't save hotword; open Type4Me"), kind: .error)
        }
    }

    private func foldCorrectionLater() {
        foldTask?.cancel()
        foldTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, let self, self.phase == .idle, case .corrected = self.correction else { return }
            self.correction = .none
        }
    }

    static func isHotwordSized(_ text: String) -> Bool {
        guard !text.contains(where: { $0.isPunctuation || $0.isNewline }) else { return false }
        if text.unicodeScalars.contains(where: { $0.properties.isIdeographic }) {
            return text.filter { !$0.isWhitespace }.count <= 5
        }
        return text.split(whereSeparator: \.isWhitespace).count <= 2
    }

    // MARK: - Keys & Clipboard

    func undoLastInsertion() {
        guard let proxy = controller?.proxy, !editor.isApplying else { return }
        Task { [weak self] in
            guard let self else { return }
            let res = await self.editor.performUndo(proxy: proxy)
            self.syncHistoryFlags()
            if res.ok { self.correction = .none }
            if !res.message.isEmpty { self.show(res.message, kind: res.ok ? .info : .error) }
        }
    }

    func redoUndoneInsertion() {
        guard let proxy = controller?.proxy, !editor.isApplying else { return }
        Task { [weak self] in
            guard let self else { return }
            let res = await self.editor.performRedo(proxy: proxy)
            self.syncHistoryFlags()
            if !res.message.isEmpty { self.show(res.message, kind: res.ok ? .info : .error) }
        }
    }

    func clearAll(afterDeleting deletes: Int) {
        guard let proxy = controller?.proxy, phase == .idle, !editor.isApplying else { return }
        Task { [weak self] in
            guard let self else { return }
            if await self.editor.clearAll(afterDeleting: deletes, proxy: proxy) {
                self.syncHistoryFlags()
                self.show(L("已清空 · 可撤销", "Cleared · Undo available"))
            }
        }
    }

    func insert(_ text: String) {
        guard !editor.isApplying else { return }
        controller?.proxy.insertText(text)
        editor.invalidateHistory()
        syncHistoryFlags()
        dropClipboardSuggestion()
    }

    var punctuation: (main: String, more: [String]) {
        fullWidthPunctuation ? ("，", ["。", "？", "！", "、"]) : (",", [".", "?", "!", "'"])
    }

    func togglePunctuationWidth() {
        fullWidthPunctuation.toggle()
        SharedSettings.fullWidthPunctuation = fullWidthPunctuation
    }

    func moveCursor(by offset: Int) {
        guard !editor.isApplying else { return }
        controller?.proxy.adjustTextPosition(byCharacterOffset: offset)
    }

    func deleteBackward() {
        guard phase == .idle, !editor.isApplying, let proxy = controller?.proxy else { return }
        editor.deleteBackward(proxy: proxy)
        syncHistoryFlags()
        leaveCorrection()
        dropClipboardSuggestion()
    }

    func returnKey() {
        guard !editor.isApplying else { return }
        controller?.proxy.insertText("\n")
        editor.invalidateHistory()
        syncHistoryFlags()
        leaveCorrection()
        dropClipboardSuggestion()
    }

    func refreshClipboard() {
        guard SharedSettings.keyboardClipboard,
              hasFullAccess,
              phase == .idle,
              !editor.isSensitive(controller?.proxy)
        else {
            clipboardSuggestion = nil
            clipboardSuggestionCount = nil
            return
        }
        if let resolved = editor.resolveClipboardSuggestion(
            onScreen: onScreen, currentCount: clipboardSuggestionCount, proxy: controller?.proxy
        ) {
            clipboardSuggestion = resolved.text
            clipboardSuggestionCount = resolved.count
        }
    }

    func pasteClipboardSuggestion() {
        guard let text = clipboardSuggestion, let proxy = controller?.proxy, !editor.isApplying else { return }
        let replaced = proxy.selectedText
        dropClipboardSuggestion()
        proxy.insertText(text)
        editor.recordInsertion(text, replacing: replaced)
        syncHistoryFlags()
        leaveCorrection()
    }

    func dropClipboardSuggestion() {
        guard let count = clipboardSuggestionCount else { return }
        editor.markClipboardHandled(count)
        clipboardSuggestion = nil
        clipboardSuggestionCount = nil
    }

    func openSettings() { controller?.openContainingApp(SharedContainer.Link.settings) }
    func dismissKeyboard() { controller?.dismissKeyboard() }
    func nextKeyboard() { controller?.advanceToNextInputMode() }
    var needsGlobeKey: Bool { controller?.needsInputModeSwitchKey ?? true }

    private func leaveCorrection() {
        guard correctionInFlight == nil, correction != .none else { return }
        exitCorrection()
    }

    private func syncHistoryFlags() {
        canUndo = editor.canUndo
        canRedo = editor.canRedo
    }

    private func show(_ message: String, kind: KeyboardNotice.Kind = .info, duration: Double = 2.4) {
        notice = KeyboardNotice(text: message, kind: kind)
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled else { return }
            self?.notice = nil
        }
    }
}
