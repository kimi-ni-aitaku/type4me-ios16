import SwiftUI

/// Editorial Ink Punctuation Key harmonized with iOS 16 native keyboard plates
/// and race-free `@GestureState` touch recovery.
struct PunctuationKey: View {
    @ObservedObject var model: KeyboardModel
    let palette: KBPalette

    @GestureState private var isTouching = false
    @State private var touch: Touch?
    @State private var opening: Task<Void, Never>?

    private struct Touch {
        var flicked = false
        var menuOpen = false
        var selected = 0
    }

    static let width: CGFloat = 58
    private static let cell: CGFloat = 40
    private static let menuInset: CGFloat = 4
    private static let flick: CGFloat = 18
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: Ink.keyRadius, style: .continuous) }

    var body: some View {
        let marks = model.punctuation
        face(marks)
            .background(palette.key, in: shape)
            .overlay(shape.strokeBorder(palette.hairline, lineWidth: 0.5))
            .shadow(color: palette.keyShadow, radius: 0, y: 1)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($isTouching) { _, state, _ in state = true }
                    .onChanged { changed($0, marks: marks) }
                    .onEnded { _ in ended(marks: marks, commit: true) }
            )
            .t4OnChange(of: isTouching) { was, now in
                guard was, !now else { return }
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(50))
                    if !isTouching, touch != nil { ended(marks: marks, commit: false) }
                }
            }
            .overlay(alignment: .bottomLeading) {
                if let touch, touch.menuOpen {
                    menu(marks, selected: touch.selected)
                        .offset(y: -50)
                        .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .bottomLeading)))
                }
            }
            .animation(.spring(response: 0.22, dampingFraction: 0.9), value: touch?.menuOpen)
            .onDisappear { opening?.cancel(); touch = nil }
            .accessibilityElement()
            .accessibilityLabel(L("标点", "Punctuation"))
            .accessibilityValue(marks.main)
            .accessibilityHint(L("上滑输入句号，长按选择更多标点", "Flick up for full stop, hold for more"))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { model.insert(marks.main) }
    }

    private func face(_ marks: (main: String, more: [String])) -> some View {
        let flicked = touch?.flicked == true
        return Text(flicked ? marks.more[0] : marks.main)
            .font(.system(size: 18, weight: .regular))
            .foregroundStyle(palette.ink)
            .frame(width: Self.width)
            .frame(maxHeight: .infinity)
            .overlay(alignment: .topTrailing) {
                Text(marks.more[0])
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.secondary)
                    .opacity(flicked ? 0 : 1)
                    .padding(.top, 3)
                    .padding(.trailing, 6)
            }
            .contentShape(shape)
    }

    private func menu(_ marks: (main: String, more: [String]), selected: Int) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(marks.more.enumerated()), id: \.offset) { index, mark in
                Text(mark)
                    .font(.system(size: 19))
                    .foregroundStyle(index == selected ? palette.pillForeground : palette.ink)
                    .frame(width: Self.cell, height: 42)
                    .background { if index == selected { shape.fill(palette.pillFill) } }
            }
            let toggle = marks.more.count
            HStack(spacing: 1) {
                Text("中").foregroundStyle(model.fullWidthPunctuation ? activeColor(toggle, selected) : dimColor(toggle, selected))
                Text("/").foregroundStyle(dimColor(toggle, selected))
                Text("英").foregroundStyle(model.fullWidthPunctuation ? dimColor(toggle, selected) : activeColor(toggle, selected))
            }
            .font(.system(size: 12.5, weight: .medium))
            .frame(width: Self.cell, height: 42)
            .background { if selected == toggle { shape.fill(palette.pillFill) } }
        }
        .padding(Self.menuInset)
        .background(palette.menuSurface, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(palette.hairlineStrong, lineWidth: 0.75))
        .shadow(color: .black.opacity(0.18), radius: 10, y: 3)
        .fixedSize()
    }

    private func activeColor(_ index: Int, _ selected: Int) -> Color {
        index == selected ? palette.pillForeground : palette.ink
    }
    private func dimColor(_ index: Int, _ selected: Int) -> Color {
        activeColor(index, selected).opacity(0.35)
    }

    private func changed(_ value: DragGesture.Value, marks: (main: String, more: [String])) {
        guard var current = touch else {
            touch = Touch()
            KeyFeedback.play(.character)
            opening = Task {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled, touch?.flicked == false else { return }
                touch?.menuOpen = true
                KeyFeedback.playTick()
            }
            return
        }
        if current.menuOpen {
            let index = Int(((value.location.x - Self.menuInset) / Self.cell).rounded(.down))
            let clamped = min(max(index, 0), marks.more.count)
            if clamped != current.selected {
                current.selected = clamped
                KeyFeedback.playTick()
            }
        } else {
            let flicked = value.translation.height < -Self.flick
            if flicked != current.flicked {
                current.flicked = flicked
                if flicked { opening?.cancel() }
                KeyFeedback.playTick()
            }
        }
        touch = current
    }

    private func ended(marks: (main: String, more: [String]), commit: Bool) {
        opening?.cancel()
        opening = nil
        guard let finished = touch else { return }
        touch = nil
        guard commit else { return }
        if finished.menuOpen {
            if finished.selected == marks.more.count {
                model.togglePunctuationWidth()
            } else {
                model.insert(marks.more[finished.selected])
            }
        } else {
            model.insert(finished.flicked ? marks.more[0] : marks.main)
        }
    }
}

