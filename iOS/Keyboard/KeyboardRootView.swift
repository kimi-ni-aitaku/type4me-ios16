import SwiftUI
import UIKit

/// Native-harmonized Acoustic Palette blending Typeless restraint with
/// WeChat Keyboard × NetEase Bage fluid arc-stage ergonomics.
/// Root backdrop is strictly `Color.clear` so iOS 16's native keyboard plate
/// blends seamlessly into the bottom Globe bar with zero color seam.
struct KBPalette {
    let isDark: Bool

    var key: Color { isDark ? Color.white.opacity(0.22) : Color.white.opacity(0.95) }
    var menuSurface: Color { isDark ? Color(hex: 0x2C2C2E) : Color(hex: 0xFFFFFF) }
    var functionKey: Color { isDark ? Color.white.opacity(0.11) : Color.black.opacity(0.08) }
    var ghostCircle: Color { isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.06) }
    var ink: Color { isDark ? Color(hex: 0xF5F5F7) : Color(hex: 0x111214) }
    var secondary: Color { isDark ? Color.white.opacity(0.62) : Color.black.opacity(0.50) }
    var hairline: Color { isDark ? Color.white.opacity(0.12) : Color.black.opacity(0.07) }
    var hairlineStrong: Color { isDark ? Color.white.opacity(0.20) : Color.black.opacity(0.13) }
    var keyShadow: Color { isDark ? Color.black.opacity(0.36) : Color.black.opacity(0.14) }

    /// Matte-black Zen Acoustic idle circle (light) / elevated obsidian circle (dark).
    var orbFill: Color { isDark ? Color(hex: 0x222226) : Color(hex: 0x111214) }
    var orbRing: Color { isDark ? Color.white.opacity(0.18) : Color.black.opacity(0.09) }
    var orbIcon: Color { .white }

    /// Bottom curved acoustic dome surface (matching WeChat Keyboard's soft rising horizon).
    var domeFill: Color { isDark ? Color(hex: 0x232428) : Color.white.opacity(0.96) }
    var domeRim: Color { isDark ? Color.white.opacity(0.14) : Color.white }
    var domeWave: Color { isDark ? Color(hex: 0xF5F5F7) : Color(hex: 0x111214) }

    /// Tilted ergonomic wing pills (`取消` / `锁定`).
    var wingFill: Color { isDark ? Color(hex: 0x2C2D32).opacity(0.94) : Color.white.opacity(0.94) }

    var pillFill: Color { isDark ? Color(hex: 0xF5F5F7) : Color(hex: 0x111214) }
    var pillForeground: Color { isDark ? Color(hex: 0x111214) : Color(hex: 0xFFFFFF) }
    var lockTint: Color { isDark ? Color(hex: 0x34D399) : Color(hex: 0x16A34A) }
    var cancelTint: Color { isDark ? Color(hex: 0xF87171) : Color(hex: 0xDC2626) }

    /// Subtle ambient stage glow colors.
    var warmAura: Color { isDark ? Color(hex: 0x6366F1).opacity(0.22) : Color(hex: 0xF5D08A).opacity(0.38) }
    var auroraJade: Color { isDark ? Color(hex: 0x2DD4BF).opacity(0.24) : Color(hex: 0x5EEAD4).opacity(0.34) }
    var auroraCyan: Color { isDark ? Color(hex: 0x38BDF8).opacity(0.18) : Color(hex: 0x7DD3FC).opacity(0.26) }
    var cancelAura: Color { isDark ? Color(hex: 0xF87171).opacity(0.26) : Color(hex: 0xFCA5A5).opacity(0.36) }
    var lockAura: Color { isDark ? Color(hex: 0x34D399).opacity(0.26) : Color(hex: 0x6EE7B7).opacity(0.36) }

    init(scheme: ColorScheme, appearance: UIKeyboardAppearance) {
        switch appearance {
        case .dark: isDark = true
        case .light: isDark = false
        default: isDark = (scheme == .dark)
        }
    }
}

/// Soft horizon dome shape rising smoothly from the bottom edge of the keyboard.
private struct AcousticDomeShape: Shape {
    var archHeight: CGFloat = 34

