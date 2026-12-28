import SwiftUI
import UIKit

/// Native-harmonized Editorial Ink keyboard palette.
/// Root backdrop stays `Color.clear` so iOS 16's native keyboard plate flows
/// seamlessly into the bottom Globe bar with zero color seam.
struct KBPalette {
    let isDark: Bool

    var key: Color { isDark ? Color.white.opacity(0.22) : Color.white.opacity(0.92) }
    var menuSurface: Color { isDark ? Color(hex: 0x2C2C2E) : Color(hex: 0xFFFFFF) }
    var functionKey: Color { isDark ? Color.white.opacity(0.11) : Color.black.opacity(0.08) }
    var ghostCircle: Color { isDark ? Color.white.opacity(0.10) : Color.white.opacity(0.65) }
    var ink: Color { isDark ? Color(hex: 0xF5F4F0) : Color(hex: 0x161513) }
    var secondary: Color { isDark ? Color.white.opacity(0.64) : Color.black.opacity(0.52) }
    var hairline: Color { isDark ? Color.white.opacity(0.12) : Color.black.opacity(0.08) }
    var hairlineStrong: Color { isDark ? Color.white.opacity(0.20) : Color.black.opacity(0.14) }
    var keyShadow: Color { isDark ? Color.black.opacity(0.38) : Color.black.opacity(0.14) }
    var pillFill: Color { isDark ? Color(hex: 0xF5F4F0) : Color(hex: 0x161513) }
    var pillForeground: Color { isDark ? Color(hex: 0x161513) : Color(hex: 0xFAF8F4) }
    var lockTint: Color { isDark ? Color(hex: 0x38B27B) : Color(hex: 0x1B6B4A) }
    var cancelTint: Color { isDark ? Color(hex: 0xE55D4B) : Color(hex: 0xC83E2B) }

    init(scheme: ColorScheme, appearance: UIKeyboardAppearance) {
        switch appearance {
        case .dark: isDark = true
        case .light: isDark = false
        default: isDark = (scheme == .dark)
        }
    }
}

struct KeyboardRootView: View {
    @ObservedObject var model: KeyboardModel
    @Environment(\.colorScheme) private var colorScheme

    private var palette: KBPalette {
        KBPalette(scheme: colorScheme, appearance: model.keyboardAppearance)
    }

    var body: some View {
        VStack(spacing: 0) {
            if model.hasFullAccess {
                topBar
                    .frame(height: captionPhase != nil ? (model.isCompactHeight ? 48 : 58) : (model.isCompactHeight ? 42 : 48))
                micStage
                    .frame(maxHeight: .infinity)
            } else {
                fullAccessNotice
                    .frame(maxHeight: .infinity)
            }

            bottomRow
                .padding(.horizontal, 10)
                .padding(.bottom, 6)
                .opacity(model.phase == .idle ? 1 : 0)
                .allowsHitTesting(model.phase == .idle)
                .animation(.easeInOut(duration: 0.18), value: model.phase == .idle)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.clear)
        .id(model.language)
    }

    // MARK: - Top Bar

    @ViewBuilder
    private var topBar: some View {
        if let captionPhase {
            RecordingCaption(
                phase: captionPhase,
                meter: model.meter,
                inkColor: palette.ink,
                secondaryColor: palette.secondary
            )
            .transition(.opacity)
        } else if let notice = model.notice, notice.kind == .info {
            Text(notice.text)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(palette.ink)
                .padding(.horizontal, 14)
                .frame(height: 30)
                .background(palette.ghostCircle, in: Capsule())
                .overlay(Capsule().strokeBorder(palette.hairline, lineWidth: 0.5))
                .transition(.opacity)
        } else if model.correction == .none, let text = model.clipboardSuggestion {
            clipboardBar(text)
                .transition(.opacity)
        } else {
            HStack(spacing: 4) {
                CircleIconButton(systemImage: "keyboard.chevron.compact.down", palette: palette, label: L("收起键盘", "Hide keyboard")) {
                    model.dismissKeyboard()
                }
                if model.correction == .none {
                    ModeStrip(model: model, palette: palette)
                } else {
                    CorrectionChip(model: model, palette: palette)
                }
                Button { model.openSettings() } label: {
                    Text("4!")
                        .font(Ink.serif(14, weight: .bold))
                        .foregroundStyle(palette.ink)
                        .frame(width: 38, height: 38)
                        .background(palette.ghostCircle, in: Circle())
                        .overlay(Circle().strokeBorder(palette.hairline, lineWidth: 0.5))
                }
                .buttonStyle(KeyPressStyle(feedback: .modifier))
                .accessibilityLabel(L("打开 Type4Me 设置", "Open Type4Me Settings"))
            }
            .padding(.horizontal, 10)
            .transition(.opacity)
        }
    }

