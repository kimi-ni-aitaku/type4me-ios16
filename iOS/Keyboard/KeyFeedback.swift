import AudioToolbox
import SwiftUI
import UIKit

/// Centralized cached haptic & sound generators (zero per-tap allocations).
@MainActor
enum KeyFeedback {
    enum Kind {
        case character, delete, modifier

        var sound: SystemSoundID {
            switch self {
            case .character: return 1104
            case .delete: return 1155
            case .modifier: return 1156
            }
        }
    }

    private static var haptics = SharedSettings.keyHaptics
    private static var sounds = SharedSettings.keySounds
    private static let light = UIImpactFeedbackGenerator(style: .light)
    private static let medium = UIImpactFeedbackGenerator(style: .medium)
    private static let crossing = UIImpactFeedbackGenerator(style: .rigid)
    private static let selection = UISelectionFeedbackGenerator()
    private static let notification = UINotificationFeedbackGenerator()

    static func reload() {
        haptics = SharedSettings.keyHaptics
        sounds = SharedSettings.keySounds
        if haptics {
            light.prepare()
            medium.prepare()
        }
    }

    static func prepareCrossing() {
        guard haptics else { return }
        crossing.prepare()
    }

    static func playCrossing(entering: Bool) {
        guard haptics else { return }
        crossing.impactOccurred(intensity: entering ? 1 : 0.5)
    }

    static func playTick() {
        guard haptics else { return }
        selection.selectionChanged()
    }

    static func playSelection() {
        guard haptics else { return }
        selection.selectionChanged()
    }

    static func playImpact(_ style: UIImpactFeedbackGenerator.FeedbackStyle) {
        guard haptics else { return }
        switch style {
        case .light: light.impactOccurred()
        default: medium.impactOccurred()
        }
    }

    static func playSuccess() {
        guard haptics else { return }
        notification.notificationOccurred(.success)
    }

    static func play(_ kind: Kind, throttleSound: Bool = false) {
        if haptics {
            let gen = kind == .character ? light : medium
            gen.impactOccurred(intensity: kind == .character ? 0.55 : 0.78)
        }
        if sounds, !throttleSound {
            AudioServicesPlaySystemSound(kind.sound)
        }
    }
}

struct KeyPressStyle: ButtonStyle {
    let feedback: KeyFeedback.Kind

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
            .t4OnChange(of: configuration.isPressed) { _, pressed in
                if pressed { KeyFeedback.play(feedback) }
            }
    }
}

/// Touch-down repeat modifier with `@GestureState` cancellation protection:
/// if a system gesture or alert interrupts the drag without calling `onEnded`,
/// `@GestureState` resets to `false` and tears down the timer immediately.
struct KeyRepeat: ViewModifier {
    let feedback: KeyFeedback.Kind
    var accelerates = false
    var enabled = true
    var swipeUp: SwipeUp? = nil
    let action: () -> Void

    struct SwipeUp {
        let armed: Binding<Bool>
        let action: (Int) -> Void
    }

    static let swipeDistance: CGFloat = 30

    @GestureState private var isTouching = false
    @State private var timer: Timer?
    @State private var repeats = 0

    func body(content: Content) -> some View {
        content
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($isTouching) { _, state, _ in
                        state = true
                    }
                    .onChanged { value in
                        guard enabled else { return }
                        if timer == nil, swipeUp?.armed.wrappedValue != true, repeats == 0 {
                            startPress()
                        }
                        guard let swipeUp else { return }
                        let up = value.translation.height < -Self.swipeDistance
                        guard up != swipeUp.armed.wrappedValue else { return }
                        stopTimer()
                        swipeUp.armed.wrappedValue = up
                        KeyFeedback.playCrossing(entering: up)
                    }
                    .onEnded { _ in
                        finishPress(triggered: true)
                    }
            )
            .t4OnChange(of: isTouching) { was, now in
                guard was, !now else { return }
                // Defer 50ms so normal `.onEnded` always fires first; catches system interruptions only.
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(50))
                    if !isTouching, repeats > 0 { finishPress(triggered: false) }
                }
            }
            .onDisappear {
                finishPress(triggered: false)
            }
    }

    private func startPress() {
        KeyFeedback.play(feedback)
        action()
        repeats = 1
        if swipeUp != nil { KeyFeedback.prepareCrossing() }
        timer = Timer.scheduledTimer(withTimeInterval: 0.42, repeats: false) { _ in
            MainActor.assumeIsolated {
                guard repeats > 0 else { return }
                schedule(every: 0.085)
            }
        }
    }

    private func schedule(every interval: TimeInterval) {
        stopTimer()
        guard repeats > 0 else { return }
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { _ in
            MainActor.assumeIsolated {
                guard repeats > 0 else {
                    stopTimer()
                    return
                }
                // Throttle system sound at 25 Hz accelerated speed to avoid audio congestion.
                let fast = accelerates && repeats > 20
                KeyFeedback.play(feedback, throttleSound: fast && (repeats % 2 == 1))
                action()
                repeats += 1
                if accelerates, repeats == 20 {
                    schedule(every: 0.045)
                }
            }
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func finishPress(triggered: Bool) {
        stopTimer()
        let count = repeats
        repeats = 0
        if let swipeUp, swipeUp.armed.wrappedValue {
            swipeUp.armed.wrappedValue = false
            if triggered { swipeUp.action(max(1, count)) }
        }
    }
}
