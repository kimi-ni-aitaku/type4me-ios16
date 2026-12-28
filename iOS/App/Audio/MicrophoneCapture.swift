import Accelerate
import AVFoundation
import Foundation
import os

/// Microphone capture resampled to 16 kHz mono 16-bit PCM in 60 ms (1,920 B) chunks
/// for ultra-low-latency streaming.
///
/// Audio quality & performance guarantees:
/// - Exact-fit ceiling `AVAudioPCMBuffer` capacity (prevents 44.1 kHz fractional drops and
///   avoids `+32` over-request filter ringing).
/// - Single-pole DC blocker + 15 ms raised-cosine fade-in eliminates MEMS power-on DC step
///   and Taptic Engine chassis impulse pops.
/// - `converter.reset()` runs at the start of every utterance for zero cross-run bleed.
/// - RMS computed via Accelerate `vDSP_rmsqv` SIMD; vocal-tuned audio level written straight
///   to `SharedTelemetryBus` (`mmap`, <200 ns, zero MainActor hop).
final class MicrophoneCapture {
    private let logger = Logger(subsystem: "com.type4me.ios", category: "Microphone")
    private let queue = DispatchQueue(label: "com.type4me.ios.capture", qos: .userInteractive)
    private let targetFormat = AVAudioFormat(
        commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true
    )!
    private static let chunkBytes = 1_920       // 60 ms @ 16 kHz Int16 mono for ultra-low-latency streaming
    private static let minTailBytes = 320       // drop <10 ms finger-lift noise tails
    private static let fadeInSamples = 240      // 15 ms raised-cosine ramp-in

    private let converterLock = NSLock()
    private var converter: AVAudioConverter?
    private var floatScratch = [Float](repeating: 0, count: 2048)

    // Accessed strictly on `queue`
    private var ring = Data()
    private var ringReadOffset = 0
    private var isForwarding = false
    private var fadeInRemaining = 0
    private var dcPrevIn: Float = 0
    private var dcPrevOut: Float = 0
    private var onChunk: ((Data) -> Void)?
    private var localLevelHandler: ((Float) -> Void)?

    private let keeper: AudioSessionKeeper
    private var ownEngine: AVAudioEngine?
    private var usingOwnEngine = false
    private(set) var isRunning = false
    private(set) var lastStartNotes = ""
    private(set) var lastStartErrors: [Error] = []

    init(keeper: AudioSessionKeeper) {
        self.keeper = keeper
    }

    func startEngine() throws {
        guard !isRunning else { return }
        var notes: [String] = []
        lastStartErrors = []

        do {
            try keeper.startInput(
                prepareFormat: { [weak self] fmt in self?.installConverter(from: fmt) },
                tap: { [weak self] buf in self?.handle(buf) }
            )
            usingOwnEngine = false
            isRunning = true
            lastStartNotes = L("共用静音通道", "shared silent engine")
            return
        } catch {
            lastStartErrors.append(error)
            if let silenceError = keeper.lastSilenceError { lastStartErrors.append(silenceError) }
            notes.append(L("共用通道失败 \(Self.describe(error))", "shared engine failed: \(Self.describe(error))"))
        }

        do {
            try startOwnEngine()
            usingOwnEngine = true
            isRunning = true
            notes.append(L("独立引擎成功", "separate engine succeeded"))
            lastStartNotes = notes.joined(separator: "；")
        } catch {
            lastStartErrors.append(error)
            notes.append(L("独立引擎失败 \(Self.describe(error))", "separate engine failed: \(Self.describe(error))"))
            lastStartNotes = notes.joined(separator: "；")
            throw NSError(domain: "Type4Me", code: 2, userInfo: [NSLocalizedDescriptionKey: lastStartNotes])
        }
    }

    func restartForRouteChange() throws {
        guard isRunning else { return }
        stopEngine(restartSilence: true, keepForwarding: true)
        try startEngine()
    }