    private func clipboardBar(_ text: String) -> some View {
        let preview = String(text.prefix(160)).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return HStack(spacing: 8) {
            Button { model.pasteClipboardSuggestion() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "doc.on.clipboard")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(palette.secondary)
                    Text(preview)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(palette.ink)
                        .lineLimit(1)
                    Text(L("粘贴", "Paste"))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(palette.pillForeground)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(palette.pillFill, in: Capsule())
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(KeyPressStyle(feedback: .character))

            CircleIconButton(systemImage: "xmark", palette: palette, label: L("忽略剪贴板", "Dismiss clipboard")) {
                model.dropClipboardSuggestion()
            }
        }
        .padding(.horizontal, 10)
    }

    private var captionPhase: RecordingCaptionPhase? {
        switch model.phase {
        case .recording(let locked):
            return .recording(text: model.liveText, locked: locked)
        case .processing:
            return .processing(text: model.liveText, label: model.processingLabel)
        case .idle:
            guard let notice = model.notice else { return nil }
            switch notice.kind {
            case .success: return .done(message: notice.text)
            case .error: return .error(message: notice.text)
            case .info: return nil
            }
        }
    }

    // MARK: - Centered Circular Mic Stage

    private var micStage: some View {
        VStack(spacing: model.isCompactHeight ? 4 : 6) {
            HStack(alignment: .center) {
                leadingSideControl
                Spacer()
                EditorialCircularMicButton(model: model, palette: palette)
                Spacer()
                trailingSideControl
            }
            .padding(.horizontal, 22)

            Text(micCaption)
                .font(.system(size: 12, weight: model.holdZone == .none ? .regular : .semibold))
                .foregroundStyle(model.holdZone == .cancel ? palette.cancelTint : palette.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .contentTransition(.opacity)
                .animation(.easeInOut(duration: 0.14), value: model.holdZone)
        }
    }

    @ViewBuilder
    private var leadingSideControl: some View {
        if case .recording = model.phase {
            SideActionKey(
                systemImage: "xmark",
                title: L("取消", "Cancel"),
                activeTint: palette.cancelTint,
                pull: max(0, -model.holdPull),
                armed: model.holdZone == .cancel,
                palette: palette
            ) { model.cancelFromKey() }
        } else if model.canRedo {
            SideActionKey(
                systemImage: "arrow.uturn.forward",
                title: L("重做", "Redo"),
                enabled: model.phase == .idle,
                palette: palette
            ) { model.redoUndoneInsertion() }
        } else {
            SideActionKey(
                systemImage: "arrow.uturn.backward",
                title: L("撤销", "Undo"),
                enabled: model.canUndo && model.phase == .idle,
                palette: palette
            ) { model.undoLastInsertion() }
        }
    }

    @ViewBuilder
    private var trailingSideControl: some View {
        switch model.phase {
        case .recording(locked: false):
            SideActionKey(
                systemImage: "lock.fill",
                title: L("锁定", "Lock"),
                activeTint: palette.lockTint,
                pull: max(0, model.holdPull),
                armed: model.holdZone == .lock,
                palette: palette
            ) { model.lockFromKey() }
        case .recording(locked: true):
            SideActionKey(
                systemImage: "checkmark",
                title: L("完成", "Done"),
                activeTint: palette.lockTint,
                armed: true,
                palette: palette
            ) { model.finishFromKey() }
        default:
            DeleteSideKey(model: model, palette: palette, enabled: model.phase == .idle)
        }
    }

    private var micCaption: String {
        switch model.phase {
        case .recording(locked: true):
            return L("已锁定 · 点圆钮或右侧完成", "Locked · Tap orb or Done")
        case .recording:
            switch model.holdZone {
            case .cancel: return L("松手取消", "Release to cancel")
            case .lock: return L("松手锁定", "Release to lock")
            case .none:
                return model.isCorrecting
                    ? L("← 取消 · 松手纠正 · 锁定 →", "← Cancel · Release to fix · Lock →")
                    : L("← 取消 · 松手出字 · 锁定 →", "← Cancel · Release · Lock →")
            }
        case .processing:
            return model.liveText.isEmpty ? " " : model.processingLabel
        case .idle:
            switch model.liveness {
            case .ready:
                switch model.correction {
                case .armed: return L("按住说出正确内容", "Hold and speak correction")
                case .corrected: return L("还不对？按住再说一次", "Hold again to retry")
                case .none: return L("按住说话 · 轻点锁定", "Hold to talk · Tap to lock")
                }
            case .checking: return L("正在连接 Type4Me…", "Connecting to Type4Me…")
            case .needsApp: return L("点一下打开 Type4Me 开启会话", "Tap to open Type4Me")
            }
        }
    }

    // MARK: - Bottom Key Row

    private var bottomRow: some View {
        HStack(spacing: 6) {
            if model.needsGlobeKey {
                KeyCap(systemImage: "globe", function: true, width: 44, palette: palette) {
                    model.nextKeyboard()
                }
            }
            PunctuationKey(model: model, palette: palette)
            SpaceKey(model: model, palette: palette)
            KeyCap(title: model.returnKeyTitle, function: true, width: 72, palette: palette) {
                model.returnKey()
            }
        }
        .frame(height: model.isCompactHeight ? 36 : 43)
    }

    private var fullAccessNotice: some View {
        VStack(spacing: 6) {
            Text(L("需要开启「允许完全访问」", "Enable “Allow Full Access”"))
                .font(Ink.serif(16, weight: .semibold))
                .foregroundStyle(palette.ink)
            Text(L(
                "设置 › 通用 › 键盘 › 键盘 › Type4Me › 允许完全访问\n仅用于与 Type4Me App 通信，绝不记录普通键入。",
                "Settings › General › Keyboard › Keyboards › Type4Me › Allow Full Access\nUsed solely to talk to the Type4Me app."
            ))
            .font(.system(size: 12.5))
            .foregroundStyle(palette.secondary)
            .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 24)
    }
}

// MARK: - Editorial Circular Mic Button & Components

/// Classic 82pt tactile circular mic button with live zero-Metal acoustic ripples
/// driven directly from `SharedTelemetryBus` (`mmap`) and race-free gesture handling.
private struct EditorialCircularMicButton: View {
    @ObservedObject var model: KeyboardModel
    let palette: KBPalette

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var isTouching = false
    @State private var pressed = false
    @State private var pressStartedAt: Date?
    @State private var dragX: CGFloat = 0

