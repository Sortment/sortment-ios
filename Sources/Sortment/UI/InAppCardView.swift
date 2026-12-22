#if canImport(UIKit)
import UIKit

func uiColor(_ rgb: UInt32, alpha: CGFloat = 1) -> UIColor {
    UIColor(
        red: CGFloat((rgb >> 16) & 0xFF) / 255,
        green: CGFloat((rgb >> 8) & 0xFF) / 255,
        blue: CGFloat(rgb & 0xFF) / 255,
        alpha: alpha
    )
}

private func font(_ theme: InAppTheme, size: CGFloat, bold: Bool) -> UIFont {
    if let name = theme.fontName, let custom = UIFont(name: name, size: size) {
        return bold ? UIFont(descriptor: custom.fontDescriptor.withSymbolicTraits(.traitBold) ?? custom.fontDescriptor, size: size) : custom
    }
    return bold ? .boldSystemFont(ofSize: size) : .systemFont(ofSize: size)
}

/// A button that runs a closure; iOS 13 has no `UIAction` buttons.
private final class ActionButton: UIButton {
    var action: () -> Void = {}
    /// Space around the title.
    var padding = UIEdgeInsets.zero

    override var intrinsicContentSize: CGSize {
        let size = titleLabel?.intrinsicContentSize ?? .zero
        return CGSize(width: size.width + padding.left + padding.right, height: size.height + padding.top + padding.bottom)
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        addTarget(self, action: #selector(tapped), for: .touchUpInside)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func tapped() { action() }
}

/**
 One toast, banner or modal, drawn with the theme. Tapping the message (when
 it has a link) or a button reports a click; the × reports a dismissal.
 */
final class InAppCardView: UIView {
    let message: InAppMessage
    private let onClick: (InAppMessage, String?) -> Void

    init(message: InAppMessage, options: InAppOptions, onClick: @escaping (InAppMessage, String?) -> Void, onDismiss: @escaping (InAppMessage) -> Void) {
        self.message = message
        self.onClick = onClick
        super.init(frame: .zero)
        let theme = options.theme
        accessibilityIdentifier = "sortment-in-app-\(message.type.rawValue)"

        let surface = UIView()
        surface.backgroundColor = uiColor(theme.backgroundColor)
        surface.layer.cornerRadius = CGFloat(theme.cornerRadius)
        surface.clipsToBounds = true
        if message.type == .banner {
            surface.layer.borderWidth = 1
            surface.layer.borderColor = uiColor(0x111827, alpha: 0.1).cgColor
        } else {
            // Lifted off the screen behind it; banners sit in the layout.
            layer.shadowColor = UIColor.black.cgColor
            layer.shadowOpacity = 0.18
            layer.shadowRadius = 12
            layer.shadowOffset = CGSize(width: 0, height: 4)
        }
        pin(surface, to: self)

        let column = UIStackView()
        column.axis = .vertical
        if let imageUrl = safeImage(message.imageUrl) {
            let image = UIImageView()
            image.contentMode = .scaleAspectFill
            image.clipsToBounds = true
            image.isAccessibilityElement = false
            image.translatesAutoresizingMaskIntoConstraints = false
            image.heightAnchor.constraint(equalTo: image.widthAnchor, multiplier: 0.5).isActive = true
            column.addArrangedSubview(image)
            ImageLoader.load(imageUrl, into: image)
        }

        let content = UIStackView()
        content.axis = .vertical
        content.alignment = .leading
        content.isLayoutMarginsRelativeArrangement = true
        content.layoutMargins = UIEdgeInsets(top: 16, left: 16, bottom: 16, right: message.dismissible ? 44 : 16)
        if !message.title.isEmpty {
            let title = UILabel()
            title.text = message.title
            title.numberOfLines = 0
            title.textColor = uiColor(theme.textColor)
            title.font = font(theme, size: message.type == .modal ? 20 : 16, bold: true)
            title.accessibilityTraits = .header
            content.addArrangedSubview(title)
        }
        if !message.body.isEmpty {
            let body = UILabel()
            body.text = message.body
            body.numberOfLines = 0
            body.textColor = uiColor(theme.mutedTextColor)
            body.font = font(theme, size: 14, bold: false)
            if !message.title.isEmpty { content.setCustomSpacing(6, after: content.arrangedSubviews.last!) }
            content.addArrangedSubview(body)
        }
        if !message.ctas.isEmpty {
            let actions = UIStackView()
            actions.axis = .horizontal
            actions.spacing = 8
            for cta in message.ctas {
                let button = ActionButton(type: .custom)
                button.accessibilityIdentifier = "sortment-in-app-cta"
                button.setTitle(cta.label, for: .normal)
                button.setTitleColor(uiColor(theme.accentTextColor), for: .normal)
                button.titleLabel?.font = font(theme, size: 14, bold: true)
                button.backgroundColor = uiColor(theme.accentColor)
                button.layer.cornerRadius = CGFloat(max(0, theme.cornerRadius - 4))
                button.padding = UIEdgeInsets(top: 10, left: 16, bottom: 10, right: 16)
                button.heightAnchor.constraint(greaterThanOrEqualToConstant: 40).isActive = true
                button.action = { onClick(message, cta.url) }
                actions.addArrangedSubview(button)
            }
            if let last = content.arrangedSubviews.last { content.setCustomSpacing(14, after: last) }
            content.addArrangedSubview(actions)
        }
        column.addArrangedSubview(content)
        pin(column, to: surface)
        if message.url != nil {
            column.accessibilityIdentifier = "sortment-in-app-body"
            column.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(bodyTapped)))
        }

        if message.dismissible {
            let close = ActionButton(type: .custom)
            close.accessibilityIdentifier = "sortment-in-app-close"
            close.accessibilityLabel = options.closeLabel
            close.setTitle("×", for: .normal)
            close.setTitleColor(uiColor(theme.textColor), for: .normal)
            close.titleLabel?.font = .systemFont(ofSize: 22)
            close.backgroundColor = uiColor(0x111827, alpha: 0.06)
            close.layer.cornerRadius = 16
            close.action = { onDismiss(message) }
            close.translatesAutoresizingMaskIntoConstraints = false
            surface.addSubview(close)
            NSLayoutConstraint.activate([
                close.widthAnchor.constraint(equalToConstant: 32),
                close.heightAnchor.constraint(equalToConstant: 32),
                close.topAnchor.constraint(equalTo: surface.topAnchor, constant: 8),
                close.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -8),
            ])
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func bodyTapped() { onClick(message, message.url) }
}

func pin(_ child: UIView, to parent: UIView, insets: UIEdgeInsets = .zero) {
    child.translatesAutoresizingMaskIntoConstraints = false
    parent.addSubview(child)
    NSLayoutConstraint.activate([
        child.topAnchor.constraint(equalTo: parent.topAnchor, constant: insets.top),
        child.leadingAnchor.constraint(equalTo: parent.leadingAnchor, constant: insets.left),
        child.trailingAnchor.constraint(equalTo: parent.trailingAnchor, constant: -insets.right),
        child.bottomAnchor.constraint(equalTo: parent.bottomAnchor, constant: -insets.bottom),
    ])
}
#endif
