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

/// Elastic attack/release envelope + smooth cloud-drift integrator.
/// Drives 30 fps zero-bitmap SwiftUI layers with organic inertia.
final class WaveEnvelopeState {
    var smoothed: Double = 0
    var peakTrail: Double = 0
    var driftPhase: Double = 0
    var lastTime: TimeInterval = 0

    func step(target raw: Double, now: TimeInterval) -> (energy: Double, trail: Double, drift: Double) {
        let clamped = min(1, max(0, raw))
        let dt = lastTime > 0 ? min(0.06, max(0.001, now - lastTime)) : (1.0 / 30.0)
        lastTime = now

        // Crisp syllable attack; calm weighted release back to stillness.
        let rate = clamped > smoothed ? 18.0 : 9.5
        smoothed += (clamped - smoothed) * (1.0 - exp(-rate * dt))

        let trailRate = smoothed > peakTrail ? 7.5 : 3.8
        peakTrail += (smoothed - peakTrail) * (1.0 - exp(-trailRate * dt))

        // Clouds drift dreamily in silence, swirl noticeably faster when speaking.
        driftPhase += dt * (0.45 + smoothed * 2.1)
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

/// Signature Voice Orb Renderer supporting two zero-bitmap flagship styles:
/// 1. `.skyCloud` — ChatGPT-inspired cerulean sky & drifting sunlit pearl clouds inside a luminous sphere,
///    built exclusively with feathered `RadialGradient` layers (ZERO `.blur()` offscreen passes, ZERO `Canvas` RAM spike!).
/// 2. `.typelessZen` — Typeless-inspired bold matte obsidian sphere with 7 crisp high-contrast bars
///    (resting as 7 tranquil dots when silent) and a single proportional translucent outer ring.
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

    let style: SharedSettings.OrbStyle
    let meter: AudioLevelMeter
    let mood: Mood
    let diameter: CGFloat
    let isDark: Bool
    var isCorrecting: Bool = false
    var idleSymbol: String? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var env = WaveEnvelopeState()

    private var isActive: Bool {
        switch mood {
        case .holding, .cancel, .lock, .locked, .processing: return true
        case .idle, .needsApp: return false
        }
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: isActive ? (1.0 / 30.0) : (1.0 / 15.0), paused: reduceMotion || (!isActive && style == .typelessZen))) { context in
            let t = reduceMotion ? 0 : context.date.timeIntervalSinceReferenceDate
            let raw: Double = {
                if reduceMotion || !isActive { return 0 }
                if mood == .processing { return 0.28 + 0.14 * sin(t * 3.8) }
                return Double(meter.current)
            }()
            let state = reduceMotion
                ? (energy: isActive ? 0.16 : 0, trail: isActive ? 0.16 : 0, drift: 0)
                : env.step(target: raw, now: t)

            switch style {
            case .skyCloud:
                skyCloudBody(t: t, energy: state.energy, trail: state.trail, drift: state.drift)
            case .typelessZen:
                typelessZenBody(t: t, energy: state.energy, trail: state.trail)
            }
        }
    }

    // MARK: - Style 1: Sky Cloud (ChatGPT Luminous Cerulean Sky & Drifting Sunlit Clouds)

    private func skyCloudBody(t: TimeInterval, energy: Double, trail: Double, drift: Double) -> some View {
        let colors = skyColors
        let liveDiameter = diameter + (isActive ? CGFloat(energy) * 7 : 0)
        // Single refined atmospheric halo ring — whisper-subtle when silent, blooms proportionally on speech
        let haloExtra: CGFloat = isActive ? (10 + CGFloat(trail) * 30) : 6
        let haloOpacity: Double = isActive ? (0.14 + trail * 0.24) : 0.10

        return ZStack {
            // Outer atmospheric sky halo (Typeless-grade single clean ring discipline)
            if mood != .needsApp {
                Circle()
                    .fill(colors.halo.opacity(haloOpacity))
                    .frame(width: liveDiameter + haloExtra, height: liveDiameter + haloExtra)
            }

            // Core spherical sky dome + feathered sunlit cloud wisps (zero .blur(), zero Canvas!)
            ZStack {
                if mood == .needsApp {
                    Circle()
                        .fill(isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.06))
                } else {
                    // Base cerulean-to-periwinkle diagonal sky gradient
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [colors.skyTop, colors.skyMid, colors.skyBottom],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )

                    // Cloud Layer 1: large diagonal sunlit cumulus bank sweeping across upper-right
                    cloudWisp(
                        color: colors.cloudBright,
                        opacity: 0.72 + energy * 0.20,
                        width: liveDiameter * 1.15,
                        height: liveDiameter * 0.78,
                        x: CGFloat(cos(drift * 0.55)) * liveDiameter * 0.18 + liveDiameter * 0.10,
                        y: CGFloat(sin(drift * 0.42)) * liveDiameter * 0.14 - liveDiameter * 0.12,
                        angle: .degrees(-24 + sin(drift * 0.35) * 14)
                    )

                    // Cloud Layer 2: soft pearl-white drifting veil across lower-left
                    cloudWisp(
                        color: colors.cloudSoft,
                        opacity: 0.64 + trail * 0.22,
                        width: liveDiameter * 1.05,
                        height: liveDiameter * 0.68,
                        x: -CGFloat(sin(drift * 0.48 + 1.1)) * liveDiameter * 0.20 - liveDiameter * 0.08,
                        y: CGFloat(cos(drift * 0.52 + 0.5)) * liveDiameter * 0.14 + liveDiameter * 0.16,
                        angle: .degrees(18 + cos(drift * 0.32) * 12)
                    )

                    // Cloud Layer 3: deep cerulean pocket creating realistic sky depth contrast
                    cloudWisp(
                        color: colors.skyDepth,
                        opacity: 0.45 + (1 - energy) * 0.18,
                        width: liveDiameter * 0.88,
                        height: liveDiameter * 0.72,
                        x: CGFloat(sin(drift * 0.38 + 2.2)) * liveDiameter * 0.22,
                        y: -CGFloat(cos(drift * 0.44 + 1.4)) * liveDiameter * 0.20,
                        angle: .degrees(35)
                    )

                    // Cloud Layer 4: sunlit pearl vocal core blooming gently when speaking or processing
                    if isActive {
                        RadialGradient(
                            colors: [
                                Color.white.opacity(mood == .processing ? 0.58 : (0.16 + energy * 0.58)),
                                Color.white.opacity(0.08 + energy * 0.16),
                                .clear,
                            ],
                            center: .center,
                            startRadius: 0,
                            endRadius: liveDiameter * (0.34 + CGFloat(energy) * 0.22)
                        )
                    }

                    // 3D optical specular rim sheen (top-left sunlight + subtle bottom sky bounce)
                    Circle()
                        .strokeBorder(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(0.62),
                                    Color.white.opacity(0.14),
                                    colors.skyBottom.opacity(0.30),
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 1.2
                        )
                }
            }
            .frame(width: liveDiameter, height: liveDiameter)
            .clipShape(Circle())
            .shadow(color: colors.shadow.opacity(isDark ? 0.36 : 0.22), radius: isActive ? 18 : 12, y: 5)

            // Foreground emblem: crisp white mic at idle, delicate 7-bar Typeless-grade wave when active
            if isActive {
                sevenBarWaveform(
                    t: t,
                    energy: energy,
                    processing: mood == .processing,
                    barColor: Color.white.opacity(0.95),
                    barWidth: 3.8,
                    spacing: 4.8,
                    maxHeight: liveDiameter * 0.34
                )
                .shadow(color: colors.skyDepth.opacity(0.32), radius: 3, y: 1)
            } else {
                Image(systemName: idleSymbol ?? (mood == .needsApp ? "mic" : (isCorrecting ? "pencil" : "mic.fill")))
                    .font(.system(size: diameter * 0.31, weight: .medium))
                    .foregroundStyle(mood == .needsApp ? (isDark ? Color.white : Color(hex: 0x111214)) : Color.white)
                    .shadow(color: colors.skyDepth.opacity(mood == .needsApp ? 0 : 0.28), radius: 4, y: 1)
                    .t4SymbolReplace()
            }
        }
    }

    private func cloudWisp(
        color: Color,
        opacity: Double,
        width: CGFloat,
        height: CGFloat,
        x: CGFloat,
        y: CGFloat,
        angle: Angle
    ) -> some View {
        Ellipse()
            .fill(
                RadialGradient(
                    stops: [
                        .init(color: color.opacity(opacity), location: 0),
                        .init(color: color.opacity(opacity * 0.55), location: 0.45),
                        .init(color: color.opacity(opacity * 0.14), location: 0.78),
                        .init(color: .clear, location: 1),
                    ],
                    center: .center,
                    startRadius: 0,
                    endRadius: max(width, height) * 0.5
                )
            )
            .frame(width: width, height: height)
            .rotationEffect(angle)
            .offset(x: x, y: y)
    }

    private var skyColors: (skyTop: Color, skyMid: Color, skyBottom: Color, skyDepth: Color, cloudBright: Color, cloudSoft: Color, halo: Color, shadow: Color) {
        switch mood {
        case .cancel:
            return (
                Color(hex: 0xF43F5E), Color(hex: 0xFB7185), Color(hex: 0xFDA4AF),
                Color(hex: 0xE11D48), Color(hex: 0xFFF1F2), Color(hex: 0xFFE4E6),
                Color(hex: 0xFB7185), Color(hex: 0xE11D48)
            )
        case .lock:
            return (
                Color(hex: 0x10B981), Color(hex: 0x34D399), Color(hex: 0xA7F3D0),
                Color(hex: 0x059669), Color(hex: 0xFFFFFF), Color(hex: 0xECFDF5),
                Color(hex: 0x34D399), Color(hex: 0x059669)
            )
        default:
            // Signature ChatGPT Cerulean Sky & Pearl Clouds
            return isDark ? (
                Color(hex: 0x4F83F1), Color(hex: 0x7BA9FF), Color(hex: 0xBFD7FF),
                Color(hex: 0x3B69D8), Color(hex: 0xFFFFFF), Color(hex: 0xE5F0FF),
                Color(hex: 0x7BA9FF), Color(hex: 0x3B69D8)
            ) : (
                Color(hex: 0x6CA4FF), Color(hex: 0x9BC3FF), Color(hex: 0xD2E4FF),
                Color(hex: 0x5B8FF9), Color(hex: 0xFFFFFF), Color(hex: 0xF0F6FF),
                Color(hex: 0x85B6FF), Color(hex: 0x6296F5)
            )
        }
    }

    // MARK: - Style 2: Typeless Zen (Faithful Minimalist Obsidian + 7 Crisp Bars + Single Halo)

    private func typelessZenBody(t: TimeInterval, energy: Double, trail: Double) -> some View {
        let fill: Color = {
            switch mood {
            case .cancel: return isDark ? Color(hex: 0xF87171) : Color(hex: 0xDC2626)
            case .lock: return isDark ? Color(hex: 0x34D399) : Color(hex: 0x16A34A)
            case .needsApp: return isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.06)
            default: return isDark ? Color(hex: 0x1E1F24) : Color(hex: 0x0D0E10)
            }
        }()

        // Exact Typeless restraint: zero ring when silent; single smooth proportional grey ring on speech!
        let haloExtra: CGFloat = isActive ? (CGFloat(trail) * 42) : 0
        let haloColor: Color = {
            if mood == .cancel { return Color(hex: 0xEF4444).opacity(0.24) }
            if mood == .lock { return Color(hex: 0x10B981).opacity(0.24) }
            return isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.085)
        }()

        return ZStack {
            if isActive, haloExtra > 2 {
                Circle()
                    .fill(haloColor)
                    .frame(width: diameter + haloExtra, height: diameter + haloExtra)
            }

            Circle()
                .fill(fill)
                .frame(width: diameter, height: diameter)
                .overlay(
                    Circle().strokeBorder(
                        isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.05),
                        lineWidth: 0.75
                    )
                )
                .shadow(color: Color.black.opacity(isDark ? 0.34 : 0.14), radius: 10, y: 4)

            if isActive {
                sevenBarWaveform(
                    t: t,
                    energy: energy,
                    processing: mood == .processing,
                    barColor: .white,
                    barWidth: 4.0,
                    spacing: 5.0,
                    maxHeight: diameter * 0.36
                )
            } else {
                Image(systemName: idleSymbol ?? (mood == .needsApp ? "mic" : (isCorrecting ? "pencil" : "mic.fill")))
                    .font(.system(size: diameter * 0.30, weight: .medium))
                    .foregroundStyle(mood == .needsApp ? (isDark ? Color.white : Color(hex: 0x111214)) : Color.white)
                    .t4SymbolReplace()
            }
        }
    }

    // MARK: - Typeless-Proportioned 7-Dot / 7-Bar Waveform (Tranquil Dots in Silence -> Crisp Bars on Speech)

    private func sevenBarWaveform(
        t: TimeInterval,
        energy: Double,
        processing: Bool,
        barColor: Color,
        barWidth: CGFloat,
        spacing: CGFloat,
        maxHeight: CGFloat
    ) -> some View {
        let count = 7
        let center = Double(count - 1) / 2.0
        return HStack(spacing: spacing) {
            ForEach(0..<count, id: \.self) { i in
                let norm = (Double(i) - center) / center
                let dist = abs(norm)
                let bell = exp(-dist * dist * 1.15)
                let h: CGFloat = {
                    if processing {
                        let wave = 0.5 + 0.5 * sin(t * 5.4 - Double(i) * 0.75)
                        return max(barWidth, barWidth + maxHeight * 0.42 * CGFloat(bell * wave))
                    }
                    // When quiet (energy ~ 0): rests as 7 razor-crisp still circular dots (height == barWidth)!
                    if energy < 0.025 {
                        return barWidth
                    }
                    let primary = 0.48 + 0.52 * sin(t * 10.6 - dist * 2.6 + Double(i % 3) * 0.85)
                    let secondary = 0.50 + 0.50 * cos(t * 6.4 + norm * 2.3)
                    let motion = 0.65 * primary + 0.35 * secondary
                    return max(barWidth, barWidth + (maxHeight - barWidth) * CGFloat(bell * energy * motion))
                }()
                Capsule(style: .continuous)
                    .fill(barColor)
                    .frame(width: barWidth, height: h)
            }
        }
        .frame(height: maxHeight)
    }
}

