import AVFoundation
import Foundation
import UIKit

/// Event-driven voice dictation coordinator.
///
/// Architectural guarantees:
/// - Audio levels flow over `SharedTelemetryBus` (`mmap`, <200 ns); `state.json` is written
///   ONLY on discrete phase/transcript/pong transitions (no 12.5 Hz disk thrashing).
/// - Zero 40 ms polling loops: finalization awaits `pumpTask` + `CheckedContinuation`.
/// - Single cancellable task tree per dictation: cancel aborts mic, ASR, and LLM immediately.
/// - Concurrent ASR `connect()` + microphone hardware start cuts cold-start latency.
/// - Synced deadline communicated to the keyboard so batch ASR isn't killed at 30 s.
@MainActor
final class VoiceSession: ObservableObject {
    enum Status: Equatable {
        case off, idle, recording, processing
    }

    @Published private(set) var status: Status = .off
    @Published private(set) var expiresAt: Date?
    @Published private(set) var liveText = ""
    @Published private(set) var lastError: String?

    let history: HistoryStore
    let log: DiagnosticsLog
    let meter = AudioLevelMeter()

    private let keeper = AudioSessionKeeper()
    private lazy var microphone = MicrophoneCapture(keeper: keeper)
    private let pip = PiPKeeper()
    private let instanceID = UUID()
    private var state: DictationState
    private var current: Run?
    private var idleTimeoutTask: Task<Void, Never>?
    private var heartbeatTask: Task<Void, Never>?
    private var commandToken: DarwinNotifier.Token?
    private var deliveredRuns: [(requestID: UUID, historyID: UUID)] = []

    /// One dictation run with event-driven completion signaling.
    @MainActor
    private final class Run {
        let requestID: UUID
        let mode: DictationMode
        let historyID = UUID()
        var field: FieldContext?
        var correction: CorrectionRequest?
        var chunks: AsyncStream<Data>.Continuation?
        var client: (any SpeechRecognizer)?
        var isStreaming = true
        var transcript = ""
        var latestIsFinal = false
        var audioEnded = false
        var completed = false
        var asrError: String?

        var pumpTask: Task<Void, Never>?
        var eventsTask: Task<Void, Never>?
        var finishTask: Task<Void, Never>?
        var maxDurationTask: Task<Void, Never>?

        private var waitContinuation: CheckedContinuation<Void, Never>?
        private var waitTimeoutTask: Task<Void, Never>?

        init(requestID: UUID, mode: DictationMode, field: FieldContext?, correction: CorrectionRequest?) {
            self.requestID = requestID
            self.mode = mode
            self.field = field
            self.correction = correction
        }

        func signalWaiter() {
            waitTimeoutTask?.cancel()
            waitTimeoutTask = nil
            waitContinuation?.resume()
            waitContinuation = nil
        }

