import AVFoundation
import SwiftUI
import Type4MeTransferCore
import UIKit

/// Multi-frame QR scanner for Mac sync.
/// Fixes: viewfinder reticle, torch toggle, rotation orientation sync,
/// `viewWillDisappear` camera stop, and resetting `last` on decode failure.
struct ConfigScannerSheet: View {
    var seed: String?
    let onPayload: (Type4MeTransferPayload) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    @State private var assembler = Type4MeTransferAssembler()
    @State private var received: Set<Int> = []
    @State private var total = 0
    @State private var failure: String?
    @State private var finished = false
    @State private var torchOn = false
    @State private var resetToken = UUID()
    @State private var camera = AVCaptureDevice.authorizationStatus(for: .video)

    var body: some View {
        NavigationStack {
            ZStack {
                if camera == .authorized, QRScannerView.isAvailable {
                    QRScannerView(torchOn: torchOn, resetToken: resetToken, onCode: handle)
                        .ignoresSafeArea()
                    reticleOverlay
                    VStack {
                        Spacer()
                        statusPanel
                            .padding(.horizontal, 20)
                            .padding(.bottom, 28)
                    }
                } else if camera == .notDetermined {
                    Color.black.ignoresSafeArea()
                } else {
                    unavailableView
                }
            }
            .navigationTitle(L("扫码同步", "Scan to Sync"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L("取消", "Cancel")) { dismiss() }
                }
                if camera == .authorized, QRScannerView.hasTorch {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button { torchOn.toggle() } label: {
                            Image(systemName: torchOn ? "flashlight.on.fill" : "flashlight.off.fill")
                        }
                        .accessibilityLabel(L("手电筒", "Flashlight"))
                    }
                }
            }
        }
        .onAppear {
            if let seed { handle(seed) }
        }
        .t4OnChange(of: scenePhase) { _, phase in
            if phase == .active {
                camera = AVCaptureDevice.authorizationStatus(for: .video)
            }
        }
        .task {
            guard camera == .notDetermined else { return }
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            camera = granted ? .authorized : .denied
        }
    }

    private var reticleOverlay: some View {
        RoundedRectangle(cornerRadius: 24, style: .continuous)
            .strokeBorder(Color.white.opacity(0.85), lineWidth: 2)
            .frame(width: 240, height: 240)
            .shadow(color: .black.opacity(0.45), radius: 12)
            .allowsHitTesting(false)
    }

    private var statusPanel: some View {
        VStack(spacing: 10) {
            if total > 1 {
                HStack(spacing: 4) {
                    ForEach(1...total, id: \.self) { idx in
                        Capsule()
                            .fill(received.contains(idx) ? Color.white : Color.white.opacity(0.28))
                            .frame(height: 5)
                    }
                }
                .animation(.easeOut(duration: 0.2), value: received)
                Text(L("已读取 \(received.count) / \(total) 帧，请保持对准屏幕", "\(received.count) of \(total) scanned — keep steady"))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .monospacedDigit()
            } else {
                Text(L("对准 Mac 版 Type4Me「手机版」中的二维码", "Point at the QR code in Type4Me › Mobile on your Mac"))
                    .font(.system(size: 14.5, weight: .medium))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
            }
            if let failure {
                Text(failure)
                    .font(.system(size: 13))
                    .foregroundStyle(Color(hex: 0xFF9C8F))
                    .multilineTextAlignment(.center)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .background(Color.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private var unavailableView: some View {
        VStack(spacing: 14) {
            T4IconBadge(symbol: "camera.badge.ellipsis", size: 48)
            Text(L("需要相机权限才能扫码", "Camera Access Needed"))
                .font(Ink.serif(20, weight: .bold))
                .foregroundStyle(Ink.primary)
            Text(failure ?? L("请前往系统设置允许 Type4Me 使用相机，再扫描 Mac 上的同步二维码。", "Enable Camera access in Settings to scan your Mac's QR code."))
                .font(.system(size: 14))
                .foregroundStyle(Ink.secondary)
                .multilineTextAlignment(.center)
            if camera != .authorized {
                Button(L("打开系统设置", "Open Settings")) { AppLinks.openSystemSettings() }
                    .buttonStyle(SecondaryPaperButtonStyle())
                    .padding(.top, 4)
            }
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Ink.paper.ignoresSafeArea())
    }

    private func handle(_ code: String) {
        guard !finished else { return }
        switch assembler.add(code) {
        case .complete(let payload):
            finished = true
            torchOn = false
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            onPayload(payload)
        case .progress(let parts, let totalCount):
            failure = nil
            total = totalCount
            if parts != received {
                received = parts
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
        case .ignored:
            failure = L("这不是 Type4Me 的同步二维码", "Not a Type4Me sync QR code")
            resetToken = UUID()
        case .failed(let error):
            assembler = Type4MeTransferAssembler()
            received = []
            total = 0
            failure = L("二维码解析失败（\(error.localizedDescription)），请重新对准", "QR decode failed (\(error.localizedDescription)); scanning again")
            resetToken = UUID()
        }
    }
}

private struct QRScannerView: UIViewControllerRepresentable {
    let torchOn: Bool
    let resetToken: UUID
    let onCode: (String) -> Void

    static var isAvailable: Bool { AVCaptureDevice.default(for: .video) != nil }
    static var hasTorch: Bool { AVCaptureDevice.default(for: .video)?.hasTorch == true }

    func makeUIViewController(context: Context) -> QRCaptureController {
        QRCaptureController(onCode: onCode)
    }

    func updateUIViewController(_ controller: QRCaptureController, context: Context) {
        controller.setTorch(torchOn)
        controller.syncResetToken(resetToken)
    }

    static func dismantleUIViewController(_ controller: QRCaptureController, coordinator: ()) {
        controller.stop()
    }
}

private final class QRCaptureController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "com.type4me.ios.qr", qos: .userInitiated)
    private let onCode: (String) -> Void
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var configured = false
    private var lastCode: String?
    private var lastResetToken: UUID?

    init(onCode: @escaping (String) -> Void) {
        self.onCode = onCode
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        layer.frame = view.bounds
        view.layer.addSublayer(layer)
        previewLayer = layer
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
        updateVideoOrientation()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        start()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stop()
    }

    func syncResetToken(_ token: UUID) {
        guard token != lastResetToken else { return }
        lastResetToken = token
        queue.async { [weak self] in self?.lastCode = nil }
    }

    func setTorch(_ on: Bool) {
        queue.async {
            guard let device = AVCaptureDevice.default(for: .video), device.hasTorch else { return }
            do {
                try device.lockForConfiguration()
                device.torchMode = on ? .on : .off
                device.unlockForConfiguration()
            } catch {}
        }
    }

    func start() {
        queue.async { [weak self] in
            guard let self else { return }
            if !self.configured {
                self.configure()
                self.configured = true
            }
            if !self.session.isRunning { self.session.startRunning() }
        }
    }

    func stop() {
        setTorch(false)
        queue.async { [weak self] in
            guard let self, self.session.isRunning else { return }
            self.session.stopRunning()
        }
    }

    private func configure() {
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input)
        else { return }
        session.beginConfiguration()
        session.addInput(input)
        let output = AVCaptureMetadataOutput()
        if session.canAddOutput(output) {
            session.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: queue)
            if output.availableMetadataObjectTypes.contains(.qr) {
                output.metadataObjectTypes = [.qr]
            }
        }
        session.commitConfiguration()
    }

    private func updateVideoOrientation() {
        guard let connection = previewLayer?.connection, connection.isVideoOrientationSupported else { return }
        switch view.window?.windowScene?.interfaceOrientation {
        case .landscapeLeft: connection.videoOrientation = .landscapeLeft
        case .landscapeRight: connection.videoOrientation = .landscapeRight
        case .portraitUpsideDown: connection.videoOrientation = .portraitUpsideDown
        default: connection.videoOrientation = .portrait
        }
    }

    func metadataOutput(
        _ output: AVCaptureMetadataOutput,
        didOutput metadataObjects: [AVMetadataObject],
        from connection: AVCaptureConnection
    ) {
        guard let obj = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              let value = obj.stringValue,
              value != lastCode
        else { return }
        lastCode = value
        DispatchQueue.main.async { [weak self] in self?.onCode(value) }
    }
}
