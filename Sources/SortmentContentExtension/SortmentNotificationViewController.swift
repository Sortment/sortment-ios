#if os(iOS)
import SortmentExtension
import UIKit
import UserNotifications
import UserNotificationsUI

/**
 Draws Sortment notifications that need more than an image and buttons: a
 carousel of cards, swiped sideways, or a countdown's live timer. Make it
 the principal class of
 the app's Notification Content Extension, or subclass it:

 ```swift
 import SortmentContentExtension

 class NotificationViewController: SortmentNotificationViewController {}
 ```

 The extension's Info.plist names Sortment's category,
 `UNNotificationExtensionCategory` = `sortment.content`, and turns on
 `UNNotificationExtensionUserInteractionEnabled` so cards can be swiped and
 tapped. See the SDK's README.

 Tapping a card opens the app as a tap on the notification does, and leaves
 the card in the App Group (`SortmentAppGroup` in the extension's and the
 app's Info.plist), where `Sortment.handleNotificationResponse` finds it to
 open the card's link and record `push_opened` with its `cardId`. The
 push's buttons show under the cards, as on any Sortment push.

 What it draws is picked from the push, so later kinds of Sortment push can
 be drawn by the same extension and category.
 */
@available(iOSApplicationExtension 13.0, *)
open class SortmentNotificationViewController: UIViewController, UNNotificationContentExtension {
    private var carouselView: SortmentCarouselView?
    private var countdownView: SortmentCountdownView?
    private var messageId: String?

    /// Where a tapped card is handed to the app.
    private var cardSelection: SortmentCardSelection { SortmentCardSelection(bundle: .main) }

    override open func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
    }

    open func didReceive(_ notification: UNNotification) {
        let content = notification.request.content
        let userInfo = content.userInfo
        messageId = SortmentPushContent.messageId(userInfo)
        // The push's buttons, set here because the category is shared by every message.
        extensionContext?.notificationActions = SortmentPushContent.buttons(userInfo).map {
            UNNotificationAction(identifier: $0.id, title: $0.label, options: [.foreground])
        }
        carouselView?.removeFromSuperview()
        carouselView = nil
        countdownView?.removeFromSuperview()
        countdownView = nil
        if let countdown = SortmentPushContent.countdown(userInfo) {
            show(countdown, attachment: content.attachments.first)
            return
        }
        guard let carousel = SortmentPushContent.carousel(userInfo) else { return }
        let carouselView = SortmentCarouselView(cards: carousel.cards, attachments: content.attachments)
        carouselView.onTap = { [weak self] card in self?.open(card) }
        carouselView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(carouselView)
        NSLayoutConstraint.activate([
            carouselView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            carouselView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            carouselView.topAnchor.constraint(equalTo: view.topAnchor),
        ])
        self.carouselView = carouselView
        updateSize()
    }

    /// A button tap goes on to the app, which handles it like any Sortment button.
    open func didReceive(_ response: UNNotificationResponse, completionHandler completion: @escaping (UNNotificationContentExtensionResponseOption) -> Void) {
        completion(.dismissAndForwardAction)
    }

    override open func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateSize()
    }

    private func show(_ countdown: SortmentCountdown, attachment: UNNotificationAttachment?) {
        let countdownView = SortmentCountdownView(countdown: countdown, attachment: attachment)
        countdownView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(countdownView)
        NSLayoutConstraint.activate([
            countdownView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            countdownView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            countdownView.topAnchor.constraint(equalTo: view.topAnchor),
        ])
        self.countdownView = countdownView
        updateSize()
    }

    private func updateSize() {
        let width = view.bounds.width > 0 ? view.bounds.width : UIScreen.main.bounds.width
        let height: CGFloat
        if let carouselView = carouselView {
            height = carouselView.height(forWidth: width)
        } else if let countdownView = countdownView {
            height = countdownView.height(forWidth: width)
        } else {
            return
        }
        if preferredContentSize.height != height {
            preferredContentSize = CGSize(width: width, height: height)
        }
    }

    private func open(_ card: SortmentCarouselCard) {
        if let messageId = messageId { cardSelection.record(cardId: card.id, messageId: messageId) }
        extensionContext?.performNotificationDefaultAction()
    }
}
#endif