    private static let slideThreshold: CGFloat = 68
    private static let maxShift: CGFloat = 16
    private static let tapLockWindow: TimeInterval = 0.28

    private var diameter: CGFloat { model.isCompactHeight ? 62 : 80 }

    private var isRecording: Bool {
        if case .recording = model.phase { return true }
        return false
    }

    private var isLocked: Bool { model.phase == .recording(locked: true) }
    private var isProcessing: Bool { model.phase == .processing }
    private var isNeedsApp: Bool { model.phase == .idle && model.liveness == .needsApp }

    private var fillColor: Color {
        if isRecording { return palette.cancelTint }
        if isProcessing { return palette.pillFill }
        if isNeedsApp { return palette.ghostCircle }
        return palette.pillFill
    }

    private var iconColor: Color {
        if isRecording { return .white }
        if isNeedsApp { return palette.ink }
        return palette.pillForeground
    }

    var body: some View {
        ZStack {
            // Soft live acoustic ripple rings during recording / processing (zero Metal).
            if (isRecording || isProcessing) && !reduceMotion {
                AcousticRippleRings(
                    meter: model.meter,
                    color: isRecording ? palette.cancelTint : palette.ink,
                    processing: isProcessing,
                    baseDiameter: diameter
                )
            }

            Circle()
                .fill(fillColor)
                .frame(width: diameter, height: diameter)
                .overlay(
                    Circle().strokeBorder(
                        isNeedsApp ? palette.hairlineStrong : Color.white.opacity(isRecording ? 0.22 : 0.08),
                        lineWidth: isNeedsApp ? 1.25 : 0.75
                    )
                )
                .shadow(
                    color: (isRecording ? palette.cancelTint : Color.black).opacity(isRecording ? 0.34 : 0.16),
                    radius: isRecording ? 14 : 9,
                    y: 4
                )

            if isRecording {
                if isLocked {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color.white)
                        .frame(width: 22, height: 22)
                } else {
                    InkWaveVisualizer(
                        meter: model.meter,
                        active: true,
                        processing: false,
                        color: .white,
                        barCount: 5,
                        maxHeight: 24
                    )
                }
            } else if isProcessing {
                InkWaveVisualizer(
                    meter: model.meter,
                    active: true,
                    processing: true,
                    color: iconColor,
                    barCount: 3,
                    maxHeight: 18
                )
            } else {
                Image(systemName: isNeedsApp ? "mic" : (model.isCorrecting ? "pencil" : "mic.fill"))
                    .font(.system(size: model.isCompactHeight ? 22 : 28, weight: .medium))
                    .foregroundStyle(iconColor)
                    .t4SymbolReplace()
            }
        }
        .frame(width: diameter + 18, height: diameter + 12)
        .scaleEffect(pressed ? 0.94 : 1)
        .offset(x: dragX)
        .animation(.spring(response: 0.24, dampingFraction: 0.78), value: isRecording)
        .animation(.spring(response: 0.22, dampingFraction: 0.84), value: dragX)
        .animation(.easeOut(duration: 0.12), value: pressed)
        .contentShape(Circle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .updating($isTouching) { _, state, _ in state = true }
                .onChanged { value in
                    if !pressed {
                        pressed = true
                        pressStartedAt = Date()
                        KeyFeedback.prepareCrossing()
                        model.micPressed()
                    }
                    guard case .recording(locked: false) = model.phase else { return }
                    let dx = value.translation.width
                    let clamped = max(-1, min(1, dx / Self.slideThreshold))
                    dragX = clamped * Self.maxShift
                    let zone: KeyboardModel.HoldZone = dx < -Self.slideThreshold ? .cancel : (dx > Self.slideThreshold ? .lock : .none)
                    if zone != model.holdZone {
                        KeyFeedback.playCrossing(entering: zone != .none)
                        model.holdZone = zone
                    }
                    let stepped = (clamped * 8).rounded() / 8
                    if stepped != model.holdPull { model.holdPull = stepped }
                }
                .onEnded { _ in finishGesture(cancelledBySystem: false) }
        )
        .t4OnChange(of: isTouching) { was, now in
            guard was, !now else { return }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(50))
                if !isTouching, pressed { finishGesture(cancelledBySystem: true) }
            }
        }
        .accessibilityElement()
        .accessibilityLabel(L("语音输入", "Voice Dictation"))
        .accessibilityAddTraits(.isButton)
    }

    private func finishGesture(cancelledBySystem: Bool) {
        guard pressed else { return }
        let quickTap = pressStartedAt.map { Date().timeIntervalSince($0) < Self.tapLockWindow } ?? false
        let zone = model.holdZone
        pressed = false
        pressStartedAt = nil
        dragX = 0
        model.holdZone = .none
        model.holdPull = 0
        if cancelledBySystem {
            model.micReleased(cancelled: true, locked: false)
        } else {
            model.micReleased(cancelled: zone == .cancel, locked: zone == .lock || quickTap)
        }
    }
}