        func awaitCondition(timeout: TimeInterval, predicate: @escaping @MainActor () -> Bool) async {
            if predicate() { return }
            let deadline = Date().addingTimeInterval(timeout)
            while !predicate(), !Task.isCancelled {
                let remaining = deadline.timeIntervalSinceNow
                if remaining <= 0 { break }
                await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                    waitContinuation = cont
                    waitTimeoutTask?.cancel()
                    waitTimeoutTask = Task { @MainActor [weak self] in
                        try? await Task.sleep(for: .milliseconds(Int(max(10, remaining * 1000))))
                        self?.signalWaiter()
                    }
                }
            }
            signalWaiter()
        }
    }

    init(history: HistoryStore, log: DiagnosticsLog) {
        self.history = history
        self.log = log
        state = DictationState(instanceID: instanceID, sessionActive: false)

        commandToken = DarwinNotifier.shared.observe(DarwinName.command) { [weak self] in
            Task { @MainActor in self?.drainCommands() }
        }
        keeper.onLog = { [weak log] in log?.add($0) }
        pip.onLog = { [weak log] in log?.add($0) }
        keeper.onInterruptionBegan = { [weak self] info in
            guard let self else { return }
            let busy = MicrophoneBusy.reason(forInterruption: info)
            self.log.add(L("音频被打断（来电或其他 App 占用）", "Audio interrupted"))
            self.cancelCurrent(reason: busy?.interruptedMessage ?? L("录音被系统打断", "Recording interrupted by system"))
        }
        keeper.onInterruptionEnded = { [weak self] resumed in
            guard let self else { return }
            self.log.add(resumed
                ? L("打断结束，会话已恢复", "Interruption ended; session resumed")
                : L("打断结束，会话需重新开启", "Interruption ended; restart needed"))
            if !resumed { self.endSession(reason: L("音频会话被系统收回", "Audio session reclaimed")) }
        }
        keeper.onRouteChanged = { [weak self] reason in
            guard let self else { return }
            self.log.add(L("音频设备变化（原因 \(reason.rawValue)）", "Audio route changed (\(reason.rawValue))"))
            if self.status == .recording {
                do {
                    try self.microphone.restartForRouteChange()
                } catch {
                    self.cancelCurrent(reason: L("切换音频设备后麦克风中断", "Microphone interrupted after route change"))
                }
            }
        }

        _ = DictationChannel.drainCommands()
        publishState()
    }

    var isActive: Bool { status != .off }

    func appDidBecomeActive() {
        if isActive {
            if !keeper.isHealthy {
                try? keeper.activate()
            }
            pip.ensureRunning()
            SharedTelemetryBus.shared.writeHostStatus(sessionActive: true, phase: state.phase)
        }
    }

    // MARK: - Session Lifecycle

    func startSession(trigger: String) {
        guard ConfigStore.asr != nil else {
            lastError = L("还没有导入识别服务配置", "No speech service configured yet")
            return
        }
        guard AVAudioSession.sharedInstance().recordPermission == .granted else {
            lastError = L("还没有麦克风权限", "Microphone permission not granted")
            return
        }
        do {
            if !keeper.isHealthy { try keeper.activate() }
            if status == .off { status = .idle }
            pip.prepare()
            lastError = nil
            scheduleIdleTimeout()
            startHeartbeat()
            log.add(L("会话开启（\(trigger)）", "Session started (\(trigger))"))
            publishState()
        } catch {
            if let busy = MicrophoneBusy.reason(for: [error], inForeground: true) {
                lastError = busy.message
            } else {
                lastError = L("开启语音会话失败：\(error.localizedDescription)", "Couldn't start session: \(error.localizedDescription)")
            }
            log.add(lastError!)
            endSession(reason: nil)
        }
    }

    func endSession(reason: String?) {
        cancelCurrent(reason: nil, restartSilence: false)
        microphone.stopEngine(restartSilence: false)
        pip.tearDown()
        keeper.deactivate()
        idleTimeoutTask?.cancel()
        idleTimeoutTask = nil
        heartbeatTask?.cancel()
        heartbeatTask = nil
        status = .off
        expiresAt = nil
        if let reason { log.add(L("会话结束：\(reason)", "Session ended: \(reason)")) }
        publishState()
    }

    private func scheduleIdleTimeout() {
        idleTimeoutTask?.cancel()
        idleTimeoutTask = nil
        let minutes = AppSettings.sessionTimeoutMinutes
        guard minutes > 0 else {
            expiresAt = nil
            return
        }
        let target = Date().addingTimeInterval(TimeInterval(minutes * 60))
        expiresAt = target
        idleTimeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(minutes * 60))
            guard !Task.isCancelled, let self, self.status == .idle else { return }
            self.endSession(reason: L("闲置超时", "Idle timeout"))
        }
    }

    /// Lightweight 2 s `mmap` heartbeat while session is active (zero disk I/O).
    private func startHeartbeat() {
        guard heartbeatTask == nil else { return }
        heartbeatTask = Task { [weak self] in
            while !Task.isCancelled {
                if let self, self.isActive {
                    SharedTelemetryBus.shared.writeHostStatus(sessionActive: true, phase: self.state.phase)
                }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func releaseMicrophoneIfUnneeded(restartSilence: Bool = true) {
        guard current == nil, microphone.isRunning else { return }
        microphone.stopEngine(restartSilence: restartSilence)
        log.add(L("麦克风已关闭", "Microphone closed"))
    }

    // MARK: - Commands

    private func drainCommands() {
        for command in DictationChannel.drainCommands() {
            let age = Date().timeIntervalSince(command.sentAt)
            guard age < 20 else {
                log.add(L("丢弃过期指令 \(command.kind.rawValue)", "Dropped stale command \(command.kind.rawValue)"))
                continue
            }
            handle(command)
        }
    }

    private func handle(_ command: KeyboardCommand) {
        switch command.kind {
        case .ping:
            state.pongFor = command.id
            publishState()
        case .start:
            guard let requestID = command.requestID else { return }
            startDictation(
                requestID: requestID,
                mode: command.mode ?? .quick,
                field: command.field,
                correction: command.correction
            )
        case .stop:
            guard let current, current.requestID == command.requestID else { return }
            if let field = command.field, current.correction == nil {
                current.field = field
            }
            finishDictation(current)
        case .cancel:
            guard current?.requestID == command.requestID else { return }
            cancelCurrent(reason: nil)
        case .delivered:
            if let id = command.requestID,
               let idx = deliveredRuns.firstIndex(where: { $0.requestID == id }) {
                let entryID = deliveredRuns[idx].historyID
                deliveredRuns.remove(at: idx)
                history.update(id: entryID, delivery: command.delivery == .copied ? .copied : .inserted)
            }
        case .rememberHotword:
            guard let word = command.hotword else { return }
            if VocabularyStore.shared.addHotword(word) {
                log.add(L("已从键盘加入热词「\(word)」", "Added hotword “\(word)” from keyboard"))
            }
            state.rememberedHotword = word
            publishState()
        }
    }

    // MARK: - Dictation Pipeline

    private func startDictation(
        requestID: UUID,
        mode: DictationMode,
        field: FieldContext?,
        correction: CorrectionRequest?
    ) {
        guard status != .off else {
            fail(requestID: requestID, mode: mode, message: L("语音会话未开启", "Voice session is off"), needsForeground: true)
            return
        }
        guard let endpoint = ConfigStore.asr,
              let entry = PhoneASR.entry(for: endpoint.provider),
              let config = PhoneASR.config(for: endpoint)
        else {
            fail(requestID: requestID, mode: mode, message: L("请先配置识别服务", "Configure a speech service first"), needsForeground: true)
            return
        }
        if current != nil { cancelCurrent(reason: nil) }

        let variant = entry.variant(for: config)
        let client = variant.createClient()
        var options = PhoneASR.requestOptions(for: endpoint)
        options.hotwords = VocabularyStore.shared.hotwords
        options.customURLSessionConfiguration = SharedHTTPPool.asrConfiguration

        let run = Run(requestID: requestID, mode: mode, field: field, correction: correction)
        run.client = client
        run.isStreaming = variant.isStreaming

        let (stream, continuation) = AsyncStream<Data>.makeStream()
        run.chunks = continuation

        // Launch network connect concurrently with microphone engine startup.
        run.pumpTask = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                try await client.connect(config: config, options: options)
                let events = await client.events
                await MainActor.run {
                    self?.consume(events, run: run)
                }
                for await chunk in stream {
                    if Task.isCancelled { break }
                    try? await client.sendAudio(chunk)
                }
                if !Task.isCancelled {
                    try await client.endAudio()
                }
                await MainActor.run {
                    run.audioEnded = true
                    run.signalWaiter()
                }
            } catch {
                await MainActor.run {
                    run.audioEnded = true
                    if run.asrError == nil {
                        run.asrError = L("识别服务出错：\(error.localizedDescription)", "Speech service error: \(error.localizedDescription)")
                    }
                    run.signalWaiter()
                    // Fail fast if connect broke immediately during recording.
                    if let self, self.current === run, self.status == .recording {
                        self.cancelCurrent(reason: run.asrError)
                    }
                }
            }
        }

        if !microphone.isRunning {
            let inBackground = UIApplication.shared.applicationState != .active
            let started = Date()
            do {
                try microphone.startEngine()
                log.add(L(
                    "\(inBackground ? "后台" : "前台")开启麦克风（\(Int(Date().timeIntervalSince(started) * 1000)) ms）",
                    "Mic started in \(inBackground ? "background" : "foreground") (\(Int(Date().timeIntervalSince(started) * 1000)) ms)"
                ))
            } catch {
                run.chunks?.finish()
                run.pumpTask?.cancel()
                Task { await client.disconnect() }
                log.add(L("开启麦克风失败：\(microphone.lastStartNotes)；\(keeper.diagnostics)", "Mic start failed: \(microphone.lastStartNotes)"))
                let message: String
                if let busy = MicrophoneBusy.reason(for: microphone.lastStartErrors, inForeground: !inBackground) ?? keeper.busyInterruption {
                    message = busy.message
                } else {
                    message = inBackground
                        ? L("系统阻止在后台开麦，请切回 Type4Me 重启会话", "iOS blocked background mic; open Type4Me to re-arm")
                        : L("麦克风未能开启，请检查诊断日志", "Mic failed to start; see Diagnostics")
                }
                fail(requestID: requestID, mode: mode, message: message, needsForeground: inBackground && keeper.busyInterruption == nil)
                return
            }
        }

        current = run
        status = .recording
        liveText = variant.isStreaming ? "" : L("录音中 · 松手后识别", "Recording · transcribes on release")
        idleTimeoutTask?.cancel()
        idleTimeoutTask = nil

        state.phase = .recording
        state.requestID = requestID
        state.mode = mode
        state.liveText = liveText
        state.finalText = nil
        state.correction = nil
        state.errorMessage = nil
        state.needsForeground = false
        state.deadlineAt = nil
        publishState()

        microphone.beginForwarding(
            onChunk: { data in continuation.yield(data) },
            onLocalLevel: { [weak self] lvl in self?.meter.current = lvl }
        )

        if let limit = variant.maxRecordingDuration?(config) {
            run.maxDurationTask = Task { [weak self, weak run] in
                try? await Task.sleep(for: .seconds(limit))
                guard !Task.isCancelled, let self, let run,
                      self.current === run, self.status == .recording else { return }
                self.log.add(L("已达最大录音时长（\(Int(limit)) 秒），自动结束", "Hit \(Int(limit))s cap; stopping"))
                self.finishDictation(run)
            }
        }
    }

    private func consume(_ events: AsyncStream<RecognitionEvent>, run: Run) {
        run.eventsTask = Task { [weak self] in
            for await event in events {
                guard !Task.isCancelled, let self else { return }
                switch event {
                case .transcript(let transcript):
                    let rawDisplay = transcript.displayText
                    guard !ASRRecognitionMode.isBatchRecordingPlaceholder(rawDisplay) else { break }
                    let cleaned = Self.sanitizeASRTranscript(rawDisplay, isFinal: transcript.isFinal)
                    if cleaned != rawDisplay {
                        self.log.add(L("已过滤语音识别尾部异常字符", "Filtered stray ASR tail artifact"))
                    }
                    if !cleaned.isEmpty || (!run.isStreaming && transcript.isFinal) {
                        run.transcript = cleaned
                        run.latestIsFinal = transcript.isFinal
                    }
                    if self.current === run, !cleaned.isEmpty, cleaned != self.liveText {
                        self.liveText = cleaned
                        self.state.liveText = cleaned
                        self.publishState()
                    }
                    if run.latestIsFinal { run.signalWaiter() }
                case .error(let error):
                    run.asrError = error.localizedDescription
                    run.signalWaiter()
                    if self.current === run, self.status == .recording {
                        self.cancelCurrent(reason: run.asrError)
                    }
                case .completed:
                    run.completed = true
                    run.signalWaiter()
                case .ready, .sessionReady:
                    break
                }
            }
            run.completed = true
            run.signalWaiter()
        }
    }

    private func finishDictation(_ run: Run) {
        guard current === run, status == .recording else { return }
        run.maxDurationTask?.cancel()
        run.maxDurationTask = nil

        let tail = microphone.endForwarding()
        if !tail.isEmpty { run.chunks?.yield(tail) }
        run.chunks?.finish()
        run.chunks = nil

        let uploadBudget: TimeInterval = run.isStreaming ? 3 : BatchASRHTTP.requestTimeout + 5
        let finalBudget: TimeInterval = run.isStreaming ? 2 : 5
        let llmBudget: TimeInterval = (run.mode.usesLLM || run.correction != nil) ? 25 : 2

        status = .processing
        meter.current = 0
        state.phase = .processing
        state.deadlineAt = Date().addingTimeInterval(uploadBudget + finalBudget + llmBudget)
        publishState()

        run.finishTask = Task { [weak self] in
            await run.awaitCondition(timeout: uploadBudget) {
                run.audioEnded || run.asrError != nil || run.completed
            }
            let finalEndsWait = run.client?.marksEverySentenceFinal != true
            await run.awaitCondition(timeout: finalBudget) {
                (finalEndsWait && run.latestIsFinal && run.audioEnded) || run.completed || run.asrError != nil
            }
            guard !Task.isCancelled else { return }
            await self?.complete(run)
        }
    }

    private func complete(_ run: Run) async {
        guard current === run else { return }
        run.eventsTask?.cancel()
        run.pumpTask?.cancel()
        await run.client?.disconnect()

        let effective = (!run.isStreaming && !run.latestIsFinal) ? "" : run.transcript
        let raw = Self.sanitizeASRTranscript(
            effective.trimmingCharacters(in: .whitespacesAndNewlines),
            isFinal: true
        )

        if raw.isEmpty {
            let message = run.asrError ?? L("没有听到内容", "Didn't hear anything")
            log.add(L("识别结束：\(message)", "Recognition ended: \(message)"))
            finish(run, text: nil, raw: raw, error: message)
            return
        }

        if let correction = run.correction {
            let result = await CorrectionRunner.run(spoken: raw, request: correction, log: log)
            guard current === run, !Task.isCancelled else { return }
            switch result {
            case .replace(var outcome):
                outcome.isHotword = VocabularyStore.shared.containsHotword(outcome.replacement)
                finishCorrection(run, outcome: outcome, error: nil)
            case .failed(let message):
                finishCorrection(run, outcome: nil, error: message)
            }
            return
        }

        let input = VocabularyStore.shared.apply(to: raw)
        var output = input
        var note: String?
        let definition = run.mode.definition
        let threshold = definition?.shortTextExemption ?? 0
        let skipsLLM = run.mode.usesLLM && threshold > 0
            && input.trimmingCharacters(in: .whitespacesAndNewlines).count < threshold

        if run.mode.usesLLM, !skipsLLM {
            let intelli = run.mode.kind == .intelliSense ? PhoneIntelliSense.request(text: input, field: run.field) : nil
            if let endpoint = ConfigStore.llm, let config = LLMEndpointConfig(endpoint: endpoint),
               let request = intelli?.prompt ?? ModePrompts.request(for: run.mode, text: input) {
                let started = Date()
                do {
                    let client = ChatClient(config: config)
                    output = try await client.complete(system: request.system, user: request.user)
                    if let intelli {
                        let checked = PhoneIntelliSense.check(output, input: input, request: intelli)
                        output = checked.text
                        if let rejection = checked.rejection {
                            log.add(L("智能感知未通过检查（\(rejection)），已用原文", "Intelli Sense rejected (\(rejection))"))
                        }
                    }
                    if run.mode.kind == .translation {
                        let checked = try await checkTranslation(output, raw: input, mode: run.mode, client: client)
                        output = checked.text
                        note = checked.note
                    }
                    log.add(L("\(run.mode.title) 完成（\(Int(Date().timeIntervalSince(started) * 1000)) ms）", "\(run.mode.title) done (\(Int(Date().timeIntervalSince(started) * 1000)) ms)"))
                } catch {
                    note = L("处理失败，已用原文", "Processing failed; used original")
                    log.add(L("\(run.mode.title) 失败：\(error.localizedDescription)", "\(run.mode.title) failed: \(error.localizedDescription)"))
                }
            } else {
                note = L("未配置处理模型，已用原文", "No text model; used original")
            }
        }
        guard current === run, !Task.isCancelled else { return }
        finish(run, text: TextOutputSettings.format(output, mode: definition), raw: raw, error: note)
    }

    private func checkTranslation(_ output: String, raw: String, mode: DictationMode, client: ChatClient) async throws -> (text: String, note: String?) {
        let target = ModePrompts.translationTarget(of: mode)
        let validator = TranslationOutputValidator.production
        var candidate = output
        var attempt = TranslationValidationAttempt.initial
        while true {
            switch TranslationValidationPolicy.action(for: validator.validate(candidate, target: target), attempt: attempt) {
            case .accept:
                return (candidate, nil)
            case .retry:
                log.add(L("翻译语言不符，重试一次", "Wrong translation language; retrying"))
                let retry = ModePrompts.translationRetry(for: mode, text: raw)
                candidate = try await client.complete(system: retry.system, user: retry.user)
                attempt = .retry
            case .reject:
                return (raw, L("翻译结果不是\(target.displayName)，已用原文", "Translation wasn't in \(target.displayName); used original"))
            }
        }
    }

    private func finish(_ run: Run, text: String?, raw: String, error: String?) {
        if let text {
            history.add(HistoryEntry(
                id: run.historyID, mode: run.mode, rawText: raw, finalText: text,
                delivered: .inserted, note: error
            ))
            deliveredRuns.append((run.requestID, run.historyID))
            if deliveredRuns.count > 20 { deliveredRuns.removeFirst(deliveredRuns.count - 20) }
        }
        state.phase = text == nil ? .failed : .done
        state.finalText = text
        state.errorMessage = error
        state.liveText = ""
        state.deadlineAt = nil
        publishState()
        cleanupAfterRun(run)
    }

    private func finishCorrection(_ run: Run, outcome: CorrectionOutcome?, error: String?) {
        state.phase = outcome == nil ? .failed : .done
        state.finalText = nil
        state.correction = outcome
        state.errorMessage = error
        state.liveText = ""
        state.deadlineAt = nil
        publishState()
        cleanupAfterRun(run)
    }

    private func fail(requestID: UUID, mode: DictationMode, message: String, needsForeground: Bool) {
        state.phase = .failed
        state.requestID = requestID
        state.mode = mode
        state.errorMessage = message
        state.needsForeground = needsForeground
        state.finalText = nil
        state.correction = nil
        state.deadlineAt = nil
        publishState()
    }

    private func cancelCurrent(reason: String?, restartSilence: Bool = true) {
        guard let run = current else { return }
        _ = microphone.endForwarding()
        run.maxDurationTask?.cancel()
        run.finishTask?.cancel()
        run.chunks?.finish()
        run.pumpTask?.cancel()
        run.eventsTask?.cancel()
        run.signalWaiter()
        if let client = run.client { Task { await client.disconnect() } }
        current = nil
        status = keeper.isActive ? .idle : .off
        liveText = ""
        meter.current = 0
        state.phase = reason == nil ? .idle : .failed
        state.errorMessage = reason
        state.liveText = ""
        state.deadlineAt = nil
        publishState()
        scheduleIdleTimeout()
        releaseMicrophoneIfUnneeded(restartSilence: restartSilence)
    }

    private func cleanupAfterRun(_ run: Run) {
        run.maxDurationTask?.cancel()
        run.eventsTask?.cancel()
        run.pumpTask?.cancel()
        current = nil
        status = keeper.isActive ? .idle : .off
        liveText = ""
        meter.current = 0
        scheduleIdleTimeout()
        releaseMicrophoneIfUnneeded()
    }

    private func publishState() {
        state.sessionActive = status != .off
        state.sessionExpiresAt = expiresAt
        state.updatedAt = Date()
        DictationChannel.write(state)
        state.pongFor = nil
        state.rememberedHotword = nil
    }

    /// Cleans two real-world streaming ASR artifacts without ever harming valid numbers:
    /// 1. Collapses stray ASCII spaces inserted between adjacent CJK characters/punctuation.
    /// 2. Strips a phantom trailing `"1"` emitted by Doubao 2.0 ITN on tail breath/clicks
    ///    immediately after Chinese sentence particles or punctuation (e.g. `"对应的1"`, `"好的。1"`),
    ///    while preserving valid numerals (`"第1"`, `"选1"`, `"加1"`, `"v2.1"`, `"101"`, etc.).
    private static func sanitizeASRTranscript(_ text: String, isFinal: Bool) -> String {
        guard !text.isEmpty else { return text }
        var s = collapseCJKSpaces(text)
        if s.hasSuffix("1"), s.count >= 2 {
            let prev = s[s.index(before: s.index(before: s.endIndex))]
            if Self.phantomOnePredecessors.contains(prev) {
                s.removeLast()
            }
        }
        return isFinal ? s.trimmingCharacters(in: .whitespacesAndNewlines) : s
    }

    /// Chinese structural particles & full-width punctuation that cannot validly
    /// precede a bare trailing Arabic digit `"1"` at the end of a spoken clause.
    private static let phantomOnePredecessors: Set<Character> = Set(
        "，。！？、；：…的了呢吧啊吗呀嘛哦嗯哈啦呗哎哟哇哦"
    )

    private static func collapseCJKSpaces(_ text: String) -> String {
        guard text.contains(" ") else { return text }
        let chars = Array(text)
        var out = String()
        out.reserveCapacity(text.count)
        for i in chars.indices {
            let c = chars[i]
            if c == " ", i > 0, i + 1 < chars.count {
                let left = chars[i - 1].unicodeScalars.last
                let right = chars[i + 1].unicodeScalars.first
                if let left, let right, CJKAwareJoiner.isCJK(left) && CJKAwareJoiner.isCJK(right) {
                    continue
                }
            }
            out.append(c)
        }
        return out
    }
}
