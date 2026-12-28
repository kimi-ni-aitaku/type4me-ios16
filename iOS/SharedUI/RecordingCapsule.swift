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

/// Mutable per-visualizer attack/release smoother so 60 fps `Canvas` waveforms
/// move with silky elastic inertia (WeChat Keyboard × NetEase Bage feel)
/// without allocating SwiftUI state or triggering view-tree diffs.
final class WaveEnvelopeState {
    var smoothed: Double = 0.08
    var lastTime: TimeInterval = 0

    func step(target raw: Double, now: TimeInterval) -> Double {
        let clamped = min(1, max(0, raw))
        let dt = lastTime > 0 ? min(0.05, max(0.001, now - lastTime)) : (1.0 / 60.0)
        lastTime = now
        // Fast attack so syllables pop responsively; silky release so bars glide down cleanly.
        let rate = clamped > smoothed ? 18.0 : 7.5
        let alpha = 1.0 - exp(-rate * dt)
        smoothed += (clamped - smoothed) * alpha
        return smoothed
    }
}

/// What the recording caption displays above the acoustic stage.
enum RecordingCaptionPhase: Equatable {
    case recording(text: String, locked: Bool)
    case processing(text: String, label: String)
    case done(message: String)
    case error(message: String)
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
                let energy = envelope.step(target: max(0.10, raw), now: t)
                Canvas { ctx, size in
                    drawBars(in: &ctx, size: size, t: t, energy: energy)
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

/// 60 fps fluid acoustic Canvas visualizer inspired by WeChat Keyboard & NetEase Bage.
/// Zero Metal shaders, zero SwiftUI view diffs; reads directly from `mmap` `AudioLevelMeter`.
struct FluidAcousticWave: View {
    enum Style {
        /// 13 crisp vertical bars inside the curved bottom dome (hold-to-speak).
        case domeBars
        /// 13 luminous jade-to-cyan floating pills in the aurora stage (locked / processing).
        case auroraPills
    }

    let meter: AudioLevelMeter
    let style: Style
    var processing: Bool = false
    var tint: Color = .primary
    var isDark: Bool = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var envelope = WaveEnvelopeState()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: reduceMotion)) { context in
            let t = reduceMotion ? 0 : context.date.timeIntervalSinceReferenceDate
            let raw = processing ? (0.26 + 0.14 * sin(t * 3.8)) : Double(meter.current)
            let energy = reduceMotion ? 0.32 : envelope.step(target: max(0.08, raw), now: t)

            Canvas { ctx, size in
                switch style {
                case .domeBars:
                    drawDomeBars(in: &ctx, size: size, t: t, energy: energy)
                case .auroraPills:
                    drawAuroraPills(in: &ctx, size: size, t: t, energy: energy)
                }
            }
        }
        .allowsHitTesting(false)
    }

    private func drawDomeBars(in ctx: inout GraphicsContext, size: CGSize, t: TimeInterval, energy: Double) {
        let count = 13
        let barW: CGFloat = 3.2
        let gap: CGFloat = 4.4
        let totalW = CGFloat(count) * barW + CGFloat(count - 1) * gap
        let startX = (size.width - totalW) / 2
        let maxH = min(size.height, 34)
        let center = Double(count - 1) / 2.0

        for i in 0..<count {
            let norm = (Double(i) - center) / center // -1 ... 1
            let dist = abs(norm)
            // Gaussian-like symmetric acoustic bell curve (tall center, tapered edges)
            let bell = exp(-dist * dist * 1.45)
            let ripple = 0.50 + 0.50 * sin(t * 9.6 - dist * 3.1 + Double(i % 3) * 0.65)
            let secondary = 0.50 + 0.50 * cos(t * 5.8 + norm * 2.4)
            let motion = 0.65 * ripple + 0.35 * secondary
            let level = 0.16 + 0.84 * pow(energy, 0.82) * motion
            let h = max(4.5, maxH * CGFloat(bell * level + 0.10 * (1 - dist * 0.4)))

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
        let count = 13
        let dotW: CGFloat = 4.6
        let gap: CGFloat = 6.2
        let totalW = CGFloat(count) * dotW + CGFloat(count - 1) * gap
        let startX = (size.width - totalW) / 2
        let maxH = min(size.height, 26)
        let center = Double(count - 1) / 2.0

        // Fresh jade-green → mint-teal → sky-cyan horizontal gradient matching WeChat Keyboard
        let gradient = Gradient(colors: isDark ? [
            Color(hex: 0x34D399),
            Color(hex: 0x2DD4BF),
            Color(hex: 0x38BDF8),
        ] : [
            Color(hex: 0x16B37C),
            Color(hex: 0x20BDB0),
            Color(hex: 0x38B6D8),
        ])
        let shading = GraphicsContext.Shading.linearGradient(
            gradient,
            startPoint: CGPoint(x: startX, y: size.height / 2),
            endPoint: CGPoint(x: startX + totalW, y: size.height / 2)
        )

        for i in 0..<count {
            let norm = (Double(i) - center) / center
            let dist = abs(norm)
            let bell = 0.45 + 0.55 * exp(-dist * dist * 1.6)
            // Traveling liquid wave from left to right (processing) or breathing center-out (listening)
            let speed = processing ? 5.2 : 7.8
            let phase = processing ? (t * speed - Double(i) * 0.55) : (t * speed - dist * 2.8)
            let wave = 0.5 + 0.5 * sin(phase)
            let amp = processing ? (0.30 + 0.42 * wave) : (0.18 + 0.82 * pow(energy, 0.80) * (0.38 + 0.62 * wave))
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

/// Unclipped, cleanly aligned live transcript band sitting above the acoustic stage.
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
                    Text(locked ? L("轻触下方结束", "Tap dome below to finish") : L("正在倾听…", "Listening…"))
                        .font(.system(size: 14.5, weight: .medium))
                        .foregroundStyle(secondaryColor)
                        .transition(.opacity)
                case .processing(_, let label):
                    Text(label)
                        .font(.system(size: 14.5, weight: .medium))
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

/// Auto-scrolling live transcript with clean alignment, soft top mist fade,
/// and layout-aware bottom tracking so the newest line is NEVER clipped.
private struct TranscriptRoll: View {
    let text: String
    let processing: Bool
    let inkColor: Color
    let secondaryColor: Color

    @State private var measuredHeight: CGFloat = 0

    /// Short phrases center gracefully; multi-line speech aligns flush-leading for crisp readability.
    private var isMultiLineCandidate: Bool {
        text.count > 16 || text.contains("\n")
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: isMultiLineCandidate ? .leading : .center, spacing: 0) {
                    BloomingInkText(text: text, color: processing ? secondaryColor : inkColor)
                        .font(.system(size: 15.5, weight: .medium))
                        .lineSpacing(3.5)
                        .multilineTextAlignment(isMultiLineCandidate ? .leading : .center)
                        .frame(maxWidth: .infinity, alignment: isMultiLineCandidate ? .leading : .center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 10)
                        .padding(.bottom, 8)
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
                    withAnimation(.easeOut(duration: 0.18)) {
                        proxy.scrollTo("transcript-bottom", anchor: .bottom)
                    }
                }
            }
            .t4OnChange(of: measuredHeight) { oldH, newH in
                guard newH > oldH else { return }
                DispatchQueue.main.async {
                    withAnimation(.easeOut(duration: 0.20)) {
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

/// Freshly arrived words bloom smoothly from 38% to 100% opacity, then pause.
private struct BloomingInkText: View {
    let text: String
    let color: Color

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var settledCount = Int.max
    @State private var arrivedAt = Date.distantPast
    @State private var blooming = false

    private static let duration: Double = 0.26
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
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { blooming = false }
        }
    }
}