private struct AcousticRippleRings: View {
    let meter: AudioLevelMeter
    let color: Color
    let processing: Bool
    let baseDiameter: CGFloat

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let level = processing ? CGFloat(0.25 + 0.15 * sin(t * 3.8)) : CGFloat(meter.current)
            ZStack {
                Circle()
                    .fill(color.opacity(0.14 + Double(level) * 0.14))
                    .frame(width: baseDiameter + 14 + level * 18, height: baseDiameter + 14 + level * 18)
                Circle()
                    .stroke(color.opacity(0.22 + Double(level) * 0.18), lineWidth: 1)
                    .frame(width: baseDiameter + 24 + level * 26, height: baseDiameter + 24 + level * 26)
            }
        }
        .allowsHitTesting(false)
    }
}

private struct ModeStrip: View {
    @ObservedObject var model: KeyboardModel
    let palette: KBPalette

    var body: some View {
        let modes = DictationMode.keyboardOrder
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    ForEach(modes) { mode in
                        let selected = mode == model.mode
                        let available = model.isAvailable(mode)
                        Button {
                            if mode != model.mode { model.select(mode, haptic: true) }
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                                proxy.scrollTo(mode, anchor: .center)
                            }
                        } label: {
                            VStack(spacing: 3) {
                                Text(mode.title)
                                    .font(.system(size: 13.5, weight: selected && available ? .semibold : .regular))
                                    .foregroundStyle(available ? (selected ? palette.ink : palette.secondary) : palette.secondary.opacity(0.38))
                                    .lineLimit(1)
                                Rectangle()
                                    .fill(selected && available ? palette.cancelTint : .clear)
                                    .frame(height: 1.75)
                                    .cornerRadius(1)
                            }
                            .padding(.vertical, 6)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .id(mode)
                    }
                }
                .padding(.horizontal, 14)
            }
            .mask {
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .black, location: 0.08),
                        .init(color: .black, location: 0.92),
                        .init(color: .clear, location: 1),
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            }
            .onAppear { proxy.scrollTo(model.mode, anchor: .center) }
            .t4OnChange(of: model.mode) { _, mode in
                withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                    proxy.scrollTo(mode, anchor: .center)
                }
            }
        }
    }
}

