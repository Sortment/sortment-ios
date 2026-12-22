#if os(iOS)
import SortmentExtension
import UIKit
import UserNotifications

/**
 A carousel's cards side by side, one at a time, swiped with paging: each
 card's image, title and text, and dots for where the person is. Images
 come from the notification's attachments (the Service Extension downloads
 them) or are downloaded here when one is missing.
 */
@available(iOSApplicationExtension 13.0, *)
final class SortmentCarouselView: UIView, UIScrollViewDelegate {
    /// The image's height as a share of the width.
    static let imageRatio: CGFloat = 0.55
    private static let textHeight: CGFloat = 64
    private static let dotsHeight: CGFloat = 24

    var onTap: ((SortmentCarouselCard) -> Void)?

    private let cards: [SortmentCarouselCard]
    private let scrollView = UIScrollView()
    private let pageControl = UIPageControl()
    private var pages: [UIView] = []

    init(cards: [SortmentCarouselCard], attachments: [UNNotificationAttachment]) {
        self.cards = cards
        super.init(frame: .zero)
        scrollView.isPagingEnabled = true
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.delegate = self
        addSubview(scrollView)
        pageControl.numberOfPages = cards.count
        pageControl.currentPageIndicatorTintColor = .label
        pageControl.pageIndicatorTintColor = .tertiaryLabel
        pageControl.isUserInteractionEnabled = false
        addSubview(pageControl)
        pages = cards.enumerated().map { index, card in
            let page = makePage(card, index: index, attachment: attachments.first { $0.identifier == card.attachmentId })
            scrollView.addSubview(page)
            return page
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func height(forWidth width: CGFloat) -> CGFloat {
        (width * Self.imageRatio).rounded() + Self.textHeight + Self.dotsHeight
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: height(forWidth: bounds.width))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = bounds.width
        let pageHeight = (width * Self.imageRatio).rounded() + Self.textHeight
        scrollView.frame = CGRect(x: 0, y: 0, width: width, height: pageHeight)
        scrollView.contentSize = CGSize(width: width * CGFloat(pages.count), height: pageHeight)
        pages.enumerated().forEach { index, page in
            page.frame = CGRect(x: width * CGFloat(index), y: 0, width: width, height: pageHeight)
        }
        pageControl.frame = CGRect(x: 0, y: pageHeight, width: width, height: Self.dotsHeight)
        invalidateIntrinsicContentSize()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView.bounds.width > 0 else { return }
        pageControl.currentPage = Int((scrollView.contentOffset.x / scrollView.bounds.width).rounded())
    }

    private func makePage(_ card: SortmentCarouselCard, index: Int, attachment: UNNotificationAttachment?) -> UIView {
        let page = UIView()
        let imageView = UIImageView()
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.backgroundColor = .secondarySystemBackground
        let title = UILabel()
        title.font = .preferredFont(forTextStyle: .headline)
        title.text = card.title
        let body = UILabel()
        body.font = .preferredFont(forTextStyle: .subheadline)
        body.textColor = .secondaryLabel
        body.numberOfLines = 2
        body.text = card.body
        let text = UIStackView(arrangedSubviews: [title, body])
        text.axis = .vertical
        text.spacing = 2
        [imageView, text].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            page.addSubview($0)
        }
        NSLayoutConstraint.activate([
            imageView.topAnchor.constraint(equalTo: page.topAnchor),
            imageView.leadingAnchor.constraint(equalTo: page.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: page.trailingAnchor),
            imageView.heightAnchor.constraint(equalTo: page.widthAnchor, multiplier: Self.imageRatio),
            text.topAnchor.constraint(equalTo: imageView.bottomAnchor, constant: 8),
            text.leadingAnchor.constraint(equalTo: page.leadingAnchor, constant: 12),
            text.trailingAnchor.constraint(equalTo: page.trailingAnchor, constant: -12),
        ])
        page.isAccessibilityElement = true
        page.accessibilityLabel = [card.title, card.body].compactMap { $0 }.joined(separator: ", ")
        page.accessibilityTraits = .button
        page.accessibilityHint = "\(index + 1) / \(cards.count)"
        page.tag = index
        page.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped(_:))))
        loadImage(card, attachment: attachment, into: imageView)
        return page
    }

    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        guard let index = gesture.view?.tag, cards.indices.contains(index) else { return }
        onTap?(cards[index])
    }

    private func loadImage(_ card: SortmentCarouselCard, attachment: UNNotificationAttachment?, into imageView: UIImageView) {
        if let attachment = attachment {
            // Attachments live in iOS's own store, outside the extension's sandbox.
            let scoped = attachment.url.startAccessingSecurityScopedResource()
            defer { if scoped { attachment.url.stopAccessingSecurityScopedResource() } }
            if let data = try? Data(contentsOf: attachment.url), let image = UIImage(data: data) {
                imageView.image = image
                return
            }
        }
        URLSession.shared.dataTask(with: card.imageUrl) { data, _, _ in
            guard let data = data, let image = UIImage(data: data) else { return }
            DispatchQueue.main.async { imageView.image = image }
        }.resume()
    }
}
#endif
