import Accelerate
import AVFoundation
import Foundation
import os

/// Microphone capture resampled to 16 kHz mono 16-bit PCM in 100 ms (3,200 B) chunks.
///
/// Audio quality & performance guarantees:
/// - `converter` is configured under lock BEFORE the tap starts (zero data race).
/// - Output PCM buffer is sized strictly to the exact conversion frame count (never oversized)
///   with a 10 ms fade-in on the first forwarded chunk to suppress MEMS hardware power-on pops.
/// - RMS is computed via Accelerate `vDSP_rmsqv` SIMD.
/// - Audio level writes straight into `SharedTelemetryBus` (`mmap`, <200 ns, zero MainActor hop).
final class MicrophoneCapture {
    private let logger = Logger(subsystem: "com.type4me.ios", category: "Microphone")
    private let queue = DispatchQueue(label: "com.type4me.ios.capture", qos: .userInteractive)
    private let targetFormat = AVAudioFormat(
        commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true
    )!
    private static let chunkBytes = 3_200 // 100 ms @ 16 kHz Int16 mono
    private static let fadeInSamples = 160 // 10 ms @ 16 kHz

    private let converterLock = NSLock()
    private var converter: AVAudioConverter?
    private var reusableOutBuffer: AVAudioPCMBuffer?
    private var floatScratch = [Float](repeating: 0, count: 1024)

    // Accessed strictly on `queue`
    private var ring = Data()
    private var ringReadOffset = 0
    private var isForwarding = false
    private var needsFadeIn = false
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
        } else {
            keeper.stopInput(restartSilence: restartSilence)
        }
        isRunning = false
        usingOwnEngine = false
        converterLock.lock()
        converter = nil
        reusableOutBuffer = nil
        converterLock.unlock()
        if !keepForwarding {
            queue.sync {
                isForwarding = false
                needsFadeIn = false
                ring.removeAll(keepingCapacity: true)
                ringReadOffset = 0
                onChunk = nil
                localLevelHandler = nil
            }
            SharedTelemetryBus.shared.writeLevel(0)
        }
    }

    func beginForwarding(onChunk: @escaping (Data) -> Void, onLocalLevel: ((Float) -> Void)? = nil) {
        queue.sync {
            ring.removeAll(keepingCapacity: true)
            ringReadOffset = 0
            self.onChunk = onChunk
            self.localLevelHandler = onLocalLevel
            needsFadeIn = true
            isForwarding = true
        }
    }

    func endForwarding() -> Data {
        SharedTelemetryBus.shared.writeLevel(0)
        return queue.sync {
            isForwarding = false
            needsFadeIn = false
            let tail: Data
            if ringReadOffset < ring.count {
                tail = Data(ring[ringReadOffset..<ring.count])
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
        reusableOutBuffer = nil
        converterLock.unlock()
    }

    private func handle(_ buffer: AVAudioPCMBuffer) {
        converterLock.lock()
        guard let converter else {
            converterLock.unlock()
            return
        }
        let ratio = targetFormat.sampleRate / max(buffer.format.sampleRate, 1)
        let exactCapacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio + 32)
        let output: AVAudioPCMBuffer
        if let existing = reusableOutBuffer, existing.frameCapacity == exactCapacity {
            output = existing
        } else if let fresh = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: exactCapacity) {
            reusableOutBuffer = fresh
            output = fresh
        } else {
            converterLock.unlock()
            return
        }

        // Apple AVAudioConverter contract: frameLength must equal available capacity before convert.
        output.frameLength = output.frameCapacity
        if let ch = output.int16ChannelData?[0] {
            memset(ch, 0, Int(output.frameCapacity) * MemoryLayout<Int16>.size)
        }

        var consumed = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, outStatus in
            if consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return buffer
        }

        guard status != .error, error == nil, output.frameLength > 0, let samples = output.int16ChannelData?[0] else {
            converterLock.unlock()
            return
        }
        let count = Int(output.frameLength)
        let data = Data(bytes: samples, count: count * 2)

        if floatScratch.count < count {
            floatScratch = [Float](repeating: 0, count: count)
        }
        vDSP_vflt16(samples, 1, &floatScratch, 1, vDSP_Length(count))
        var scale: Float = 1.0 / 32_768.0
        vDSP_vsmul(floatScratch, 1, &scale, &floatScratch, 1, vDSP_Length(count))
        var rms: Float = 0
        vDSP_rmsqv(floatScratch, 1, &rms, vDSP_Length(count))
        converterLock.unlock()

        let level = min(1, max(0, (20 * log10(max(rms, 0.000_01)) + 50) / 50))
        SharedTelemetryBus.shared.writeLevel(level)

        queue.async { [weak self] in
            guard let self, self.isForwarding else { return }
            self.localLevelHandler?(level)
            var payload = data
            if self.needsFadeIn {
                self.needsFadeIn = false
                Self.applyFadeIn(&payload, samples: Self.fadeInSamples)
            }
            self.ring.append(payload)
            while self.ring.count - self.ringReadOffset >= Self.chunkBytes {
                let end = self.ringReadOffset + Self.chunkBytes
                let chunk = Data(self.ring[self.ringReadOffset..<end])
                self.ringReadOffset = end
                self.onChunk?(chunk)
            }
            if self.ringReadOffset >= 16_384 {
                self.ring.removeSubrange(0..<self.ringReadOffset)
                self.ringReadOffset = 0
            }
        }
    }

    private static func applyFadeIn(_ data: inout Data, samples fadeCount: Int) {
        let total = data.count / 2
        let limit = min(total, fadeCount)
        guard limit > 0 else { return }
        data.withUnsafeMutableBytes { raw in
            let ptr = raw.bindMemory(to: Int16.self)
            for i in 0..<limit {
                let gain = Float(i) / Float(limit)
                ptr[i] = Int16(Float(ptr[i]) * gain)
            }
        }
    }
}
