import AVFoundation
import SwiftUI

/// Editorial Ink 3-step onboarding (fully scrollable on iPhone SE 375×667, with Back navigation).
struct OnboardingView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.scenePhase) private var scenePhase

    @State private var step: Step = .permissions
    @State private var micStatus = AVAudioSession.sharedInstance().recordPermission
    @State private var trialText = ""
    @FocusState private var trialFocused: Bool

    enum Step: Int, CaseIterable { case permissions, importConfig, tryIt }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            topProgress
                .padding(.horizontal, 20)
                .padding(.top, 16)
                .padding(.bottom, 12)
            Hairline()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    switch step {
                    case .permissions: permissionsStep
                    case .importConfig: importStep
                    case .tryIt: tryItStep
                    }
                }
                .padding(20)
            }
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.interactively)

            bottomCTA
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .background(Ink.paper)
                .overlay(alignment: .top) { Hairline() }
        }
        .background(Ink.paper.ignoresSafeArea())
        .animation(.easeInOut(duration: 0.2), value: step)
        .t4OnChange(of: model.configVersion) { _, _ in
            if step == .importConfig, model.hasConfig { step = .tryIt }
        }
        .t4OnChange(of: scenePhase) { _, phase in
            if phase == .active { micStatus = AVAudioSession.sharedInstance().recordPermission }
        }
    }

    private var topProgress: some View {
        HStack(spacing: 10) {
            if step != .permissions {
                Button {
                    if let prev = Step(rawValue: step.rawValue - 1) { step = prev }
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Ink.primary)
                        .frame(width: 30, height: 30)
                        .background(Ink.surface, in: Circle())
                        .overlay(Circle().strokeBorder(Ink.hairline, lineWidth: 0.75))
                }
                .buttonStyle(.plain)
            }
            HStack(spacing: 6) {
                ForEach(Step.allCases, id: \.rawValue) { item in
                    Capsule()
                        .fill(item.rawValue <= step.rawValue ? Ink.primary : Ink.hairlineStrong)
                        .frame(width: item == step ? 28 : 16, height: 4)
                }
            }
            Spacer()
            Text(L("第 \(step.rawValue + 1) / 3 步", "Step \(step.rawValue + 1) of 3"))
                .font(Ink.mono(11.5))
                .foregroundStyle(Ink.tertiary)
        }
    }

    // MARK: Step 1 · Permissions

    private var permissionsStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            stepHeader(
                L("启用键盘与麦克风", "Enable Keyboard & Mic"),
                L("键盘负责出字，Type4Me 后台负责录音与识别，两者需要配合使用。", "The keyboard inserts text while Type4Me runs speech recognition in the background.")
            )

            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    T4IconBadge(symbol: "keyboard", size: 34)
                    Text(L("Type4Me 键盘", "Type4Me Keyboard"))
                        .font(.system(size: 16, weight: .semibold))
                    Spacer()
                    if model.keyboardSeen {
                        T4Badge(text: L("已检测到", "Detected"), tint: Ink.forest, fill: Ink.forestSoft)
                    }
                }
                Text(L("1. 点下方按钮直达「键盘」列表 → 点「添加新键盘…」→ 选 Type4Me\n2. 再点进列表里的 Type4Me → 开启「允许完全访问」", "1. Tap below to open Keyboards → Add New Keyboard → Type4Me\n2. Tap Type4Me in the list → enable Allow Full Access"))
                    .font(.system(size: 13.5))
                    .foregroundStyle(Ink.secondary)
                    .lineSpacing(4)
                HStack(spacing: 10) {
                    Button(L("直达键盘设置", "Open Keyboards")) { AppLinks.openKeyboardSettings() }
                        .buttonStyle(PrimaryInkButtonStyle())
                    Button(L("App 设置", "App Settings")) { AppLinks.openSystemSettings() }
                        .buttonStyle(SecondaryPaperButtonStyle())
                        .frame(width: 112)
                }
            }
            .editorialCard()

            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    T4IconBadge(symbol: "mic", size: 34)
                    Text(L("麦克风权限", "Microphone Access"))
                        .font(.system(size: 16, weight: .semibold))
                    Spacer()
                    if micStatus == .granted {
                        T4Badge(text: L("已允许", "Allowed"), tint: Ink.forest, fill: Ink.forestSoft)
                    }
                }
                Text(L("仅在按住键盘录音胶囊时采集音频，松手立即释放麦克风。", "Captures audio strictly while dictating; released immediately on stop."))
                    .font(.system(size: 13.5))
                    .foregroundStyle(Ink.secondary)

                if micStatus == .denied {
                    Button(L("去系统设置开启麦克风", "Enable Mic in Settings")) { AppLinks.openSystemSettings() }
                        .buttonStyle(SecondaryPaperButtonStyle())
                } else if micStatus != .granted {
                    Button(L("继续", "Continue")) {
                        AVAudioSession.sharedInstance().requestRecordPermission { _ in
                            Task { @MainActor in micStatus = AVAudioSession.sharedInstance().recordPermission }
                        }
                    }
                    .buttonStyle(SecondaryPaperButtonStyle())
                }
            }
            .editorialCard()
        }
    }

    // MARK: Step 2 · Import

    private var importStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            stepHeader(
                L("同步识别与润色模型", "Sync Your Models"),
                L("打开 Mac 版 Type4Me 侧边栏「手机版」，扫一下二维码即可把豆包 / Gemini 配置与词库完整带过来。", "Open Mobile in Type4Me on your Mac and scan the QR code to import models & vocabulary.")
            )

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    T4IconBadge(symbol: "qrcode.viewfinder", size: 38)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("扫码同步 Mac 配置", "Scan Mac QR Code"))
                            .font(.system(size: 16, weight: .semibold))
                        Text(L("支持多帧动态码，自动合并热词和片段替换", "Supports multi-frame QR codes with smart merge"))
                            .font(.system(size: 12.5))
                            .foregroundStyle(Ink.secondary)
                    }
                }
                Button(L("打开扫码器", "Open Scanner")) { model.openScanner() }
                    .buttonStyle(PrimaryInkButtonStyle())
            }
            .editorialCard()

            if model.hasConfig {
                Label(L("已检测到有效识别服务配置", "Speech service configured"), systemImage: "checkmark.circle.fill")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(Ink.forest)
            }
        }
    }

    // MARK: Step 3 · Try It

    private var tryItStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            stepHeader(
                L("试说一句话", "Try Dictating"),
                L("点下面输入框，切到 Type4Me 键盘，按住中央圆钮说一句试试手感。", "Tap below, switch to the Type4Me keyboard, and hold the center orb to speak.")
            )

            TextField(L("点这里调出 Type4Me 键盘…", "Tap here to bring up Type4Me…"), text: $trialText, axis: .vertical)
                .lineLimit(3...6)
                .font(.system(size: 16))
                .focused($trialFocused)
                .padding(14)
                .editorialCard(padding: 0)
                .onAppear {
                    if model.hasConfig && model.micGranted && !model.session.isActive {
                        model.startSession(trigger: L("引导试用", "onboarding trial"))
                    }
                }
        }
    }

    // MARK: Bottom CTA

    @ViewBuilder
    private var bottomCTA: some View {
        switch step {
        case .permissions:
            Button(L("下一步", "Next")) { step = .importConfig }
                .buttonStyle(PrimaryInkButtonStyle(
                    accent: micStatus == .granted ? Ink.primary : Ink.surfaceMuted,
                    foreground: micStatus == .granted ? Ink.paper : Ink.tertiary
                ))
                .disabled(micStatus != .granted)
        case .importConfig:
            HStack(spacing: 10) {
                Button(L("稍后手动配置", "Set Up Later")) {
                    model.completeOnboarding()
                }
                .buttonStyle(SecondaryPaperButtonStyle())

                if model.hasConfig {
                    Button(L("下一步", "Next")) { step = .tryIt }
                        .buttonStyle(PrimaryInkButtonStyle())
                }
            }
        case .tryIt:
            Button(L("开始使用 Type4Me", "Start Using Type4Me")) {
                trialFocused = false
                model.completeOnboarding()
            }
            .buttonStyle(PrimaryInkButtonStyle())
        }
    }

    private func stepHeader(_ title: String, _ subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(Ink.serif(28, weight: .bold))
                .foregroundStyle(Ink.primary)
            Text(subtitle)
                .font(.system(size: 14.5))
                .foregroundStyle(Ink.secondary)
                .lineSpacing(3)
        }
    }
}

