import QuartzCore
import SwiftUI

/// Non-published audio level holder read directly at frame rate without
/// triggering SwiftUI `ObservableObject` view-tree invalidations.
final class AudioLevelMeter: @unchecked Sendable {
    private let lock = NSLock()
    private var localLevel: Float = 0
    /// When true (in Keyboard extension), reads straight from `SharedTelemetryBus` (`mmap`).
    var readsSharedMemory = false

    var current: Float {
        get {
            if readsSharedMemory {
                return SharedTelemetryBus.shared.readLevel()
            }
            lock.lock()
            let v = localLevel
            lock.unlock()
            return v
        }
        set {
            lock.lock()
            localLevel = min(1, max(0, newValue))
            lock.unlock()
        }
    }
}

/// Elastic attack/release envelope for compact SwiftUI visualizers & fallback orb.
final class WaveEnvelopeState {
    var smoothed: Double = 0
    var peakTrail: Double = 0
    var driftPhase: Double = 0
    var lastTime: TimeInterval = 0

    func step(target raw: Double, now: TimeInterval) -> (energy: Double, trail: Double, drift: Double) {
        let clamped = min(1, max(0, raw))
        let dt = lastTime > 0 ? min(0.06, max(0.001, now - lastTime)) : (1.0 / 30.0)
        lastTime = now

        let rate = clamped > smoothed ? 24.0 : 7.5
        smoothed += (clamped - smoothed) * (1.0 - exp(-rate * dt))

        let trailRate = smoothed > peakTrail ? 9.0 : 3.2
        peakTrail += (smoothed - peakTrail) * (1.0 - exp(-trailRate * dt))

        driftPhase += dt * (0.36 + smoothed * 3.4)
        return (smoothed, peakTrail, driftPhase)
    }
}

/// What the recording caption displays above the acoustic stage.
enum RecordingCaptionPhase: Equatable {
    case recording(text: String, locked: Bool)
    case processing(text: String, label: String)
    case done(message: String)
    case error(message: String)
}

/// Flagship ChatGPT Sky-Cloud Fluid Orb fused with Typeless restraint:
/// - Real-time GPU domain-warped fBM cumulus sky dome (`SkyOrbShader.metal`) on a compact
///   `192×192` Metal surface (~0.29 MB VRAM, 60 fps speaking / 18 fps calm drift).
/// - At rest, a whisper-light translucent white mic icon invites touch without breaking the sky.
/// - The instant dictation begins, the icon fades out cleanly so the pure organic sky-cloud orb
///   swells (+24%), undulates with every spoken syllable, and blooms a single clean outer halo.
struct SignatureVoiceOrb: View {
    enum Mood: Equatable {
        case idle
        case needsApp
        case holding
        case cancel
        case lock
        case locked
        case processing
    }

    let meter: AudioLevelMeter
    let mood: Mood
    let diameter: CGFloat
    let isDark: Bool
    var isCorrecting: Bool = false
    var idleSymbol: String? = nil
    var paused: Bool = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var fallbackEnv = WaveEnvelopeState()

    private var isActive: Bool {
        switch mood {
        case .holding, .cancel, .lock, .locked, .processing: return true
        case .idle, .needsApp: return false
        }
    }

    var body: some View {
        // Quad is 1.44× nominal diameter so the inner sphere (~0.68..0.86 of quad) has ample
        // room to swell +24% and bloom its soft outer sky halo without clipping.
        let quadSize = diameter * 1.44

        ZStack {
            if SkyOrbMetalUIView.isMetalAvailable {
                SkyOrbMetalRepresentable(
                    meter: meter,
                    mood: mood,
                    isDark: isDark,
                    reduceMotion: reduceMotion,
                    paused: paused
                )
                .frame(width: quadSize, height: quadSize)
            } else {
                fallbackSkyOrb(quadSize: quadSize)
            }

            // Whisper-light idle emblem — fades completely away on recording so the pure
            // ChatGPT sky-cloud fluid orb owns the stage unobstructed!
            Image(systemName: idleSymbol ?? (mood == .needsApp ? "mic" : (isCorrecting ? "pencil" : "mic.fill")))
                .font(.system(size: diameter * 0.29, weight: .medium))
                .foregroundStyle(
                    mood == .needsApp
                        ? (isDark ? Color.white.opacity(0.85) : Color(hex: 0x111214).opacity(0.75))
                        : Color.white.opacity(0.94)
                )
                .shadow(color: Color(hex: 0x3B69D8).opacity(mood == .needsApp ? 0 : 0.28), radius: 5, y: 1)
                .opacity(isActive ? 0 : 1)
                .scaleEffect(isActive ? 0.62 : 1)
                .animation(.easeOut(duration: 0.18), value: isActive)
                .t4SymbolReplace()
        }
        .frame(width: quadSize, height: quadSize)
        .allowsHitTesting(false)
    }