    func path(in rect: CGRect) -> Path {
        var p = Path()
        let curveY = min(archHeight, rect.height * 0.42)
        p.move(to: CGPoint(x: rect.minX - 18, y: rect.maxY + 8))
        p.addLine(to: CGPoint(x: rect.minX - 18, y: rect.minY + curveY))
        p.addQuadCurve(
            to: CGPoint(x: rect.maxX + 18, y: rect.minY + curveY),
            control: CGPoint(x: rect.midX, y: rect.minY - curveY * 0.55)
        )
        p.addLine(to: CGPoint(x: rect.maxX + 18, y: rect.maxY + 8))
        p.closeSubpath()
        return p
    }
}

struct KeyboardRootView: View {
    @ObservedObject var model: KeyboardModel
    @Environment(\.colorScheme) private var colorScheme

    private var palette: KBPalette {
        KBPalette(scheme: colorScheme, appearance: model.keyboardAppearance)
    }

    private var isIdle: Bool { model.phase == .idle }

    var body: some View {
        ZStack {
            // 1. Ambient aurora / champagne radial glow during active speech & processing
            if !isIdle && model.hasFullAccess {
                StageAmbientAura(model: model, palette: palette)
                    .transition(.opacity)
            }

            if model.hasFullAccess {
                // 2. Idle keyboard layout (fades out cleanly while recording; stays mounted so layout never jumps)
                VStack(spacing: 0) {
                    idleTopBar
                        .frame(height: model.isCompactHeight ? 42 : 48)
                    idleSideControlsStage
                        .frame(maxHeight: .infinity)
                    bottomRow
                        .padding(.horizontal, 10)
                        .padding(.bottom, 6)
                }
                .opacity(isIdle ? 1 : 0)
                .allowsHitTesting(isIdle)

                // 3. Active WeChat × Bage Arc Recording / Locked / Processing Stage
                if !isIdle {
                    ActiveAcousticStage(model: model, palette: palette)
                        .transition(.opacity)
                }

                // 4. Persistent gesture-owning mic button (NEVER unmounted across .idle -> .recording
                //    so continuous press-hold-slide-release NEVER breaks on iOS 16!)
                PersistentMicGestureHost(model: model, palette: palette)
            } else {
                VStack(spacing: 0) {
                    fullAccessNotice.frame(maxHeight: .infinity)
                    bottomRow
                        .padding(.horizontal, 10)
                        .padding(.bottom, 6)
                }
            }

            // 5. Inline Quick-Translate Language Overlay
            if model.showsTranslatePicker && isIdle {
                TranslateLanguageOverlay(model: model, palette: palette)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
        }
        .animation(.easeOut(duration: 0.18), value: model.phase)
        .animation(.spring(response: 0.24, dampingFraction: 0.86), value: model.showsTranslatePicker)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.clear)
        .id(model.language)
    }

    // MARK: - Idle Top Bar

