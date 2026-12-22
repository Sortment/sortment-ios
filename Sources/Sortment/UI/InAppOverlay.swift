#if canImport(UIKit)
import UIKit

/// A window over the app that only takes touches on what it draws.
private final class PassthroughWindow: UIWindow {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self || hit === rootViewController?.view ? nil : hit
    }
}

private final class OverlayController: UIViewController {
    override func loadView() {
        view = UIView()
        view.backgroundColor = .clear
    }

    // The app's status bar stays as the app set it.
    override var childForStatusBarStyle: UIViewController? { nil }
}

/**
 Draws toasts and the modal of every placement on screen in a window over
 the app. Main thread only.
 */
final class InAppOverlay {
    static let shared = InAppOverlay()

    private var window: PassthroughWindow?
    private var toastColumn: UIStackView?
    private var toastViews: [String: InAppCardView] = [:]
    private var modalBackdrop: UIView?
    private var modalMessage: InAppMessage?
    private let shown = ShownTracker.shared

    func render(_ snapshot: InAppSnapshot) {
        let toasts = snapshot.toasts
        let modal = snapshot.modal
        if toasts.isEmpty && modal == nil && toastViews.isEmpty && modalMessage == nil { return }
        guard let window = ensureWindow() else { return }
        renderToasts(toasts, in: window)
        renderModal(modal, in: window)
        if toastViews.isEmpty && modalMessage == nil {
            window.isHidden = true
            self.window = nil
            toastColumn = nil
        }
    }

    func card(_ message: InAppMessage) -> InAppCardView {
        InAppCardView(
            message: message,
            options: Sortment.inAppOptions,
            onClick: { message, url in Sortment.inAppClicked(message, url: url) },
            onDismiss: { message in Sortment.inAppDismissed(message) }
        )
    }

    private func ensureWindow() -> PassthroughWindow? {
        if let window = window { return window }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first else { return nil }
        let created = PassthroughWindow(windowScene: scene)
        created.windowLevel = .alert
        created.backgroundColor = .clear
        created.rootViewController = OverlayController()
        created.isHidden = false
        window = created
        return created
    }

    private func renderToasts(_ toasts: [InAppMessage], in window: UIWindow) {
        let ids = Set(toasts.map { $0.messageId })
        for (id, view) in toastViews where !ids.contains(id) {
            view.removeFromSuperview()
            toastViews[id] = nil
            shown.hide(view.message)
        }
        guard !toasts.isEmpty, let root = window.rootViewController?.view else {
            toastColumn?.removeFromSuperview()
            toastColumn = nil
            return
        }
        let column = toastColumn ?? {
            let created = UIStackView()
            created.axis = .vertical
            created.spacing = 12
            created.accessibilityIdentifier = "sortment-in-app-toasts"
            created.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(created)
            let guide = root.safeAreaLayoutGuide
            NSLayoutConstraint.activate([
                created.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 16),
                created.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -16),
                created.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -16),
                created.widthAnchor.constraint(lessThanOrEqualToConstant: 560),
            ])
            toastColumn = created
            return created
        }()
        for message in toasts where toastViews[message.messageId] == nil {
            let view = card(message)
            column.addArrangedSubview(view)
            toastViews[message.messageId] = view
            shown.show(message)
        }
    }

    private func renderModal(_ modal: InAppMessage?, in window: UIWindow) {
        if modal?.messageId == modalMessage?.messageId { return }
        closeModal()
        guard let modal = modal, let root = window.rootViewController?.view else { return }
        let backdrop = UIView()
        backdrop.backgroundColor = uiColor(0x111827, alpha: 0.5)
        backdrop.accessibilityViewIsModal = true
        pin(backdrop, to: root)
        let view = card(modal)
        view.translatesAutoresizingMaskIntoConstraints = false
        backdrop.addSubview(view)
        let guide = backdrop.safeAreaLayoutGuide
        let width = view.widthAnchor.constraint(equalToConstant: 420)
        width.priority = .defaultHigh
        NSLayoutConstraint.activate([
            view.centerXAnchor.constraint(equalTo: guide.centerXAnchor),
            view.centerYAnchor.constraint(equalTo: guide.centerYAnchor),
            view.leadingAnchor.constraint(greaterThanOrEqualTo: guide.leadingAnchor, constant: 24),
            view.topAnchor.constraint(greaterThanOrEqualTo: guide.topAnchor, constant: 24),
            width,
        ])
        modalBackdrop = backdrop
        modalMessage = modal
        shown.show(modal)
        UIAccessibility.post(notification: .screenChanged, argument: view)
    }

    private func closeModal() {
        guard let message = modalMessage else { return }
        modalBackdrop?.removeFromSuperview()
        modalBackdrop = nil
        modalMessage = nil
        shown.hide(message)
    }
}
#endif
