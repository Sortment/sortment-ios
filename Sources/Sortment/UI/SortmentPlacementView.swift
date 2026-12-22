#if canImport(UIKit)
import SwiftUI
import UIKit

/**
 Shows a placement's in-app messages: banners inside this view, toasts and
 modals over the app. Takes no space when there is nothing to show.

 ```swift
 let banner = SortmentPlacementView(placement: "home_top_banner")
 stack.addArrangedSubview(banner)
 ```
 */
public final class SortmentPlacementView: UIView {
    /// The placement key, e.g. `home_top_banner`.
    public var placement: String? {
        didSet {
            guard placement != oldValue, window != nil else { return }
            stop(oldValue)
            begin()
        }
    }

    private let stack = UIStackView()
    private var cards: [String: InAppCardView] = [:]
    private var stopObserving: (() -> Void)?

    public init(placement: String?) {
        self.placement = placement
        super.init(frame: .zero)
        stack.axis = .vertical
        stack.spacing = 12
        pin(stack, to: self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// The height the banners need at this width; 0 when there are none.
    func fittingHeight(width: CGFloat) -> CGFloat {
        guard !cards.isEmpty, width > 0 else { return 0 }
        return stack.systemLayoutSizeFitting(
            CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        ).height
    }

    override public var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: fittingHeight(width: bounds.width > 0 ? bounds.width : lastWidth))
    }

    private var lastWidth: CGFloat = 0

    override public func layoutSubviews() {
        super.layoutSubviews()
        if bounds.width != lastWidth {
            lastWidth = bounds.width
            invalidateIntrinsicContentSize()
        }
    }

    override public func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            if stopObserving == nil { begin() }
        } else {
            stop(placement)
        }
    }

    private func begin() {
        guard let key = placement else { return }
        Sortment.mountPlacement(key)
        stopObserving = Sortment.observeInApp { [weak self] snapshot in self?.render(snapshot) }
    }

    private func stop(_ key: String?) {
        guard let key = key, let stopObserving = stopObserving else { return }
        stopObserving()
        self.stopObserving = nil
        clear()
        Sortment.unmountPlacement(key)
    }

    private func clear() {
        cards.values.forEach { card in
            card.removeFromSuperview()
            ShownTracker.shared.hide(card.message)
        }
        cards = [:]
        invalidateIntrinsicContentSize()
    }

    private func render(_ snapshot: InAppSnapshot) {
        guard let key = placement else { return }
        let banners = snapshot.banners(key)
        let ids = Set(banners.map { $0.messageId })
        for (id, card) in cards where !ids.contains(id) {
            card.removeFromSuperview()
            cards[id] = nil
            ShownTracker.shared.hide(card.message)
        }
        for (index, message) in banners.enumerated() where cards[message.messageId] == nil {
            let card = InAppOverlay.shared.card(message)
            stack.insertArrangedSubview(card, at: min(index, stack.arrangedSubviews.count))
            cards[message.messageId] = card
            ShownTracker.shared.show(message)
        }
        invalidateIntrinsicContentSize()
    }
}

/**
 `SortmentPlacementView` for SwiftUI.

 ```swift
 SortmentPlacement("home_top_banner")
 ```
 */
@available(iOS 13.0, *)
public struct SortmentPlacement: UIViewRepresentable {
    private let placement: String

    public init(_ placement: String) {
        self.placement = placement
    }

    public func makeUIView(context _: Context) -> SortmentPlacementView {
        let view = SortmentPlacementView(placement: placement)
        view.setContentHuggingPriority(.required, for: .vertical)
        view.setContentCompressionResistancePriority(.required, for: .vertical)
        return view
    }

    public func updateUIView(_ view: SortmentPlacementView, context _: Context) {
        view.placement = placement
    }

    @available(iOS 16.0, *)
    public func sizeThatFits(_ proposal: ProposedViewSize, uiView view: SortmentPlacementView, context _: Context) -> CGSize? {
        let width = proposal.width ?? view.window?.bounds.width ?? 0
        return CGSize(width: width, height: view.fittingHeight(width: width))
    }
}
#endif