/// Subtle ambient sky-mist glow behind the keyboard ONLY while `.skyCloud` is active.
/// Pure GPU-composited `RadialGradient` (zero `Canvas`, zero `.blur()`).
struct SkyAtmosphereBackdrop: View {
    let meter: AudioLevelMeter
    let mood: SignatureVoiceOrb.Mood
    let isDark: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var env = WaveEnvelopeState()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { context in
            let t = reduceMotion ? 0 : context.date.timeIntervalSinceReferenceDate
            let raw = mood == .processing ? (0.24 + 0.10 * sin(t * 3.4)) : Double(meter.current)
            let state = reduceMotion ? (energy: 0.12, trail: 0.12, drift: 0) : env.step(target: raw, now: t)

            let tint: Color = {
                switch mood {
                case .cancel: return Color(hex: 0xFB7185)
                case .lock: return Color(hex: 0x34D399)
                default: return Color(hex: isDark ? 0x60A5FA : 0x7CB0FF)
                }
            }()
            let alpha = isDark ? (0.10 + state.trail * 0.18) : (0.12 + state.trail * 0.20)

            RadialGradient(
                colors: [tint.opacity(alpha), tint.opacity(alpha * 0.35), .clear],
                center: UnitPoint(x: 0.5, y: 0.48),
                startRadius: 20,
                endRadius: 175 + CGFloat(state.trail) * 55
            )
        }
        .allowsHitTesting(false)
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

/// Auto-scrolling live transcript fallback (used during selection correction or UU Remote / ToDesk).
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
            // Use `Text + Text` instead of `Text("\(settled)\(fresh)")` (iOS 16 LocalizedStringKey bug).
            settled + fresh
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