    /// Graceful pure-SwiftUI fallback if Metal is unavailable (e.g. headless CI simulator).
    private func fallbackSkyOrb(quadSize: CGFloat) -> some View {
        TimelineView(.animation(minimumInterval: isActive ? (1.0 / 30.0) : (1.0 / 15.0), paused: reduceMotion || paused)) { context in
            let t = reduceMotion ? 0 : context.date.timeIntervalSinceReferenceDate
            let raw: Double = {
                if reduceMotion || !isActive { return 0 }
                if mood == .processing { return 0.26 + 0.14 * sin(t * 3.8) }
                return Double(meter.current)
            }()
            let s = reduceMotion ? (energy: 0.0, trail: 0.0, drift: 0.0) : fallbackEnv.step(target: raw, now: t)
            let liveDiameter = diameter * (1.0 + CGFloat(s.energy) * 0.22)
            let haloExtra = 10 + CGFloat(s.trail) * 34
            let topColor: Color = mood == .cancel ? Color(hex: 0xFB7185) : (mood == .lock ? Color(hex: 0x34D399) : Color(hex: 0x7BA9FF))
            let botColor: Color = mood == .cancel ? Color(hex: 0xFDA4AF) : (mood == .lock ? Color(hex: 0xA7F3D0) : Color(hex: 0xD2E4FF))

            ZStack {
                if mood != .needsApp {
                    Circle()
                        .fill(topColor.opacity(0.14 + s.trail * 0.28))
                        .frame(width: liveDiameter + haloExtra, height: liveDiameter + haloExtra)
                }
                Circle()
                    .fill(
                        mood == .needsApp
                            ? LinearGradient(colors: [Color.gray.opacity(0.25), Color.gray.opacity(0.18)], startPoint: .topLeading, endPoint: .bottomTrailing)
                            : LinearGradient(colors: [topColor, botColor, Color.white.opacity(0.92)], startPoint: .bottomTrailing, endPoint: .topLeading)
                    )
                    .frame(width: liveDiameter, height: liveDiameter)
            }
            .frame(width: quadSize, height: quadSize)
        }
    }
}

/// Lightweight bar visualizer used in compact app views.
struct InkWaveVisualizer: View {
    let meter: AudioLevelMeter
    var active: Bool
    var processing: Bool = false
    var color: Color
    var barCount: Int = 5
    var maxHeight: CGFloat = 18

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var envelope = WaveEnvelopeState()

    var body: some View {
        if !active || reduceMotion {
            bars(t: 0, energy: active ? 0.30 : 0.06)
        } else {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
                let t = context.date.timeIntervalSinceReferenceDate
                let raw = processing ? (0.26 + 0.14 * sin(t * 4.0)) : Double(meter.current)
                let stepped = envelope.step(target: raw, now: t)
                bars(t: t, energy: stepped.energy)
            }
        }
    }

    private func bars(t: TimeInterval, energy: Double) -> some View {
        let center = Double(barCount - 1) / 2.0
        return HStack(spacing: 3.4) {
            ForEach(0..<barCount, id: \.self) { i in
                let dist = center > 0 ? abs(Double(i) - center) / center : 0
                let bell = 1.0 - dist * 0.48
                let wave = active ? (0.50 + 0.50 * sin(t * (processing ? 4.8 : 9.0) - dist * 2.2 + Double(i) * 0.45)) : 0.30
                let h = max(3.5, maxHeight * CGFloat(0.08 + bell * energy * (0.40 + 0.60 * wave)))
                Capsule(style: .continuous)
                    .fill(color)
                    .frame(width: 2.6, height: h)
            }
        }
        .frame(height: maxHeight)
    }
}