private struct CorrectionChip: View {
    @ObservedObject var model: KeyboardModel
    let palette: KBPalette

    var body: some View {
        HStack(spacing: 8) {
            if case .corrected(let done) = model.correction, done.canRemember {
                Button { model.rememberCorrection() } label: {
                    Text(done.remembered ? L("已记住", "Saved") : L("记为热词", "Remember"))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(done.remembered ? palette.secondary : palette.pillForeground)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(done.remembered ? palette.functionKey : palette.pillFill, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(done.remembered)
            }
            Text(label)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(palette.ink)
                .lineLimit(1)
                .frame(maxWidth: .infinity)
            Button { model.exitCorrection() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(palette.secondary)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(palette.ghostCircle, in: Capsule())
        .overlay(Capsule().strokeBorder(palette.hairlineStrong, lineWidth: 0.5))
    }

    private var label: String {
        switch model.correction {
        case .armed(let req):
            let s = req.selected.count > 10 ? String(req.selected.prefix(10)) + "…" : req.selected
            return L("纠正「\(s)」", "Fix “\(s)”")
        case .corrected(let done):
            return done.count > 1 ? L("已改 \(done.count) 处", "Fixed \(done.count)") : L("已改「\(done.replacement)」", "→ “\(done.replacement)”")
        case .none:
            return ""
        }
    }
}

private struct SideActionKey: View {
    let systemImage: String
    let title: String
    var activeTint: Color? = nil
    var pull: CGFloat = 0
    var armed: Bool = false
    var enabled: Bool = true
    let palette: KBPalette
    let action: () -> Void

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 15, style: .continuous) }

    var body: some View {
        let filled = armed && activeTint != nil
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: systemImage)
                    .font(.system(size: 17, weight: .semibold))
                Text(title)
                    .font(.system(size: 10.5, weight: .medium))
            }
            .foregroundStyle(filled ? .white : (activeTint ?? palette.ink))
            .frame(width: 58, height: 52)
            .background(filled ? (activeTint ?? palette.pillFill) : palette.ghostCircle, in: shape)
            .overlay(shape.strokeBorder(filled ? .clear : palette.hairline, lineWidth: 0.5))
            .scaleEffect(1 + pull * 0.10)
        }
        .buttonStyle(KeyPressStyle(feedback: .modifier))
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
        .accessibilityLabel(title)
    }
}