/// Scrollable AI Consent sheet (safe on iPhone SE 375×667 and large Dynamic Type).
struct AIConsentView: View {
    @EnvironmentObject private var model: AppModel

    private var recipients: [AIConsent.Recipient] { AIConsent.recipients }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text(L("数据发送确认", "Before Sending Audio & Text"))
                        .font(Ink.serif(26, weight: .bold))
                        .foregroundStyle(Ink.primary)
                        .padding(.top, 8)

                    Text(L(
                        "Type4Me 直连你自己配置的云端服务，不经过任何第三方中转服务器。以下服务将接收对应数据：",
                        "Type4Me connects directly to the services you configured. They will receive:"
                    ))
                    .font(.system(size: 14.5))
                    .foregroundStyle(Ink.secondary)
                    .lineSpacing(3)

                    VStack(spacing: 0) {
                        ForEach(Array(recipients.enumerated()), id: \.element.key) { idx, item in
                            if idx > 0 { Hairline() }
                            VStack(alignment: .leading, spacing: 5) {
                                Text(item.name)
                                    .font(.system(size: 15.5, weight: .semibold))
                                    .foregroundStyle(Ink.primary)
                                Text(item.receives)
                                    .font(.system(size: 13))
                                    .foregroundStyle(Ink.secondary)
                                    .lineSpacing(2.5)
                            }
                            .padding(16)
                        }
                    }
                    .editorialCard(padding: 0)
                }
                .padding(20)
            }
            .scrollIndicators(.hidden)

            VStack(spacing: 10) {
                Button(L("同意并开启会话", "Agree & Start")) {
                    model.answerAIConsent(agreed: true)
                }
                .buttonStyle(PrimaryInkButtonStyle())

                Button(L("暂不同意", "Not Now")) {
                    model.answerAIConsent(agreed: false)
                }
                .buttonStyle(SecondaryPaperButtonStyle())
            }
            .padding(20)
            .overlay(alignment: .top) { Hairline() }
        }
        .background(Ink.paper.ignoresSafeArea())
    }
}
