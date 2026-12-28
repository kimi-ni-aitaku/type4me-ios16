import AVFoundation
import os

/// Keeps the app eligible to stay alive in the background between dictations
/// via silent output, and manages microphone input on the shared `AVAudioEngine`.
///
/// All AVAudioSession notification callbacks hop explicitly to `@MainActor`
/// before invoking session closures, and `handleInterruption(.ended)` strictly
/// respects `isActive` so inactive sessions never hijack system audio.
final class AudioSessionKeeper {
    private let logger = Logger(subsystem: "com.type4me.ios", category: "AudioSession")
    private var engine = AVAudioEngine()
    private var player = AVAudioPlayerNode()
    private var isGraphReady = false
    private var isInputAttached = false
    private(set) var isActive = false
    private(set) var busyInterruption: MicrophoneBusy?
    private(set) var lastSilenceError: Error?

    private let silenceFormat = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
    private lazy var silenceBuffer: AVAudioPCMBuffer? = {
        guard let buf = AVAudioPCMBuffer(pcmFormat: silenceFormat, frameCapacity: 48_000) else { return nil }
        buf.frameLength = buf.frameCapacity
        return buf
    }()

    var onLog: (@MainActor (String) -> Void)?
    var onInterruptionBegan: (@MainActor ([AnyHashable: Any]?) -> Void)?
    var onInterruptionEnded: (@MainActor (Bool) -> Void)?
    var onRouteChanged: (@MainActor (AVAudioSession.RouteChangeReason) -> Void)?

