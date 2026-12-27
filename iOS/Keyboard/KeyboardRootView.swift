import SwiftUI
import UIKit

/// Resolved Editorial Ink palette honoring both system colorScheme and the
/// host text field's `UITextInputTraits.keyboardAppearance`.
struct KBPalette {
    let isDark: Bool

    var backdrop: Color { isDark ? Color(hex: 0x161513) : Color(hex: 0xF4F1EA) }
    var key: Color { isDark ? Color(hex: 0x282622) : Color(hex: 0xFDFBF7) }
    var functionKey: Color { isDark ? Color(hex: 0x1F1E1B) : Color(hex: 0xEAE5DB) }
    var ghostCircle: Color { isDark ? Color(hex: 0x22201C) : Color(hex: 0xFAF8F4) }
    var ink: Color { isDark ? Color(hex: 0xF2EFE9) : Color(hex: 0x161513) }
    var secondary: Color { isDark ? Color(hex: 0x9E988E) : Color(hex: 0x6E6A62) }
    var hairline: Color { isDark ? Color(hex: 0x32302B) : Color(hex: 0xE2DDD2) }
    var hairlineStrong: Color { isDark ? Color(hex: 0x45423B) : Color(hex: 0xD3CCC0) }
    var keyShadow: Color { isDark ? Color.black.opacity(0.45) : Color(hex: 0x161513, alpha: 0.08) }
    var pillFill: Color { isDark ? Color(hex: 0xF2EFE9) : Color(hex: 0x161513) }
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
                    .frame(height: model.isCompactHeight ? 42 : 48)
                    .overlay(alignment: .bottom) { Hairline(color: palette.hairline) }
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
        .background(palette.backdrop)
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
                .background(palette.key, in: Capsule())
                .overlay(Capsule().strokeBorder(palette.hairline, lineWidth: 0.75))
                .transition(.opacity)
        } else if model.correction == .none, let text = model.clipboardSuggestion {
            clipboardBar(text)
                .transition(.opacity)
        } else {
            HStack(spacing: 6) {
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
                        .frame(width: 36, height: 36)
                        .background(palette.ghostCircle, in: Circle())
                        .overlay(Circle().strokeBorder(palette.hairline, lineWidth: 0.75))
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

    // MARK: - Mic Stage

    private var micStage: some View {
        VStack(spacing: model.isCompactHeight ? 4 : 8) {
            HStack(spacing: 14) {
                leadingSideControl
                EditorialMicPill(model: model, palette: palette)
                trailingSideControl
            }
            .padding(.horizontal, 16)

            Text(micCaption)
                .font(.system(size: 11.5, weight: model.holdZone == .none ? .regular : .semibold))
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
            SideActionCircle(
                systemImage: "xmark",
                label: L("取消", "Cancel"),
                activeTint: palette.cancelTint,
                pull: max(0, -model.holdPull),
                armed: model.holdZone == .cancel,
                palette: palette
            ) { model.cancelFromKey() }
        } else if model.canRedo {
            SideActionCircle(
                systemImage: "arrow.uturn.forward",
                label: L("重做", "Redo"),
                enabled: model.phase == .idle,
                palette: palette
            ) { model.redoUndoneInsertion() }
        } else {
            SideActionCircle(
                systemImage: "arrow.uturn.backward",
                label: L("撤销", "Undo"),
                enabled: model.canUndo && model.phase == .idle,
                palette: palette
            ) { model.undoLastInsertion() }
        }
    }

    @ViewBuilder
    private var trailingSideControl: some View {
        switch model.phase {
        case .recording(locked: false):
            SideActionCircle(
                systemImage: "lock.fill",
                label: L("锁定", "Lock"),
                activeTint: palette.lockTint,
                pull: max(0, model.holdPull),
                armed: model.holdZone == .lock,
                palette: palette
            ) { model.lockFromKey() }
        case .recording(locked: true):
            SideActionCircle(
                systemImage: "checkmark",
                label: L("完成", "Done"),
                activeTint: palette.lockTint,
                armed: true,
                palette: palette
            ) { model.finishFromKey() }
        default:
            DeleteSideCircle(model: model, palette: palette, enabled: model.phase == .idle)
        }
    }

    private var micCaption: String {
        switch model.phase {
        case .recording(locked: true):
            return L("已锁定 · 点胶囊或右侧完成", "Locked · Tap capsule or Done")
        case .recording:
            switch model.holdZone {
            case .cancel: return L("松手取消", "Release to cancel")
            case .lock: return L("松手锁定", "Release to lock")
            case .none:
                return model.isCorrecting
                    ? L("← 取消 · 松手纠正 · 锁定 →", "← Cancel · Release to correct · Lock →")
                    : L("← 取消 · 松手出字 · 锁定 →", "← Cancel · Release · Lock →")
            }
        case .processing:
            return model.liveText.isEmpty ? " " : model.processingLabel
        case .idle:
            switch model.liveness {
            case .ready:
                switch model.correction {
                case .armed: return L("按住说出正确内容", "Hold and speak the correction")
                case .corrected: return L("还不对？按住再说一次", "Hold again to retry")
                case .none: return L("按住口述 · 轻点锁定", "Hold to dictate · Tap to lock")
                }
            case .checking: return L("正在连接 Type4Me…", "Connecting to Type4Me…")
            case .needsApp: return L("点一下开启后台待命会话", "Tap to arm Type4Me session")
            }
        }
    }

    // MARK: - Bottom Key Row

    private var bottomRow: some View {
        HStack(spacing: 6) {
            if model.needsGlobeKey {
                KeyCap(systemImage: "globe", function: true, width: 42, palette: palette) {
                    model.nextKeyboard()
                }
            }
            PunctuationKey(model: model, palette: palette)
            SpaceKey(model: model, palette: palette)
            KeyCap(title: model.returnKeyTitle, function: true, width: 68, palette: palette) {
                model.returnKey()
            }
        }
        .frame(height: model.isCompactHeight ? 36 : 42)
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

// MARK: - Editorial Keyboard Components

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
                .padding(.horizontal, 8)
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
        .background(palette.key, in: Capsule())
        .overlay(Capsule().strokeBorder(palette.hairlineStrong, lineWidth: 0.75))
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

/// Editorial Ink Signature Mic Capsule with `@GestureState` touch safety.
private struct EditorialMicPill: View {
    @ObservedObject var model: KeyboardModel
    let palette: KBPalette

    @GestureState private var isTouching = false
    @State private var pressed = false
    @State private var pressStartedAt: Date?
    @State private var dragX: CGFloat = 0

    private static let slideThreshold: CGFloat = 62
    private static let maxShift: CGFloat = 14
    private static let tapLockWindow: TimeInterval = 0.28

    private var isRecording: Bool {
        if case .recording = model.phase { return true }
        return false
    }

    private var isProcessing: Bool { model.phase == .processing }
    private var isNeedsApp: Bool { model.phase == .idle && model.liveness == .needsApp }

    private var fillColor: Color {
        if isRecording { return palette.cancelTint }
        if isNeedsApp { return palette.ghostCircle }
        return palette.pillFill
    }

    private var fgColor: Color {
        if isRecording { return .white }
        if isNeedsApp { return palette.ink }
        return palette.pillForeground
    }

    private var pillText: String {
        switch model.phase {
        case .recording(locked: true): return L("点此完成", "Tap to finish")
        case .recording: return L("松手出字", "Release")
        case .processing: return model.processingLabel
        case .idle:
            if model.liveness == .needsApp { return L("开启会话", "Arm Session") }
            if model.liveness == .checking { return L("连接中…", "Connecting") }
            return model.isCorrecting ? L("按住纠正", "Hold to Fix") : L("按住口述", "Hold to Talk")
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            if isRecording || isProcessing {
                InkWaveVisualizer(
                    meter: model.meter,
                    active: true,
                    processing: isProcessing,
                    color: fgColor,
                    barCount: 5,
                    maxHeight: 17
                )
            } else {
                Image(systemName: isNeedsApp ? "mic" : (model.isCorrecting ? "pencil" : "waveform"))
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(fgColor)
                    .t4SymbolReplace()
            }
            Text(pillText)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(fgColor)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .frame(height: model.isCompactHeight ? 44 : 54)
        .background(fillColor, in: Capsule())
        .overlay(
            Capsule().strokeBorder(isNeedsApp ? palette.hairlineStrong : .clear, lineWidth: 1)
        )
        .shadow(
            color: (isRecording ? palette.cancelTint : Color.black).opacity(isRecording ? 0.30 : 0.14),
            radius: isRecording ? 12 : 8,
            y: 3
        )
        .scaleEffect(pressed ? 0.97 : 1)
        .offset(x: dragX)
        .animation(.spring(response: 0.24, dampingFraction: 0.82), value: isRecording)
        .animation(.spring(response: 0.22, dampingFraction: 0.85), value: dragX)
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
            if was, !now { finishGesture(cancelledBySystem: true) }
        }
        .accessibilityElement()
        .accessibilityLabel(pillText)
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

private struct SideActionCircle: View {
    let systemImage: String
    let label: String
    var activeTint: Color? = nil
    var pull: CGFloat = 0
    var armed: Bool = false
    var enabled: Bool = true
    let palette: KBPalette
    let action: () -> Void

    var body: some View {
        let filled = armed && activeTint != nil
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(filled ? .white : (activeTint ?? palette.ink))
                .frame(width: 46, height: 46)
                .background(filled ? (activeTint ?? palette.pillFill) : palette.ghostCircle, in: Circle())
                .overlay(Circle().strokeBorder(filled ? .clear : palette.hairlineStrong, lineWidth: 0.75))
                .scaleEffect(1 + pull * 0.12)
        }
        .buttonStyle(KeyPressStyle(feedback: .modifier))
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
        .accessibilityLabel(label)
    }
}

private struct DeleteSideCircle: View {
    @ObservedObject var model: KeyboardModel
    let palette: KBPalette
    let enabled: Bool
    @State private var armedClear = false

    var body: some View {
        Image(systemName: armedClear ? "xmark" : "delete.left")
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(armedClear ? .white : palette.ink)
            .frame(width: 46, height: 46)
            .background(armedClear ? palette.cancelTint : palette.ghostCircle, in: Circle())
            .overlay(Circle().strokeBorder(armedClear ? .clear : palette.hairlineStrong, lineWidth: 0.75))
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
                .frame(width: 36, height: 36)
                .background(palette.ghostCircle, in: Circle())
                .overlay(Circle().strokeBorder(palette.hairline, lineWidth: 0.75))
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
                    Text(title).font(.system(size: 14, weight: .medium))
                }
            }
            .foregroundStyle(palette.ink)
            .frame(width: width)
            .frame(maxHeight: .infinity)
            .background(function ? palette.functionKey : palette.key, in: shape)
            .overlay(shape.strokeBorder(palette.hairline, lineWidth: 0.75))
            .shadow(color: palette.keyShadow, radius: 0, y: 1)
        }
        .buttonStyle(KeyPressStyle(feedback: function ? .modifier : .character))
    }
}
