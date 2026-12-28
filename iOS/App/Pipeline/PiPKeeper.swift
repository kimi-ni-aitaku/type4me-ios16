import AVKit
import UIKit

/// Maintains a public-API video-call PiP controller so iOS grants background
/// microphone eligibility between dictations.
///
/// Improvements over the legacy implementation:
/// - Zero private Pegasus API reflection (`unsafeBitCast` removed).
/// - Zero 1 Hz infinite background polling loop.
/// - Observes `UIWindow.didBecomeKeyNotification` so cold URL launches
///   (`type4me://session`) attach and start PiP automatically once keyWindow exists.
@MainActor
final class PiPKeeper: NSObject {
    var onLog: ((String) -> Void)?
    private(set) var isActive = false

    /// Sub-pixel 0.1 pt height matches WeChat Keyboard's invisible video-call PiP technique,
    /// eliminating the visible 1–2 px horizontal bar at the top of the screen.
    private let sourceView: UIView = {
        let view = UIView(frame: CGRect(x: 0, y: 0, width: 300, height: 0.1))
        view.isUserInteractionEnabled = false
        view.alpha = 0.001
        return view
    }()

    private let callViewController: AVPictureInPictureVideoCallViewController = {
        let vc = AVPictureInPictureVideoCallViewController()
        vc.preferredContentSize = CGSize(width: 300, height: 0.1)
        vc.view.backgroundColor = .clear
        return vc
    }()

    private var controller: AVPictureInPictureController?
    private var possibleObservation: NSKeyValueObservation?
    private var windowObserver: NSObjectProtocol?
    private var wantsPrepared = false

    func prepare() {
        wantsPrepared = true
        if controller != nil {
            ensureRunning()
            return
        }
        guard AVPictureInPictureController.isPictureInPictureSupported() else {
            onLog?(L("当前设备不支持画中画", "Picture in Picture is not supported on this device"))
            return
        }
        guard attachSourceView() else {
            // Cold launch via URL scheme before UIWindow is key: retry automatically.
            observeWindowKeyness()
            return
        }
        buildController()
    }

    func ensureRunning() {
        if controller == nil, wantsPrepared {
            prepare()
        }
        guard let controller,
              !controller.isPictureInPictureActive,
              controller.isPictureInPicturePossible else { return }
        controller.startPictureInPicture()
    }

    func tearDown() {
        wantsPrepared = false
        if let windowObserver {
            NotificationCenter.default.removeObserver(windowObserver)
            self.windowObserver = nil
        }
        possibleObservation = nil
        let old = controller
        controller = nil
        isActive = false
        old?.delegate = nil
        old?.stopPictureInPicture()
        sourceView.removeFromSuperview()
    }

    private func buildController() {
        guard controller == nil else { return }
        let source = AVPictureInPictureController.ContentSource(
            activeVideoCallSourceView: sourceView,
            contentViewController: callViewController
        )
        let pip = AVPictureInPictureController(contentSource: source)
        pip.delegate = self
        pip.canStartPictureInPictureAutomaticallyFromInline = true
        controller = pip

        let id = ObjectIdentifier(pip)
        possibleObservation = pip.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] _, change in
            let possible = change.newValue ?? false
            Task { @MainActor in
                guard let self, self.controller.map(ObjectIdentifier.init) == id else { return }
                if possible { self.ensureRunning() }
            }
        }
        onLog?(L("画中画后台保活已就绪", "Picture in Picture background keeper ready"))
    }

    private func observeWindowKeyness() {
        guard windowObserver == nil else { return }
        windowObserver = NotificationCenter.default.addObserver(
            forName: UIWindow.didBecomeKeyNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.wantsPrepared, self.controller == nil else { return }
                if self.attachSourceView() {
                    if let obs = self.windowObserver {
                        NotificationCenter.default.removeObserver(obs)
                        self.windowObserver = nil
                    }
                    self.buildController()
                }
            }
        }
    }

    private func attachSourceView() -> Bool {
        if sourceView.superview != nil { return true }
        guard let window = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .flatMap(\.windows)
            .first(where: \.isKeyWindow) else { return false }
        window.insertSubview(sourceView, at: 0)
        return true
    }
}

extension PiPKeeper: AVPictureInPictureControllerDelegate {
    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        Task { @MainActor in
            guard self.controller === controller else { return }
            self.isActive = true
            self.onLog?(L("画中画已开启", "PiP started"))
        }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        Task { @MainActor in
            guard self.controller === controller else { return }
            self.isActive = false
            self.onLog?(L("画中画已关闭", "PiP stopped"))
        }
    }

    nonisolated func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error
    ) {
        Task { @MainActor in
            guard self.controller === controller else { return }
            self.isActive = false
            self.onLog?(L("画中画开启失败：\((error as NSError).code)", "PiP failed: \((error as NSError).code)"))
        }
    }
}