    init() {
        let nc = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()
        nc.addObserver(self, selector: #selector(handleInterruption(_:)),
                       name: AVAudioSession.interruptionNotification, object: session)
        nc.addObserver(self, selector: #selector(handleRouteChange(_:)),
                       name: AVAudioSession.routeChangeNotification, object: session)
        nc.addObserver(self, selector: #selector(handleMediaReset(_:)),
                       name: AVAudioSession.mediaServicesWereResetNotification, object: session)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    func activate() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(
            .playAndRecord,
            mode: .default,
            options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothA2DP]
        )
        try? session.setAllowHapticsAndSystemSoundsDuringRecording(true)
        try session.setActive(true)
        try startSilence()
        isActive = true
        logger.info("voice session activated")
    }

    /// Re-verifies silent output is still playing (handles recovery after failed silence restart).
    var isHealthy: Bool { isActive && engine.isRunning && player.isPlaying }

    /// Opens microphone input on the shared engine. `prepareFormat` runs BEFORE
    /// `engine.start()` so converters are always ready before the first audio callback.
    func startInput(
        prepareFormat: (AVAudioFormat) -> Void,
        tap: @escaping (AVAudioPCMBuffer) -> Void
    ) throws {
        player.stop()
        engine.stop()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            rebuildOutputOnly()
            throw NSError(domain: "Type4Me", code: 1, userInfo: [
                NSLocalizedDescriptionKey: L("没有可用的麦克风输入", "No microphone input is available")
            ])
        }
        prepareFormat(format)
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1_024, format: format) { buffer, _ in
            tap(buffer)
        }
        isInputAttached = true
        do {
            try startSilence()
        } catch {
            input.removeTap(onBus: 0)
            isInputAttached = false
            rebuildOutputOnly()
            throw error
        }
        busyInterruption = nil
        logger.info("input opened on shared engine at \(format.sampleRate) Hz")
    }

    /// Detaches microphone input. Pass `restartSilence: false` when tearing down
    /// the whole session so we don't spin up a brand-new engine only to destroy it.
    func stopInput(restartSilence: Bool = true) {
        if isInputAttached {
            engine.inputNode.removeTap(onBus: 0)
            isInputAttached = false
        }
        if restartSilence {
            rebuildOutputOnly()
        } else {
            player.stop()
            engine.stop()
            engine.reset()
            isGraphReady = false
        }
    }

    func deactivate() {
        isActive = false
        busyInterruption = nil
        if isInputAttached {
            engine.inputNode.removeTap(onBus: 0)
            isInputAttached = false
        }
        player.stop()
        engine.stop()
        engine.reset()
        isGraphReady = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        logger.info("voice session deactivated")
    }

    var diagnostics: String {
        let session = AVAudioSession.sharedInstance()
        let inputs = session.currentRoute.inputs.map(\.portName).joined(separator: ",")
        let outputs = session.currentRoute.outputs.map(\.portName).joined(separator: ",")
        let category = session.category.rawValue.replacingOccurrences(of: "AVAudioSessionCategory", with: "")
        return L(
            "会话\(isActive ? "已激活" : "未激活")，静音\(player.isPlaying ? "播放中" : "已停")，类别 \(category)，输入可用 \(session.isInputAvailable)，输入 [\(inputs)]，输出 [\(outputs)]",
            "session \(isActive ? "active" : "inactive"), silence \(player.isPlaying ? "playing" : "stopped"), category \(category), input \(session.isInputAvailable), in [\(inputs)], out [\(outputs)]"
        )
    }

    private func rebuildOutputOnly() {
        player.stop()
        engine.stop()
        engine = AVAudioEngine()
        player = AVAudioPlayerNode()
        isGraphReady = false
        lastSilenceError = nil
        guard isActive else { return }
        do {
            try startSilence()
        } catch {
            lastSilenceError = error
            logger.error("silence restart failed: \(error.localizedDescription, privacy: .public)")
            let desc = MicrophoneCapture.describe(error)
            Task { @MainActor [weak self] in
                self?.onLog?(L("静音输出重启失败：\(desc)", "Silent output restart failed: \(desc)"))
            }
        }
    }

    private func startSilence() throws {
        if !isGraphReady {
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: silenceFormat)
            isGraphReady = true
        }
        if !engine.isRunning {
            engine.prepare()
            try engine.start()
        }
        if let buffer = silenceBuffer {
            player.scheduleBuffer(buffer, at: nil, options: .loops)
            player.play()
        }
    }

    func ensureSilenceRunning() {
        guard isActive, !player.isPlaying else { return }
        try? startSilence()
    }

    @objc private func handleInterruption(_ note: Notification) {
        guard let info = note.userInfo,
              let raw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw)
        else { return }

        switch type {
        case .began:
            guard isActive else { return }
            busyInterruption = MicrophoneBusy.reason(forInterruption: info)
            let snapshot = info
            Task { @MainActor [weak self] in self?.onInterruptionBegan?(snapshot) }
        case .ended:
            busyInterruption = nil
            // Never hijack system audio if the user already turned Type4Me off.
            guard isActive else { return }
            var resumed = false
            do {
                try AVAudioSession.sharedInstance().setActive(true)
                player.stop()
                try startSilence()
                resumed = true
            } catch {
                logger.error("resume failed: \(error.localizedDescription, privacy: .public)")
            }
            let ok = resumed
            Task { @MainActor [weak self] in self?.onInterruptionEnded?(ok) }
        @unknown default:
            break
        }
    }

    @objc private func handleRouteChange(_ note: Notification) {
        guard isActive,
              let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
              let reason = AVAudioSession.RouteChangeReason(rawValue: raw)
        else { return }
        switch reason {
        case .newDeviceAvailable, .oldDeviceUnavailable, .override, .categoryChange:
            Task { @MainActor [weak self] in self?.onRouteChanged?(reason) }
        default:
            break
        }
    }

    @objc private func handleMediaReset(_ note: Notification) {
        engine.stop()
        engine = AVAudioEngine()
        player = AVAudioPlayerNode()
        isGraphReady = false
        isInputAttached = false
        guard isActive else { return }
        Task { @MainActor [weak self] in self?.onInterruptionEnded?(false) }
    }
}