    func stopEngine(restartSilence: Bool = true, keepForwarding: Bool = false) {
        guard isRunning else { return }
        if usingOwnEngine {
            ownEngine?.inputNode.removeTap(onBus: 0)
            ownEngine?.stop()
            ownEngine?.reset()
            ownEngine = nil
            if restartSilence {
                keeper.ensureSilenceRunning()
            }
        } else {
            keeper.stopInput(restartSilence: restartSilence)
        }
        isRunning = false
        usingOwnEngine = false
        converterLock.lock()
        converter = nil
        converterLock.unlock()
        if !keepForwarding {
            queue.sync {
                isForwarding = false
                fadeInRemaining = 0
                dcPrevIn = 0
                dcPrevOut = 0
                ring.removeAll(keepingCapacity: true)
                ringReadOffset = 0
                onChunk = nil
                localLevelHandler = nil
            }
            SharedTelemetryBus.shared.writeLevel(0)
        }
    }

    func beginForwarding(onChunk: @escaping (Data) -> Void, onLocalLevel: ((Float) -> Void)? = nil) {
        converterLock.lock()
        converter?.reset()
        converterLock.unlock()

        queue.sync {
            ring.removeAll(keepingCapacity: true)
            ringReadOffset = 0
            self.onChunk = onChunk
            self.localLevelHandler = onLocalLevel
            fadeInRemaining = Self.fadeInSamples
            dcPrevIn = 0
            dcPrevOut = 0
            isForwarding = true
        }
    }

    func endForwarding() -> Data {
        SharedTelemetryBus.shared.writeLevel(0)
        return queue.sync {
            isForwarding = false
            fadeInRemaining = 0
            let remaining = ring.count - ringReadOffset
            let tail: Data
            if remaining >= Self.minTailBytes {
                // Ensure even Int16 sample alignment.
                let aligned = remaining & ~1
                tail = Data(ring[ringReadOffset..<(ringReadOffset + aligned)])
            } else {
                tail = Data()
            }
            ring.removeAll(keepingCapacity: true)
            ringReadOffset = 0
            onChunk = nil
            localLevelHandler = nil
            return tail
        }
    }

    static func describe(_ error: Error) -> String {
        let ns = error as NSError
        var text = "\(ns.domain) \(ns.code)"
        let raw = UInt32(truncatingIfNeeded: ns.code)
        let bytes = [24, 16, 8, 0].map { UInt8((raw >> UInt32($0)) & 0xFF) }
        if ns.code > 0x2020_2020, bytes.allSatisfy({ $0 >= 0x20 && $0 < 0x7F }) {
            text += " (\(String(decoding: bytes, as: UTF8.self)))"
        }
        return text + " " + ns.localizedDescription
    }