/// Editorial Ink Spacebar with race-free horizontal cursor trackpad.
struct SpaceKey: View {
    @ObservedObject var model: KeyboardModel
    let palette: KBPalette

    @GestureState private var isTouching = false
    @State private var pressed = false
    @State private var tracking = false
    @State private var anchor: CGFloat = 0

    private static let start: CGFloat = 10
    private static let step: CGFloat = 9
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: Ink.keyRadius, style: .continuous) }

    var body: some View {
        ZStack {
            Text(L("空格", "space")).opacity(tracking ? 0 : 1)
            Image(systemName: "arrow.left.and.right").opacity(tracking ? 1 : 0)
        }
        .font(.system(size: 15, weight: .regular))
        .foregroundStyle(palette.ink)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(shape)
        .background(palette.key, in: shape)
        .overlay(shape.strokeBorder(palette.hairline, lineWidth: 0.5))
        .shadow(color: palette.keyShadow, radius: 0, y: 1)
        .animation(.easeInOut(duration: 0.12), value: tracking)
        .gesture(
            DragGesture(minimumDistance: 0)
                .updating($isTouching) { _, state, _ in state = true }
                .onChanged { value in
                    if !pressed {
                        pressed = true
                        KeyFeedback.play(.character)
                    }
                    let dx = value.translation.width
                    if !tracking {
                        guard abs(dx) > Self.start else { return }
                        tracking = true
                        anchor = dx > 0 ? Self.start : -Self.start
                    }
                    let steps = Int(((dx - anchor) / Self.step).rounded(.towardZero))
                    guard steps != 0 else { return }
                    model.moveCursor(by: steps)
                    anchor += CGFloat(steps) * Self.step
                    KeyFeedback.playTick()
                }
                .onEnded { _ in
                    if !tracking { model.insert(" ") }
                    pressed = false
                    tracking = false
                }
        )
        .t4OnChange(of: isTouching) { was, now in
            guard was, !now else { return }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(50))
                if !isTouching {
                    pressed = false
                    tracking = false
                }
            }
        }
        .accessibilityElement()
        .accessibilityLabel(L("空格", "Space"))
        .accessibilityHint(L("左右拖动可以移动光标", "Drag sideways to move the cursor"))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { model.insert(" ") }
    }
}
