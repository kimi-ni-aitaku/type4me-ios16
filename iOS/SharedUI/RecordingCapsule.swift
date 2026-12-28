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

/// Mutable per-visualizer attack/release smoother + continuous ripple phase
/// so 60 fps `Canvas` waveforms and voice-reactive aurora fields move with
/// silky elastic inertia (zero SwiftUI state churn, zero Metal compile overhead).
final class WaveEnvelopeState {
    var smoothed: Double = 0
    var peakTrail: Double = 0
    var ripplePhase: Double = 0
    var lastTime: TimeInterval = 0

    func step(target raw: Double, now: TimeInterval) -> (energy: Double, trail: Double, ripple: Double) {
        let clamped = min(1, max(0, raw))
        let dt = lastTime > 0 ? min(0.05, max(0.001, now - lastTime)) : (1.0 / 60.0)
        lastTime = now

        // Fast attack for responsive speech syllables; brisk release so silence settles calmly.
        let rate = clamped > smoothed ? 18.0 : 9.5
        smoothed += (clamped - smoothed) * (1.0 - exp(-rate * dt))

        let trailRate = smoothed > peakTrail ? 8.0 : 4.2
        peakTrail += (smoothed - peakTrail) * (1.0 - exp(-trailRate * dt))

        // Ripple phase only advances noticeably when real speech energy is present.
        if peakTrail > 0.10 {
            ripplePhase += dt * (0.45 + smoothed * 1.15)
        }
        return (smoothed, peakTrail, ripplePhase)
    }
}

/// What the recording caption displays above the acoustic stage.
enum RecordingCaptionPhase: Equatable {
    case recording(text: String, locked: Bool)
    case processing(text: String, label: String)
    case done(message: String)
    case error(message: String)
}

/// Voice-reactive 60 fps living aurora + concentric acoustic ripple canvas.
/// Anchored around the center mic orb — breathes softly when quiet, blooms & radiates
/// luminous acoustic ripples outward in real time with every spoken syllable.
struct LivingAuroraField: View {
    enum Mood: Equatable {
        case holding
        case cancel
        case lock
        case locked
        case processing
    }