    private func startOwnEngine() throws {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw NSError(domain: "Type4Me", code: 1, userInfo: [
                NSLocalizedDescriptionKey: L("没有可用的麦克风输入", "No microphone input is available")
            ])
        }
        installConverter(from: inputFormat)
        input.installTap(onBus: 0, bufferSize: 1_024, format: inputFormat) { [weak self] buffer, _ in
            self?.handle(buffer)
        }
        engine.prepare()
        do {
            try engine.start()
            ownEngine = engine
        } catch {
            input.removeTap(onBus: 0)
            throw error
        }
        logger.info("separate microphone started at \(inputFormat.sampleRate) Hz")
    }

    private func installConverter(from inputFormat: AVAudioFormat) {
        let conv = AVAudioConverter(from: inputFormat, to: targetFormat)
        converterLock.lock()
        converter = conv
        converterLock.unlock()
    }

    private func handle(_ buffer: AVAudioPCMBuffer) {
        guard buffer.frameLength > 0, buffer.format.sampleRate > 0 else { return }

        converterLock.lock()
        if converter == nil || converter?.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: targetFormat)
        }
        guard let converter else {
            converterLock.unlock()
            return
        }

        // Exact ceiling capacity prevents fractional frame loss on 44.1 kHz Bluetooth mics
        // while avoiding `+32` over-request filter ringing.
        let frameCapacity = AVAudioFrameCount(
            ceil(Double(buffer.frameLength) * targetFormat.sampleRate / buffer.format.sampleRate)
        )
        guard frameCapacity > 0,
              let output = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: frameCapacity)
        else {
            converterLock.unlock()
            return
        }

        var hasData = true
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, outStatus in
            if hasData {
                hasData = false
                outStatus.pointee = .haveData
                return buffer
            }
            outStatus.pointee = .noDataNow
            return nil
        }

        guard status != .error, error == nil, output.frameLength > 0, let samples = output.int16ChannelData?[0] else {
            converterLock.unlock()
            return
        }
        let count = Int(output.frameLength)
        let data = Data(bytes: samples, count: count * MemoryLayout<Int16>.size)

        if floatScratch.count < count {
            floatScratch = [Float](repeating: 0, count: count)
        }
        vDSP_vflt16(samples, 1, &floatScratch, 1, vDSP_Length(count))
        var scale: Float = 1.0 / 32_768.0
        vDSP_vsmul(floatScratch, 1, &scale, &floatScratch, 1, vDSP_Length(count))
        var rms: Float = 0
        vDSP_rmsqv(floatScratch, 1, &rms, vDSP_Length(count))
        converterLock.unlock()

        // Studio speech gate (-38 dB silence floor .. -12 dB expressive peak):
        // quiet room noise sits cleanly at 0.00, while arm's-length conversational speech
        // blooms generously into 0.50–0.98 for vivid ChatGPT-style orb reactivity.
        let db = 20 * log10(max(rms, 0.000_01))
        let norm = min(1, max(0, (db + 38) / 26))
        let level: Float
        if norm <= 0.06 {
            level = 0
        } else {
            let gated = (norm - 0.06) / 0.94
            level = powf(gated, 0.85)
        }
        SharedTelemetryBus.shared.writeLevel(level)

        queue.async { [weak self] in
            guard let self, self.isForwarding else { return }
            self.localLevelHandler?(level)
            var payload = data
            self.conditionSamples(&payload)
            self.ring.append(payload)
            while self.ring.count - self.ringReadOffset >= Self.chunkBytes {
                let end = self.ringReadOffset + Self.chunkBytes
                let chunk = Data(self.ring[self.ringReadOffset..<end])
                self.ringReadOffset = end
                self.onChunk?(chunk)
            }
            if self.ringReadOffset >= 32_768 {
                self.ring.removeSubrange(0..<self.ringReadOffset)
                self.ringReadOffset = 0
            }
        }
    }

    /// Removes DC offset (1-pole high-pass @ ~13 Hz) and applies a smooth 25 ms
    /// raised-cosine fade-in on utterance start to eliminate MEMS/haptic pops.
    private func conditionSamples(_ data: inout Data) {
        let count = data.count / 2
        guard count > 0 else { return }
        data.withUnsafeMutableBytes { raw in
            let ptr = raw.bindMemory(to: Int16.self)
            var xPrev = dcPrevIn
            var yPrev = dcPrevOut
            var rem = fadeInRemaining
            let totalFade = Float(Self.fadeInSamples)

            for i in 0..<count {
                let x = Float(ptr[i])
                let y = x - xPrev + 0.995 * yPrev
                xPrev = x
                yPrev = y

                var out = y
                if rem > 0 {
                    let progress = Float(Self.fadeInSamples - rem) / totalFade
                    let gain = 0.5 - 0.5 * cosf(progress * .pi)
                    out *= gain
                    rem -= 1
                }
                let clamped = max(-32_768.0, min(32_767.0, out))
                ptr[i] = Int16(clamped)
            }

            dcPrevIn = xPrev
            dcPrevOut = yPrev
            fadeInRemaining = rem
        }
    }
}
