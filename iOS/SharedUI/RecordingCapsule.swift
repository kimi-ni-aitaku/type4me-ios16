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

/// What the recording caption displays above the mic pill.
enum RecordingCaptionPhase: Equatable {
    case recording(text: String, locked: Bool)
    case processing(text: String, label: String)
    case done(message: String)
    case error(message: String)
}

/// Ultra-lightweight Editorial Ink soundwave visualizer (ZERO Metal, ZERO GPU shader compile).
/// Drives 5–7 crisp vertical ink bars from `AudioLevelMeter` at 30 fps ONLY while active;
/// pauses completely when idle to keep keyboard extension memory under ~18 MB.
struct InkWaveVisualizer: View {
    let meter: AudioLevelMeter
    var active: Bool
    var processing: Bool = false
    var color: Color
    var barCount: Int = 5
    var maxHeight: CGFloat = 18

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if !active || reduceMotion {
            bars(at: 0, energy: active ? 0.35 : 0.08)
        } else {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
                let t = context.date.timeIntervalSinceReferenceDate
                let raw = processing ? Float(0.28 + 0.14 * sin(t * 4.2)) : meter.current
                bars(at: t, energy: CGFloat(max(0.12, raw)))
            }
        }
    }

    private func bars(at t: TimeInterval, energy: CGFloat) -> some View {
        HStack(spacing: 3) {
            ForEach(0..<barCount, id: \.self) { index in
                let centerDist = abs(CGFloat(index) - CGFloat(barCount - 1) / 2) / max(1, CGFloat(barCount - 1) / 2)
                let envelope = 1.0 - centerDist * 0.45
                let phase = sin(t * (processing ? 4.8 : 9.5) + Double(index) * 0.95)
                let dynamic = active ? (0.45 + 0.55 * CGFloat((phase + 1) / 2)) : 0.35
                let h = max(3.5, maxHeight * envelope * (0.22 + 0.78 * energy * dynamic))
                Capsule(style: .continuous)
                    .fill(color)
                    .frame(width: 2.4, height: h)
            }
        }
        .frame(height: maxHeight)
    }
}

/// Editorial Ink-Bloom live transcript banner sitting cleanly over the top bar.
/// Zero 60 fps idle `TimelineView`, zero `PreferenceKey` feedback loops.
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
                case .recording:
                    HStack(spacing: 7) {
                        Circle()
                            .fill(Ink.vermilion)
                            .frame(width: 6, height: 6)
                        Text(L("正在倾听…", "Listening…"))
                            .font(Ink.serif(15, weight: .medium))
                            .foregroundStyle(secondaryColor)
                    }
                    .transition(.opacity)
                case .processing(_, let label):
                    HStack(spacing: 8) {
                        InkWaveVisualizer(meter: meter, active: true, processing: true, color: inkColor, barCount: 3, maxHeight: 12)
                        Text(label)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(secondaryColor)
                    }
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
        .frame(maxWidth: .infinity, minHeight: 44, maxHeight: 58)
        .padding(.horizontal, 18)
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

/// Auto-scrolling editorial manuscript roll with soft top fade and Ink-Bloom arrival.
private struct TranscriptRoll: View {
    let text: String
    let processing: Bool
    let inkColor: Color
    let secondaryColor: Color

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 0) {
                    BloomingInkText(text: text, color: processing ? secondaryColor : inkColor)
                        .font(.system(size: 15.5, weight: .medium))
                        .lineSpacing(2)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                    Color.clear
                        .frame(height: 1)
                        .id("bottom")
                }
            }
            .onAppear { proxy.scrollTo("bottom", anchor: .bottom) }
            .t4OnChange(of: text) { _, _ in
                withAnimation(.easeOut(duration: 0.22)) {
                    proxy.scrollTo("bottom", anchor: .bottom)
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

/// Freshly arrived words ink-fade from 35% to 100% opacity, then pause completely.
private struct BloomingInkText: View {
    let text: String
    let color: Color

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var settledCount = Int.max
    @State private var arrivedAt = Date.distantPast
    @State private var blooming = false

    private static let duration: Double = 0.28
    private static let maxBloomChars = 12

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !blooming)) { context in
            let progress = min(1, max(0, context.date.timeIntervalSince(arrivedAt) / Self.duration))
            let split = text.index(text.startIndex, offsetBy: min(settledCount, text.count))
            let settled = Text(verbatim: String(text[..<split])).foregroundColor(color)
            let fresh = Text(verbatim: String(text[split...])).foregroundColor(color.opacity(0.35 + 0.65 * progress))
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
            try? await Task.sleep(for: .milliseconds(320))
            if !Task.isCancelled { blooming = false }
        }
    }
}