    let meter: AudioLevelMeter
    let mood: Mood
    let isDark: Bool
    /// Normalized vertical center of the mic orb (0...1) so ripples originate directly from it.
    var orbCenterYRatio: CGFloat = 0.50

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var env = WaveEnvelopeState()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: reduceMotion)) { context in
            let t = reduceMotion ? 0 : context.date.timeIntervalSinceReferenceDate
            let raw: Double = {
                if reduceMotion { return 0.16 }
                if mood == .processing { return 0.24 + 0.12 * sin(t * 3.6) }
                return Double(meter.current)
            }()
            let state = reduceMotion
                ? (energy: 0.14, trail: 0.14, ripple: 0.0)
                : env.step(target: raw, now: t)

            Canvas { ctx, size in
                let center = CGPoint(x: size.width * 0.5, y: size.height * orbCenterYRatio)
                let colors = paletteColors
                let bloom = 0.86 + state.trail * 0.52

                // 1. Calm ambient aurora clouds that stay whisper-soft in silence and expand when speaking
                let driftA = CGPoint(
                    x: center.x + CGFloat(cos(t * 0.72)) * (16 + CGFloat(state.trail) * 26),
                    y: center.y + CGFloat(sin(t * 0.60)) * 10
                )
                let driftB = CGPoint(
                    x: center.x - CGFloat(cos(t * 0.62 + 1.2)) * (18 + CGFloat(state.trail) * 22),
                    y: center.y - CGFloat(sin(t * 0.78 + 0.6)) * 12
                )

                let radiusA = max(size.width, size.height) * 0.40 * CGFloat(bloom)
                let radiusB = max(size.width, size.height) * 0.34 * CGFloat(0.84 + state.energy * 0.44)

                let alphaBoost = isDark ? (0.12 + state.trail * 0.28) : (0.15 + state.trail * 0.32)
                drawSoftBlob(in: &ctx, center: driftA, radius: radiusA, color: colors.primary.opacity(alphaBoost))
                drawSoftBlob(in: &ctx, center: driftB, radius: radiusB, color: colors.secondary.opacity(alphaBoost * 0.85))

                // 2. Center vocal core glow directly behind the orb (barely visible when silent)
                let coreRadius = 46 + CGFloat(state.energy) * 54
                drawSoftBlob(in: &ctx, center: center, radius: coreRadius, color: colors.core.opacity(0.08 + state.energy * 0.36))

                // 3. Concentric expanding acoustic ripple rings — strictly silent when not speaking!
                if !reduceMotion {
                    let ringEnergy = mood == .processing ? 0.30 : max(0, (state.trail - 0.14) * 1.35)
                    if ringEnergy > 0.02 {
                        for idx in 0..<3 {
                            let phase = (state.ripple + Double(idx) / 3.0).truncatingRemainder(dividingBy: 1.0)
                            let eased = 1.0 - pow(1.0 - phase, 2.2)
                            let r = 46 + CGFloat(eased) * (62 + CGFloat(state.trail) * 32)
                            let fade = sin(phase * .pi) * (1.0 - phase * 0.40)
                            let ringOpacity = min(0.38, ringEnergy * fade * (isDark ? 0.42 : 0.36))
                            guard ringOpacity > 0.01 else { continue }

                            let rect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
                            ctx.stroke(
                                Path(ellipseIn: rect),
                                with: .color(colors.ring.opacity(ringOpacity)),
                                lineWidth: CGFloat(1.8 - phase * 1.1)
                            )
                        }
                    }
                }
            }
        }
        .allowsHitTesting(false)
    }

    private func drawSoftBlob(in ctx: inout GraphicsContext, center: CGPoint, radius: CGFloat, color: Color) {
        let gradient = Gradient(stops: [
            .init(color: color, location: 0),
            .init(color: color.opacity(0.45), location: 0.48),
            .init(color: .clear, location: 1),
        ])
        let shading = GraphicsContext.Shading.radialGradient(
            gradient,
            center: center,
            startRadius: 0,
            endRadius: radius
        )
        let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        ctx.fill(Path(ellipseIn: rect), with: shading)
    }

    private var paletteColors: (primary: Color, secondary: Color, core: Color, ring: Color) {
        switch mood {
        case .cancel:
            return (
                Color(hex: isDark ? 0xF87171 : 0xFB7185),
                Color(hex: isDark ? 0xFB923C : 0xFCA5A5),
                Color(hex: 0xEF4444),
                Color(hex: isDark ? 0xFCA5A5 : 0xEF4444)
            )
        case .lock:
            return (
                Color(hex: isDark ? 0x34D399 : 0x34D399),
                Color(hex: isDark ? 0x2DD4BF : 0x5EEAD4),
                Color(hex: 0x10B981),
                Color(hex: isDark ? 0x6EE7B7 : 0x10B981)
            )
        case .locked, .processing:
            return (
                Color(hex: isDark ? 0x2DD4BF : 0x34D399),
                Color(hex: isDark ? 0x38BDF8 : 0x38BDF8),
                Color(hex: 0x14B8A6),
                Color(hex: isDark ? 0x5EEAD4 : 0x14B8A6)
            )
        case .holding:
            return (
                Color(hex: isDark ? 0x38BDF8 : 0x34D399),
                Color(hex: isDark ? 0x818CF8 : 0x60A5FA),
                Color(hex: isDark ? 0x60A5FA : 0x2DD4BF),
                Color(hex: isDark ? 0x93C5FD : 0x14B8A6)
            )
        }
    }
}

/// Lightweight bar visualizer used in compact app views (e.g. `SessionStartedView`).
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
            Canvas { ctx, size in
                drawBars(in: &ctx, size: size, t: 0, energy: active ? 0.35 : 0.12)
            }
            .frame(width: CGFloat(barCount) * 6.5, height: maxHeight)
        } else {
            TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { context in
                let t = context.date.timeIntervalSinceReferenceDate
                let raw = processing ? (0.28 + 0.14 * sin(t * 4.2)) : Double(meter.current)
                let stepped = envelope.step(target: max(0.10, raw), now: t)
                Canvas { ctx, size in
                    drawBars(in: &ctx, size: size, t: t, energy: stepped.energy)
                }
                .frame(width: CGFloat(barCount) * 6.5, height: maxHeight)
            }
        }
    }

    private func drawBars(in ctx: inout GraphicsContext, size: CGSize, t: TimeInterval, energy: Double) {
        let barW: CGFloat = 2.6
        let spacing: CGFloat = 3.6
        let totalW = CGFloat(barCount) * barW + CGFloat(max(0, barCount - 1)) * spacing
        let startX = (size.width - totalW) / 2
        let center = Double(barCount - 1) / 2.0

        for i in 0..<barCount {
            let dist = center > 0 ? abs(Double(i) - center) / center : 0
            let bell = 1.0 - dist * 0.48
            let wave = active ? (0.52 + 0.48 * sin(t * (processing ? 4.8 : 9.2) - dist * 2.2 + Double(i) * 0.45)) : 0.35
            let h = max(3.5, size.height * CGFloat(bell * (0.20 + 0.80 * energy * wave)))
            let rect = CGRect(
                x: startX + CGFloat(i) * (barW + spacing),
                y: (size.height - h) / 2,
                width: barW,
                height: h
            )
            ctx.fill(Path(roundedRect: rect, cornerRadius: barW / 2), with: .color(color))
        }
    }
}

