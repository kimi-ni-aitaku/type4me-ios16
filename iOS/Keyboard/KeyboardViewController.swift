import SwiftUI
import UIKit

final class KeyboardViewController: UIInputViewController {
    private var model: KeyboardModel!
    private var host: UIHostingController<KeyboardRootView>?
    private var heightConstraint: NSLayoutConstraint?
    let instance = String(UUID().uuidString.prefix(4))

    override func viewDidLoad() {
        super.viewDidLoad()
        if hasFullAccess {
            SharedLog.add(L("键盘#\(instance) 启动（\(SharedLog.memorySummary)）", "Keyboard #\(instance) loaded (\(SharedLog.memorySummary))"))
        }
        model = KeyboardModel(controller: self)
        let host = UIHostingController(rootView: KeyboardRootView(model: model))
        host.view.translatesAutoresizingMaskIntoConstraints = false
        host.view.backgroundColor = .clear
        addChild(host)
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        host.didMove(toParent: self)
        self.host = host

        let constraint = view.heightAnchor.constraint(equalToConstant: KeyboardMetrics.height(for: traitCollection))
        constraint.priority = .defaultHigh
        constraint.isActive = true
        heightConstraint = constraint
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        updateMetrics()
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        coordinator.animate(alongsideTransition: nil) { [weak self] _ in
            self?.updateMetrics()
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        updateMetrics()
        model.appeared()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        model.disappeared()
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        model.handleMemoryWarning()
    }

    override func selectionDidChange(_ textInput: UITextInput?) {
        super.selectionDidChange(textInput)
        model.refreshSelection()
        model.refreshClipboard()
    }

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        model.syncAppearance()
        model.noteFieldChange()
        model.refreshReturnKey()
        model.refreshSelection()
        model.refreshClipboard()
    }

    var proxy: UITextDocumentProxy { textDocumentProxy }

    /// Opens the containing app via the responder chain with correct ObjC block ABI.
    func openContainingApp(_ url: URL) {
        var responder: UIResponder? = self
        let selector = NSSelectorFromString("openURL:options:completionHandler:")
        while let current = responder {
            if let application = current as? UIApplication, application.responds(to: selector) {
                typealias OpenURL = @convention(c) (AnyObject, Selector, NSURL, NSDictionary, (@convention(block) (Bool) -> Void)?) -> Void
                let imp = application.method(for: selector)
                let fn = unsafeBitCast(imp, to: OpenURL.self)
                fn(application, selector, url as NSURL, NSDictionary(), nil)
                return
            }
            responder = current.next
        }
        if hasFullAccess {
            SharedLog.add(L("键盘#\(instance) 无法找到 UIApplication 跳转链接", "Keyboard #\(instance) couldn't locate UIApplication for openURL"))
        }
    }

    private func updateMetrics() {
        let h = KeyboardMetrics.height(for: traitCollection)
        if heightConstraint?.constant != h {
            heightConstraint?.constant = h
        }
        model?.isCompactHeight = (traitCollection.verticalSizeClass == .compact)
    }
}

enum KeyboardMetrics {
    static let portraitHeight: CGFloat = 260
    static let landscapeHeight: CGFloat = 192

    static func height(for traits: UITraitCollection) -> CGFloat {
        traits.verticalSizeClass == .compact ? landscapeHeight : portraitHeight
    }
}
