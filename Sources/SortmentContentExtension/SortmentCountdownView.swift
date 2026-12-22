#if os(iOS)
import SortmentExtension
import UIKit
import UserNotifications

/**
 A countdown push's live timer, under the notification's own title and
 text: the time left (`1:02:05`), ticking every second, and when it ends.
 At the end it shows the ended title and text, or "Ended". The image, when
 the push has one, shows under the timer.
 */
@available(iOSApplicationExtension 13.0, *)
final class SortmentCountdownView: UIView {
    private static let padding: CGFloat = 12
    private static let imageRatio: CGFloat = 0.5

    private let countdown: SortmentCountdown
    private let timerLabel = UILabel()
    private let detailLabel = UILabel()
    private let endedTitleLabel = UILabel()
    private let imageView = UIImageView()
    private let stack: UIStackView
    private var timer: Timer?
    private let now: () -> Date

    init(countdown: SortmentCountdown, attachment: UNNotificationAttachment?, now: @escaping () -> Date = Date.init) {
        self.countdown = countdown
        self.now = now
        timerLabel.font = .monospacedDigitSystemFont(ofSize: 34, weight: .bold)
        timerLabel.adjustsFontForContentSizeCategory = true
        endedTitleLabel.font = .preferredFont(forTextStyle: .headline)
        endedTitleLabel.numberOfLines = 2
        detailLabel.font = .preferredFont(forTextStyle: .subheadline)
        detailLabel.textColor = .secondaryLabel
        detailLabel.numberOfLines = 3
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.layer.cornerRadius = 8
        stack = UIStackView(arrangedSubviews: [timerLabel, endedTitleLabel, detailLabel, imageView])
        stack.axis = .vertical
        stack.spacing = 4
        stack.setCustomSpacing(8, after: detailLabel)
        super.init(frame: .zero)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: Self.padding),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.padding),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.padding),
            imageView.heightAnchor.constraint(equalTo: imageView.widthAnchor, multiplier: Self.imageRatio),
        ])
        imageView.isHidden = !loadImage(attachment)
        isAccessibilityElement = true
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    deinit { timer?.invalidate() }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        timer?.invalidate()
        timer = nil
        guard window != nil, !countdown.hasEnded(at: now()) else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.refresh() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        let size = stack.systemLayoutSizeFitting(
            CGSize(width: width - 2 * Self.padding, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        )
        return ceil(size.height + 2 * Self.padding)
    }

    private func refresh() {
        let current = now()
        if countdown.hasEnded(at: current) {
            timer?.invalidate()
            timer = nil
            timerLabel.text = SortmentCountdown.timerText(0)
            timerLabel.textColor = .secondaryLabel
            endedTitleLabel.text = countdown.endedTitle
            endedTitleLabel.isHidden = countdown.endedTitle == nil
            detailLabel.text = countdown.endedBody ?? "Ended"
        } else {
            timerLabel.text = SortmentCountdown.timerText(countdown.endsAt.timeIntervalSince(current))
            timerLabel.textColor = .label
            endedTitleLabel.isHidden = true
            let time = DateFormatter()
            time.doesRelativeDateFormatting = true
            time.dateStyle = Calendar.current.isDateInToday(countdown.endsAt) ? .none : .medium
            time.timeStyle = .short
            detailLabel.text = "Ends \(time.string(from: countdown.endsAt))"
        }
        accessibilityLabel = [timerLabel.text, endedTitleLabel.isHidden ? nil : endedTitleLabel.text, detailLabel.text]
            .compactMap { $0 }
            .joined(separator: ", ")
    }

    /// The push's image from its attachment, which the Service Extension downloaded.
    private func loadImage(_ attachment: UNNotificationAttachment?) -> Bool {
        guard let attachment = attachment else { return false }
        // Attachments live in iOS's own store, outside the extension's sandbox.
        let scoped = attachment.url.startAccessingSecurityScopedResource()
        defer { if scoped { attachment.url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: attachment.url), let image = UIImage(data: data) else { return false }
        imageView.image = image
        return true
    }
}
#endif