/// 60 fps fluid acoustic waveform inside the center orb (bars or aurora pills).
struct FluidAcousticWave: View {
    enum Style {
        /// 9 crisp symmetric white bars inside the center matte-black orb (hold-to-speak).
        case orbBars
        /// 11 luminous jade-to-cyan fluid pills (locked / processing).
        case auroraPills
    }

    let meter: AudioLevelMeter
    let style: Style
    var processing: Bool = false
    var tint: Color = .white
    var isDark: Bool = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var envelope = WaveEnvelopeState()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: reduceMotion)) { context in
            let t = reduceMotion ? 0 : context.date.timeIntervalSinceReferenceDate
            let raw = processing ? (0.26 + 0.14 * sin(t * 4.0)) : Double(meter.current)
            let energy = reduceMotion ? 0.22 : envelope.step(target: raw, now: t).energy

            Canvas { ctx, size in
                switch style {
                case .orbBars:
                    drawOrbBars(in: &ctx, size: size, t: t, energy: energy)
                case .auroraPills:
                    drawAuroraPills(in: &ctx, size: size, t: t, energy: energy)
                }
            }
        }
        .allowsHitTesting(false)
    }

    private func drawOrbBars(in ctx: inout GraphicsContext, size: CGSize, t: TimeInterval, energy: Double) {
        let count = 9
        let barW: CGFloat = 3.0
        let gap: CGFloat = 3.8
        let totalW = CGFloat(count) * barW + CGFloat(count - 1) * gap
        let startX = (size.width - totalW) / 2
        let maxH = min(size.height, 34)
        let center = Double(count - 1) / 2.0

        for i in 0..<count {
            let norm = (Double(i) - center) / center
            let dist = abs(norm)
            let bell = exp(-dist * dist * 1.45)
            // Quiet state rests as calm low dots (~4..6 pt); speaking blooms crisply and proportionally.
            let idleBreath = 0.04 + 0.03 * (0.5 + 0.5 * sin(t * 2.6 - dist * 1.8))
            let primary = 0.50 + 0.50 * sin(t * 10.2 - dist * 2.8 + Double(i % 3) * 0.7)
            let secondary = 0.50 + 0.50 * cos(t * 6.0 + norm * 2.4)
            let speechWave = energy * (0.42 + 0.58 * (0.65 * primary + 0.35 * secondary))
            let h = max(3.6, maxH * CGFloat(idleBreath + bell * speechWave * 0.94))

            let rect = CGRect(
                x: startX + CGFloat(i) * (barW + gap),
                y: (size.height - h) / 2,
                width: barW,
                height: h
            )
            ctx.fill(Path(roundedRect: rect, cornerRadius: barW / 2), with: .color(tint))
        }
    }

    private func drawAuroraPills(in ctx: inout GraphicsContext, size: CGSize, t: TimeInterval, energy: Double) {
        let count = 9
        let dotW: CGFloat = 3.8
        let gap: CGFloat = 4.4
        let totalW = CGFloat(count) * dotW + CGFloat(count - 1) * gap
        let startX = (size.width - totalW) / 2
        let maxH = min(size.height, 28)
        let center = Double(count - 1) / 2.0

        let gradient = Gradient(colors: [
            Color(hex: 0x34D399),
            Color(hex: 0x2DD4BF),
            Color(hex: 0x38BDF8),
        ])
        let shading = GraphicsContext.Shading.linearGradient(
            gradient,
            startPoint: CGPoint(x: startX, y: size.height / 2),
            endPoint: CGPoint(x: startX + totalW, y: size.height / 2)
        )

        for i in 0..<count {
            let norm = (Double(i) - center) / center
            let dist = abs(norm)
            let bell = 0.40 + 0.60 * exp(-dist * dist * 1.45)
            let speed = processing ? 5.2 : 8.4
            let phase = processing ? (t * speed - Double(i) * 0.62) : (t * speed - dist * 2.5)
            let wave = 0.5 + 0.5 * sin(phase)
            let amp = processing
                ? (0.20 + 0.42 * wave)
                : (0.06 + energy * (0.40 + 0.60 * wave))
            let h = max(dotW, maxH * CGFloat(bell * amp))

            let rect = CGRect(
                x: startX + CGFloat(i) * (dotW + gap),
                y: (size.height - h) / 2,
                width: dotW,
                height: h
            )
            ctx.fill(Path(roundedRect: rect, cornerRadius: dotW / 2), with: shading)
        }
    }
}