    @ViewBuilder
    private var idleTopBar: some View {
        if let notice = model.notice {
            switch notice.kind {
            case .success:
                RecordingCaption(phase: .done(message: notice.text), meter: model.meter, inkColor: palette.ink, secondaryColor: palette.secondary)
            case .error:
                RecordingCaption(phase: .error(message: notice.text), meter: model.meter, inkColor: palette.ink, secondaryColor: palette.secondary)
            case .info:
                Text(notice.text)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(palette.ink)
                    .padding(.horizontal, 14)
                    .frame(height: 30)
                    .background(palette.ghostCircle, in: Capsule())
            }
        } else if model.correction == .none, let text = model.clipboardSuggestion {
            clipboardBar(text)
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

    // MARK: - Idle Flanking Side Controls + Caption

    private var idleSideControlsStage: some View {
        let orbHeight: CGFloat = model.isCompactHeight ? 66 : 84
        return VStack(spacing: model.isCompactHeight ? 4 : 6) {
            HStack(alignment: .center) {
                if model.canRedo {
                    SideActionKey(
                        systemImage: "arrow.uturn.forward",
                        title: L("重做", "Redo"),
                        enabled: isIdle,
                        palette: palette
                    ) { model.redoUndoneInsertion() }
                } else {
                    SideActionKey(
                        systemImage: "arrow.uturn.backward",
                        title: L("撤销", "Undo"),
                        enabled: model.canUndo && isIdle,
                        palette: palette
                    ) { model.undoLastInsertion() }
                }

                Spacer()
                Color.clear.frame(width: orbHeight + 16, height: orbHeight + 8)
                Spacer()

                DeleteSideKey(model: model, palette: palette, enabled: isIdle)
            }
            .padding(.horizontal, 22)

            Text(idleCaption)
                .font(.system(size: 12, weight: .regular))
                .foregroundStyle(palette.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
    }

    private var idleCaption: String {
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

// MARK: - Ambient Radial Glow (WeChat Keyboard Aurora / Warm Champagne)

private struct StageAmbientAura: View {
    @ObservedObject var model: KeyboardModel
    let palette: KBPalette

    private var primaryGlow: Color {
        switch model.phase {
        case .recording(locked: false):
            switch model.holdZone {
            case .cancel: return palette.cancelAura
            case .lock: return palette.lockAura
            case .none: return palette.warmAura
            }
        case .recording(locked: true), .processing:
            return palette.auroraJade
        case .idle:
            return .clear
        }
    }

    private var secondaryGlow: Color {
        switch model.phase {
        case .recording(locked: true), .processing:
            return palette.auroraCyan
        default:
            return primaryGlow.opacity(0.45)
        }
    }

    var body: some View {
        ZStack {
            RadialGradient(
                colors: [primaryGlow, primaryGlow.opacity(0.35), .clear],
                center: UnitPoint(x: 0.42, y: 0.78),
                startRadius: 12,
                endRadius: 230
            )
            RadialGradient(
                colors: [secondaryGlow, .clear],
                center: UnitPoint(x: 0.72, y: 0.72),
                startRadius: 10,
                endRadius: 200
            )
        }
        .animation(.easeInOut(duration: 0.24), value: model.holdZone)
        .animation(.easeInOut(duration: 0.28), value: model.phase)
        .allowsHitTesting(false)
    }
}

// MARK: - Active Acoustic Stage (Hold Arc Wings + Locked Aurora Wave + Bottom Dome)

private struct ActiveAcousticStage: View {
    @ObservedObject var model: KeyboardModel
    let palette: KBPalette

    private var isHoldRecording: Bool { model.phase == .recording(locked: false) }
    private var isLockedRecording: Bool { model.phase == .recording(locked: true) }
    private var isProcessing: Bool { model.phase == .processing }

    private var captionPhase: RecordingCaptionPhase {
        switch model.phase {
        case .recording(let locked):
            if model.liveText.isEmpty && model.mode.kind == .agentMode {
                return .recording(text: L("描述要写的内容…", "Describe what to write…"), locked: locked)
            }
            return .recording(text: model.liveText, locked: locked)
        case .processing:
            return .processing(text: model.liveText, label: model.processingLabel)
        case .idle:
            return .recording(text: "", locked: false)
        }
    }

    private var domeCaption: String {
        if isProcessing {
            return model.liveText.isEmpty ? model.processingLabel : model.processingLabel
        }
        if isLockedRecording {
            return L("轻触结束", "Tap to finish")
        }
        switch model.holdZone {
        case .cancel: return L("松手取消", "Release to cancel")
        case .lock: return L("松手锁定", "Release to lock")
        case .none:
            return model.isCorrecting ? L("松手纠正", "Release to fix") : L("松手结束", "Release to finish")
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // 1. Generous top transcript band (68pt portrait / 52pt compact) — NEVER clips bottom line
            ZStack(alignment: .topLeading) {
                RecordingCaption(
                    phase: captionPhase,
                    meter: model.meter,
                    inkColor: palette.ink,
                    secondaryColor: palette.secondary
                )

                // Compact cancel button in top-left while locked hands-free
                if isLockedRecording {
                    Button { model.cancelFromKey() } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(palette.secondary)
                            .frame(width: 30, height: 30)
                            .background(palette.ghostCircle, in: Circle())
                    }
                    .buttonStyle(KeyPressStyle(feedback: .modifier))
                    .padding(.leading, 12)
                    .padding(.top, 8)
                    .accessibilityLabel(L("取消录音", "Cancel recording"))
                }
            }
            .frame(height: model.isCompactHeight ? 50 : 72)

            // 2. Mid stage: Hold -> Ergonomic Tilted Wing Pills (like WeChat 0_IMG_5274)
            //               Locked / Processing -> Luminous 13-Pill Aurora Wave (like WeChat 1_IMG_5273)
            ZStack {
                if isHoldRecording {
                    holdWingControls
                        .transition(.opacity.combined(with: .scale(scale: 0.94)))
                } else {
                    FluidAcousticWave(
                        meter: model.meter,
                        style: .auroraPills,
                        processing: isProcessing,
                        isDark: palette.isDark
                    )
                    .frame(height: 36)
                    .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // 3. Bottom Curved Acoustic Dome rising seamlessly from the bottom edge
            bottomDome
                .frame(height: model.isCompactHeight ? 72 : 96)
        }
        .animation(.spring(response: 0.28, dampingFraction: 0.84), value: model.phase)
    }

    private var holdWingControls: some View {
        let cancelPull = max(0, -model.holdPull)
        let lockPull = max(0, model.holdPull)
        let cancelArmed = model.holdZone == .cancel
        let lockArmed = model.holdZone == .lock

        return HStack(spacing: 24) {
            TiltedWingPill(
                title: L("取消", "Cancel"),
                symbol: "xmark",
                angle: -10,
                armed: cancelArmed,
                pull: cancelPull,
                activeTint: palette.cancelTint,
                palette: palette
            )
            TiltedWingPill(
                title: L("锁定", "Lock"),
                symbol: "lock.fill",
                angle: 10,
                armed: lockArmed,
                pull: lockPull,
                activeTint: palette.lockTint,
                palette: palette
            )
        }
        .padding(.horizontal, 12)
        .allowsHitTesting(false)
    }

    private var bottomDome: some View {
        let domeShape = AcousticDomeShape(archHeight: model.isCompactHeight ? 22 : 30)
        let domeTint: Color = {
            if isHoldRecording && model.holdZone == .cancel { return palette.cancelTint }
            return palette.domeFill
        }()
        let barColor: Color = {
            if isHoldRecording && model.holdZone == .cancel { return .white }
            return palette.domeWave
        }()

        return ZStack(alignment: .center) {
            domeShape
                .fill(domeTint)
                .overlay(domeShape.stroke(palette.domeRim, lineWidth: 0.75))
                .shadow(color: Color.black.opacity(palette.isDark ? 0.30 : 0.08), radius: 14, y: -3)

            VStack(spacing: model.isCompactHeight ? 3 : 6) {
                if isHoldRecording {
                    FluidAcousticWave(
                        meter: model.meter,
                        style: .domeBars,
                        processing: false,
                        tint: barColor,
                        isDark: palette.isDark
                    )
                    .frame(height: model.isCompactHeight ? 24 : 32)
                }

                Text(domeCaption)
                    .font(.system(size: isLockedRecording ? 15 : 12.5, weight: isLockedRecording ? .semibold : .medium))
                    .foregroundStyle(isHoldRecording && model.holdZone == .cancel ? Color.white.opacity(0.92) : palette.secondary)
                    .contentTransition(.opacity)
            }
            .padding(.top, model.isCompactHeight ? 6 : 12)
        }
        .contentShape(domeShape)
        .onTapGesture {
            if isLockedRecording {
                model.finishFromKey()
            }
        }
        .animation(.easeOut(duration: 0.16), value: model.holdZone)
    }
}

private struct TiltedWingPill: View {
    let title: String
    let symbol: String
    let angle: Double
    let armed: Bool
    let pull: CGFloat
    let activeTint: Color
    let palette: KBPalette

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 13.5, weight: .semibold))
            Text(title)
                .font(.system(size: 15, weight: .semibold))
        }
        .foregroundStyle(armed ? Color.white : palette.ink)
        .frame(maxWidth: .infinity)
        .frame(height: 50)
        .background(armed ? activeTint : palette.wingFill, in: Capsule())
        .shadow(color: Color.black.opacity(palette.isDark ? 0.25 : 0.07), radius: 10, y: 3)
        .scaleEffect(armed ? 1.07 : (1.0 + pull * 0.06))
        .rotationEffect(.degrees(angle))
        .animation(.spring(response: 0.22, dampingFraction: 0.78), value: armed)
    }
}

// MARK: - Persistent Gesture Host (Zero Interruption Across Idle <-> Hold-Recording)

private struct PersistentMicGestureHost: View {
    @ObservedObject var model: KeyboardModel
    let palette: KBPalette

    @GestureState private var isTouching = false
    @State private var pressed = false
    @State private var pressStartedAt: Date?

    private static let slideThreshold: CGFloat = 62
    private static let tapLockWindow: TimeInterval = 0.28

    private var isIdle: Bool { model.phase == .idle }
    private var isHoldRecording: Bool { model.phase == .recording(locked: false) }
    private var isNeedsApp: Bool { isIdle && model.liveness == .needsApp }
    private var baseDiameter: CGFloat { model.isCompactHeight ? 66 : 84 }

    var body: some View {
        // Mirrors `idleSideControlsStage` geometry exactly so the center circle aligns
        // pixel-for-pixel with Undo/Delete across all iPhone sizes & landscape mode,
        // while staying mounted across `.idle -> .recording(locked: false)` so drag never drops.
        VStack(spacing: 0) {
            Spacer().frame(height: model.isCompactHeight ? 42 : 48)
            VStack(spacing: model.isCompactHeight ? 4 : 6) {
                ZStack {
                    if isIdle {
                        ZStack {
                            if !isNeedsApp {
                                Circle()
                                    .stroke(palette.orbRing, lineWidth: 5)
                                    .frame(width: baseDiameter + 6, height: baseDiameter + 6)
                            }
                            Circle()
                                .fill(isNeedsApp ? palette.ghostCircle : palette.orbFill)
                                .frame(width: baseDiameter, height: baseDiameter)
                                .overlay(
                                    Circle().strokeBorder(
                                        isNeedsApp ? palette.hairlineStrong : Color.white.opacity(palette.isDark ? 0.16 : 0.06),
                                        lineWidth: isNeedsApp ? 1.25 : 0.75
                                    )
                                )
                                .shadow(color: Color.black.opacity(palette.isDark ? 0.35 : 0.16), radius: 12, y: 4)

                            Image(systemName: isNeedsApp ? "mic" : (model.isCorrecting ? "pencil" : "mic.fill"))
                                .font(.system(size: model.isCompactHeight ? 23 : 29, weight: .medium))
                                .foregroundStyle(isNeedsApp ? palette.ink : palette.orbIcon)
                                .t4SymbolReplace()
                        }
                        .scaleEffect(pressed ? 0.93 : 1)
                        .animation(.easeOut(duration: 0.11), value: pressed)
                        .transition(.scale(scale: 0.86).combined(with: .opacity))
                    } else {
                        Color.clear
                            .frame(width: baseDiameter + 16, height: baseDiameter + 8)
                    }
                }
                .frame(width: baseDiameter + 16, height: baseDiameter + 8)
                .contentShape(Circle())
                .allowsHitTesting(isIdle || isHoldRecording)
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
                            let zone: KeyboardModel.HoldZone = dx < -Self.slideThreshold ? .cancel : (dx > Self.slideThreshold ? .lock : .none)
                            if zone != model.holdZone {
                                KeyFeedback.playCrossing(entering: zone != .none)
                                model.holdZone = zone
                            }
                            let stepped = (clamped * 10).rounded() / 10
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

                Text(" ")
                    .font(.system(size: 12))
                    .opacity(0)
                    .allowsHitTesting(false)
            }
            .frame(maxHeight: .infinity)
            Spacer().frame(height: (model.isCompactHeight ? 36 : 43) + 6)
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
        model.holdZone = .none
        model.holdPull = 0
        if cancelledBySystem {
            model.micReleased(cancelled: true, locked: false)
        } else {
            model.micReleased(cancelled: zone == .cancel, locked: zone == .lock || quickTap)
        }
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