private struct DeleteSideKey: View {
    @ObservedObject var model: KeyboardModel
    let palette: KBPalette
    let enabled: Bool
    @State private var armedClear = false

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 15, style: .continuous) }

    var body: some View {
        VStack(spacing: 3) {
            Image(systemName: armedClear ? "xmark" : "delete.left")
                .font(.system(size: 17, weight: .semibold))
            Text(armedClear ? L("清空", "Clear") : L("删除", "Delete"))
                .font(.system(size: 10.5, weight: .medium))
        }
        .foregroundStyle(armedClear ? .white : palette.ink)
        .frame(width: 58, height: 52)
        .background(armedClear ? palette.cancelTint : palette.ghostCircle, in: shape)
        .overlay(shape.strokeBorder(armedClear ? .clear : palette.hairline, lineWidth: 0.5))
        .opacity(enabled ? 1 : 0.35)
        .allowsHitTesting(enabled)
        .modifier(KeyRepeat(
            feedback: .delete,
            accelerates: true,
            enabled: enabled,
            swipeUp: .init(armed: $armedClear, action: { model.clearAll(afterDeleting: $0) }),
            action: { model.deleteBackward() }
        ))
        .accessibilityElement()
        .accessibilityLabel(L("删除", "Delete"))
        .accessibilityHint(L("上滑清空输入框", "Swipe up to clear field"))
        .accessibilityAddTraits(.isButton)
    }
}

private struct CircleIconButton: View {
    let systemImage: String
    let palette: KBPalette
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(palette.secondary)
                .frame(width: 38, height: 38)
                .background(palette.ghostCircle, in: Circle())
                .overlay(Circle().strokeBorder(palette.hairline, lineWidth: 0.5))
        }
        .buttonStyle(KeyPressStyle(feedback: .modifier))
        .accessibilityLabel(label)
    }
}

private struct KeyCap: View {
    var title: String? = nil
    var systemImage: String? = nil
    var function: Bool = false
    var width: CGFloat
    let palette: KBPalette
    let action: () -> Void

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: Ink.keyRadius, style: .continuous) }

    var body: some View {
        Button(action: action) {
            Group {
                if let systemImage {
                    Image(systemName: systemImage).font(.system(size: 16, weight: .medium))
                } else if let title {
                    Text(title).font(.system(size: 14.5, weight: .medium))
                }
            }
            .foregroundStyle(palette.ink)
            .frame(width: width)
            .frame(maxHeight: .infinity)
            .background(function ? palette.functionKey : palette.key, in: shape)
            .overlay(shape.strokeBorder(palette.hairline, lineWidth: 0.5))
            .shadow(color: palette.keyShadow, radius: 0, y: 1)
        }
        .buttonStyle(KeyPressStyle(feedback: function ? .modifier : .character))
    }
}