/// Top feedback & fallback transcript band (used for done/error toasts and selection-correction preview).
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
                    Text(locked ? L("正在倾听 · 点击中央圆钮结束", "Listening · Tap orb to finish") : L("正在倾听…", "Listening…"))
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(secondaryColor)
                        .transition(.opacity)
                case .processing(_, let label):
                    Text(label)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(secondaryColor)
                        .transition(.opacity)
                case .done(let message):
                    feedback(message, symbol: "checkmark.circle.fill", tint: Ink.forest)
                        .t4BlurReplaceTransition()
                case .error(let message):
                    feedback(message, symbol: "exclamationmark.circle.fill", tint: Ink.vermilion)
                        .transition(.opacity)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 20)
        .animation(.easeInOut(duration: 0.16), value: kind)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .accessibilityAddTraits(.updatesFrequently)
    }

    private var transcript: (text: String, processing: Bool)? {
        switch phase {
        case .recording(let text, _) where !text.isEmpty: return (text, false)
        case .processing(let text, _) where !text.isEmpty: return (text, true)
        default: return nil
        }
    }

    private func feedback(_ message: String, symbol: String, tint: Color) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(tint)
            Text(message)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(inkColor)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .minimumScaleFactor(0.85)
        }
    }

    private var kind: Int {
        switch phase {
        case .recording(let t, _): return t.isEmpty ? 0 : 1
        case .processing(let t, _): return t.isEmpty ? 2 : 3
        case .done: return 4
        case .error: return 5
        }
    }

    private var accessibilityText: String {
        switch phase {
        case .recording(let t, _): return t.isEmpty ? L("正在倾听", "Listening") : t
        case .processing(let t, let label): return t.isEmpty ? label : "\(label)：\(t)"
        case .done(let msg), .error(let msg): return msg
        }
    }
}

/// Auto-scrolling live transcript fallback (used during selection correction or when inline marked text isn't active).
private struct TranscriptRoll: View {
    let text: String
    let processing: Bool
    let inkColor: Color
    let secondaryColor: Color

    @State private var measuredHeight: CGFloat = 0

    private var isMultiLineCandidate: Bool {
        text.count > 16 || text.contains("\n")
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: isMultiLineCandidate ? .leading : .center, spacing: 0) {
                    BloomingInkText(text: text, color: processing ? secondaryColor : inkColor)
                        .font(.system(size: 15, weight: .medium))
                        .lineSpacing(3)
                        .multilineTextAlignment(isMultiLineCandidate ? .leading : .center)
                        .frame(maxWidth: .infinity, alignment: isMultiLineCandidate ? .leading : .center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 8)
                        .padding(.bottom, 6)
                        .background(
                            GeometryReader { geo in
                                Color.clear
                                    .onAppear { measuredHeight = geo.size.height }
                                    .onChange(of: geo.size.height) { newH in
                                        guard abs(newH - measuredHeight) > 0.5 else { return }
                                        measuredHeight = newH
                                    }
                            }
                        )

                    Color.clear
                        .frame(height: 1)
                        .id("transcript-bottom")
                }
            }
            .onAppear {
                proxy.scrollTo("transcript-bottom", anchor: .bottom)
            }
            .t4OnChange(of: text) { _, _ in
                DispatchQueue.main.async {
                    withAnimation(.easeOut(duration: 0.16)) {
                        proxy.scrollTo("transcript-bottom", anchor: .bottom)
                    }
                }
            }
            .t4OnChange(of: measuredHeight) { oldH, newH in
                guard newH > oldH else { return }
                DispatchQueue.main.async {
                    withAnimation(.easeOut(duration: 0.18)) {
                        proxy.scrollTo("transcript-bottom", anchor: .bottom)
                    }
                }
            }
        }
        .mask {
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .black, location: 0.22),
                    .init(color: .black, location: 1),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }
}

private struct BloomingInkText: View {
    let text: String
    let color: Color

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var settledCount = Int.max
    @State private var arrivedAt = Date.distantPast
    @State private var blooming = false

    private static let duration: Double = 0.24
    private static let maxBloomChars = 12

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !blooming)) { context in
            let progress = min(1, max(0, context.date.timeIntervalSince(arrivedAt) / Self.duration))
            let split = text.index(text.startIndex, offsetBy: min(settledCount, text.count))
            let settled = Text(verbatim: String(text[..<split])).foregroundColor(color)
            let fresh = Text(verbatim: String(text[split...])).foregroundColor(color.opacity(0.38 + 0.62 * progress))
            Text("\(settled)\(fresh)")
        }
        .t4OnChange(of: text) { old, new in
            guard !reduceMotion else { return }
            settledCount = max(old.commonPrefix(with: new).count, max(0, new.count - Self.maxBloomChars))
            arrivedAt = .now
            blooming = true
        }
        .task(id: arrivedAt) {
            guard blooming else { return }
            try? await Task.sleep(for: .milliseconds(280))
            if !Task.isCancelled { blooming = false }
        }
    }
}