/// Top feedback & fallback transcript band (used for done/error toasts, correction, and UU Remote fallback).
struct RecordingCaption: View {
    let phase: RecordingCaptionPhase
    let meter: AudioLevelMeter
    var inkColor: Color = Ink.primary
    var secondaryColor: Color = Ink.secondary

    var body: some View {
        ZStack {
            if let transcript {
                TranscriptRoll(
                    text: transcript.text,
                    processing: transcript.processing,
                    inkColor: inkColor,
                    secondaryColor: secondaryColor
                )
                .transition(.opacity)
            } else {
                switch phase {
                case .recording(_, let locked):
                    Text(locked ? L("再次点击以完成", "Tap again to finish") : L("正在倾听…", "Listening…"))
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(secondaryColor)
                        .transition(.opacity)
                case .processing(_, let label):
                    Text(label)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(secondaryColor)
                        .transition(.opacity)
                case .done(let message):
                    Label(message, systemImage: "checkmark.circle.fill")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Ink.forest)
                        .transition(.opacity.combined(with: .scale(scale: 0.96)))
                case .error(let message):
                    Label(message, systemImage: "exclamationmark.circle.fill")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(Ink.vermilion)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16)
                        .transition(.opacity)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .animation(.easeOut(duration: 0.16), value: phase)
    }

    private var transcript: (text: String, processing: Bool)? {
        switch phase {
        case .recording(let text, _) where !text.isEmpty:
            return (text, false)
        case .processing(let text, _) where !text.isEmpty:
            return (text, true)
        default:
            return nil
        }
    }
}

/// Live transcript ticker with gentle tail-bloom typography and smooth horizontal scroll.
private struct TranscriptRoll: View {
    let text: String
    let processing: Bool
    let inkColor: Color
    let secondaryColor: Color

    private let tailID = "tail"
    private let fade: CGFloat = 22

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    BloomingInkText(
                        text: text,
                        color: processing ? secondaryColor : inkColor
                    )
                    .font(.system(size: 16.5, weight: .medium))
                    .lineLimit(1)
                    .fixedSize()
                    Color.clear.frame(width: 1, height: 1).id(tailID)
                }
                .padding(.horizontal, fade + 8)
            }
            .mask(
                HStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                        .frame(width: fade)
                    Rectangle().fill(.black)
                    LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: fade)
                }
            )
            .t4OnChange(of: text) { _, _ in
                withAnimation(.easeOut(duration: 0.14)) {
                    proxy.scrollTo(tailID, anchor: .trailing)
                }
            }
            .onAppear { proxy.scrollTo(tailID, anchor: .trailing) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }
}

/// Smoothly fades in newly streamed characters at the tail of the live transcript.
private struct BloomingInkText: View {
    let text: String
    let color: Color

    @State private var settledCount = 0
    @State private var bloomStart = Date.distantPast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let bloomDuration: TimeInterval = 0.24

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion || settledCount >= text.count)) { ctx in
            let progress = min(1, max(0, ctx.date.timeIntervalSince(bloomStart) / bloomDuration))
            let split = text.index(text.startIndex, offsetBy: min(settledCount, text.count))
            let settled = Text(verbatim: String(text[..<split])).foregroundColor(color)
            let fresh = Text(verbatim: String(text[split...])).foregroundColor(color.opacity(0.38 + 0.62 * progress))
            // Use `Text + Text` instead of `Text("\(settled)\(fresh)")` (iOS 16 LocalizedStringKey bug).
            settled + fresh
        }
        .t4OnChange(of: text) { old, new in
            let shared = commonPrefixCount(old, new)
            if shared < new.count {
                settledCount = shared
                bloomStart = Date()
            } else {
                settledCount = new.count
            }
        }
        .onAppear { settledCount = text.count }
    }

    private func commonPrefixCount(_ a: String, _ b: String) -> Int {
        var count = 0
        var ia = a.startIndex
        var ib = b.startIndex
        while ia < a.endIndex, ib < b.endIndex, a[ia] == b[ib] {
            count += 1
            ia = a.index(after: ia)
            ib = b.index(after: ib)
        }
        return count
    }
}
