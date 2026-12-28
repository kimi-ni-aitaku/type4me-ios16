import SwiftUI
import UIKit

/// Native-harmonized Zen Acoustic keyboard palette (Typeless-grade restraint).
/// Root backdrop is strictly `Color.clear` so iOS 16's native keyboard plate
/// blends seamlessly into the bottom Globe bar with zero color seam.
struct KBPalette {
    let isDark: Bool

    var key: Color { isDark ? Color.white.opacity(0.22) : Color.white.opacity(0.94) }
    var menuSurface: Color { isDark ? Color(hex: 0x2C2C2E) : Color(hex: 0xFFFFFF) }
    var functionKey: Color { isDark ? Color.white.opacity(0.11) : Color.black.opacity(0.08) }
    var ghostCircle: Color { isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.06) }
    var ink: Color { isDark ? Color(hex: 0xF5F5F7) : Color(hex: 0x111214) }
    var secondary: Color { isDark ? Color.white.opacity(0.62) : Color.black.opacity(0.50) }
    var hairline: Color { isDark ? Color.white.opacity(0.12) : Color.black.opacity(0.07) }
    var hairlineStrong: Color { isDark ? Color.white.opacity(0.20) : Color.black.opacity(0.13) }
    var keyShadow: Color { isDark ? Color.black.opacity(0.36) : Color.black.opacity(0.14) }

    /// Signature Typeless matte-black orb (light) / elevated obsidian orb (dark).
    var orbFill: Color { isDark ? Color(hex: 0x222226) : Color(hex: 0x111214) }
    var orbRing: Color { isDark ? Color.white.opacity(0.18) : Color.black.opacity(0.09) }
    var orbIcon: Color { .white }

    var pillFill: Color { isDark ? Color(hex: 0xF5F5F7) : Color(hex: 0x111214) }
    var pillForeground: Color { isDark ? Color(hex: 0x111214) : Color(hex: 0xFFFFFF) }
    var lockTint: Color { isDark ? Color(hex: 0x34D399) : Color(hex: 0x16A34A) }
    var cancelTint: Color { isDark ? Color(hex: 0xF87171) : Color(hex: 0xDC2626) }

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
        ZStack {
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

            if model.showsTranslatePicker && model.phase == .idle {
                TranslateLanguageOverlay(model: model, palette: palette)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
        }
        .animation(.spring(response: 0.24, dampingFraction: 0.86), value: model.showsTranslatePicker)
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
                    ZStack {
                        Image("MarkGlyph")
                            .resizable()
                            .renderingMode(.template)
                            .foregroundStyle(palette.ink)
                        Image("MarkDot")
                            .resizable()
                    }
                    .frame(width: 21, height: 21)
                    .frame(width: 38, height: 38)
                    .background(palette.ghostCircle, in: Circle())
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
            if model.liveText.isEmpty && model.mode.kind == .agentMode {
                return .recording(text: L("描述要写的内容…", "Describe what to write…"), locked: locked)
            }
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

    // MARK: - Centered Zen Acoustic Stage

    private var micStage: some View {
        VStack(spacing: model.isCompactHeight ? 4 : 6) {
            HStack(alignment: .center) {
                leadingSideControl
                Spacer()
                ZenAcousticMicButton(model: model, palette: palette)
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
            return L("再次点击以完成", "Tap again to finish")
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
                case .none:
                    return model.mode.kind == .translation
                        ? L("按住口述 · 再点「翻译」切语种", "Hold to translate · Tap mode to switch language")
                        : L("按住说话 · 轻点锁定", "Hold to talk · Tap to lock")
                }
            case .checking: return L("正在连接 Type4Me…", "Connecting to Type4Me…")
            case .needsApp: return L("点一下开启后台语音会话", "Tap to arm Type4Me")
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
                .font(.system(size: 16, weight: .semibold))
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

// MARK: - Typeless-Grade Matte-Black Zen Circular Mic Button

private struct ZenAcousticMicButton: View {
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

    private var baseDiameter: CGFloat { model.isCompactHeight ? 66 : 86 }
    private var diameter: CGFloat { isRecording ? baseDiameter + 6 : baseDiameter }

    private var isRecording: Bool {
        if case .recording = model.phase { return true }
        return false
    }

    private var isProcessing: Bool { model.phase == .processing }
    private var isNeedsApp: Bool { model.phase == .idle && model.liveness == .needsApp }

    private var fillColor: Color {
        if model.holdZone == .cancel { return palette.cancelTint }
        if isNeedsApp { return palette.ghostCircle }
        return palette.orbFill
    }

    var body: some View {
        ZStack {
            // Soft outer halo ring (always calm matte grey/translucent like Typeless)
            if (isRecording || isProcessing) && !reduceMotion {
                CalmAcousticHalo(
                    meter: model.meter,
                    color: model.holdZone == .cancel ? palette.cancelTint : palette.orbRing,
                    processing: isProcessing,
                    baseDiameter: diameter
                )
            } else if !isNeedsApp {
                Circle()
                    .stroke(palette.orbRing, lineWidth: 5)
                    .frame(width: diameter + 6, height: diameter + 6)
            }

            Circle()
                .fill(fillColor)
                .frame(width: diameter, height: diameter)
                .overlay(
                    Circle().strokeBorder(
                        isNeedsApp ? palette.hairlineStrong : Color.white.opacity(palette.isDark ? 0.16 : 0.06),
                        lineWidth: isNeedsApp ? 1.25 : 0.75
                    )
                )
                .shadow(color: Color.black.opacity(palette.isDark ? 0.35 : 0.18), radius: 12, y: 4)

            if isRecording || isProcessing {
                InkWaveVisualizer(
                    meter: model.meter,
                    active: true,
                    processing: isProcessing,
                    color: palette.orbIcon,
                    barCount: 7,
                    maxHeight: 26
                )
            } else {
                Image(systemName: isNeedsApp ? "mic" : (model.isCorrecting ? "pencil" : "mic.fill"))
                    .font(.system(size: model.isCompactHeight ? 23 : 29, weight: .medium))
                    .foregroundStyle(isNeedsApp ? palette.ink : palette.orbIcon)
                    .t4SymbolReplace()
            }
        }
        .frame(width: baseDiameter + 24, height: baseDiameter + 18)
        .scaleEffect(pressed ? 0.95 : 1)
        .offset(x: dragX)
        .animation(.spring(response: 0.26, dampingFraction: 0.80), value: isRecording)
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

private struct CalmAcousticHalo: View {
    let meter: AudioLevelMeter
    let color: Color
    let processing: Bool
    let baseDiameter: CGFloat

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let level = processing ? CGFloat(0.22 + 0.14 * sin(t * 3.6)) : CGFloat(meter.current)
            let ringSize = baseDiameter + 12 + level * 18
            Circle()
                .fill(color)
                .frame(width: ringSize, height: ringSize)
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Typeless-Inspired Quick Translation Target Selector

private struct TranslateLanguageOverlay: View {
    @ObservedObject var model: KeyboardModel
    let palette: KBPalette

    private let quickLanguages: [TranslationLanguage] = [
        .english, .simplifiedChinese, .japanese, .korean, .french, .german
    ]

    var body: some View {
        VStack(spacing: 14) {
            Text(L("选择翻译目标语言", "Translate Into"))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(palette.secondary)

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                ForEach(quickLanguages) { lang in
                    let selected = model.translationTarget == lang
                    Button {
                        model.setTranslationLanguage(lang)
                    } label: {
                        Text(lang.displayName)
                            .font(.system(size: 14, weight: selected ? .semibold : .medium))
                            .foregroundStyle(selected ? palette.pillForeground : palette.ink)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .background(selected ? palette.pillFill : palette.key, in: Capsule())
                    }
                    .buttonStyle(KeyPressStyle(feedback: .modifier))
                }
            }
            .padding(.horizontal, 16)

            Button {
                model.showsTranslatePicker = false
            } label: {
                Text(L("取消", "Cancel"))
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(palette.secondary)
                    .padding(.horizontal, 28)
                    .frame(height: 36)
                    .background(palette.ghostCircle, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.ultraThinMaterial)
    }
}

// MARK: - Top Bar & Side Controls

private struct ModeStrip: View {
    @ObservedObject var model: KeyboardModel
    let palette: KBPalette

    var body: some View {
        let modes = DictationMode.keyboardOrder
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(modes) { mode in
                        let selected = mode == model.mode
                        let available = model.isAvailable(mode)
                        Button {
                            model.select(mode, haptic: true)
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                                proxy.scrollTo(mode, anchor: .center)
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Text(mode.title)
                                    .font(.system(size: 13.5, weight: selected && available ? .semibold : .medium))
                                    .lineLimit(1)
                                if selected && mode.kind == .translation {
                                    Image(systemName: "chevron.down")
                                        .font(.system(size: 9.5, weight: .bold))
                                }
                            }
                            .foregroundStyle(available ? (selected ? palette.ink : palette.secondary) : palette.secondary.opacity(0.36))
                            .padding(.horizontal, 12)
                            .frame(height: 32)
                            .background(selected && available ? palette.ghostCircle : Color.clear, in: Capsule())
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .id(mode)
                    }
                }
                .padding(.horizontal, 12)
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
            .frame(width: 56, height: 52)
            .background(filled ? (activeTint ?? palette.pillFill) : palette.ghostCircle, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .scaleEffect(1 + pull * 0.10)
        }
        .buttonStyle(KeyPressStyle(feedback: .modifier))
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.32)
        .accessibilityLabel(title)
    }
}

private struct DeleteSideKey: View {
    @ObservedObject var model: KeyboardModel
    let palette: KBPalette
    let enabled: Bool
    @State private var armedClear = false

    var body: some View {
        VStack(spacing: 3) {
            Image(systemName: armedClear ? "xmark" : "delete.left")
                .font(.system(size: 17, weight: .semibold))
            Text(armedClear ? L("清空", "Clear") : L("删除", "Delete"))
                .font(.system(size: 10.5, weight: .medium))
        }
        .foregroundStyle(armedClear ? .white : palette.ink)
        .frame(width: 56, height: 52)
        .background(armedClear ? palette.cancelTint : palette.ghostCircle, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .opacity(enabled ? 1 : 0.32)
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
            .shadow(color: palette.keyShadow, radius: 0, y: 1)
        }
        .buttonStyle(KeyPressStyle(feedback: function ? .modifier : .character))
    }
}
