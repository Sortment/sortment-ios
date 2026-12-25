import Sortment
import SwiftUI
import UserNotifications

/// Where links from messages and notifications lead: `sortmentexample://checkout`.
enum Screen {
    case home, checkout

    init?(url: URL) {
        switch url.host {
        case "checkout": self = .checkout
        case "home": self = .home
        default: return nil
        }
    }

    var name: String { self == .home ? "Home" : "Checkout" }
}

final class Shop: ObservableObject {
    static let shared = Shop()

    @Published var userId = UserDefaults.standard.string(forKey: "user")
    @Published var screen = Screen.home
    @Published var status = ""

    func signIn(_ id: String) {
        Sortment.identify(id, traits: ["plan": "pro"])
        UserDefaults.standard.set(id, forKey: "user")
        userId = id
        show(.home)
    }

    func signOut() {
        Sortment.reset()
        UserDefaults.standard.removeObject(forKey: "user")
        userId = nil
        status = ""
        screen = .home
    }

    func show(_ next: Screen) {
        screen = next
        Sortment.screen(next.name)
    }

    func open(_ url: URL) {
        Sortment.openURL(url)
        if userId != nil, let next = Screen(url: url) { show(next) }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_: UIApplication, didFinishLaunchingWithOptions _: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        let info = Bundle.main.infoDictionary ?? [:]
        Sortment.start(
            writeKey: info["SortmentKey"] as? String ?? "",
            options: SortmentOptions(apiHost: info["SortmentHost"] as? String ?? "https://chat.sortment.com", debug: true)
        )
        UNUserNotificationCenter.current().delegate = self
        if Shop.shared.userId != nil { Sortment.screen(Shop.shared.screen.name) }
        return true
    }

    func application(_: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        Sortment.setPushToken(deviceToken: deviceToken)
    }

    func userNotificationCenter(
        _: UNUserNotificationCenter,
        willPresent _: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    func userNotificationCenter(
        _: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        // Records the open (with the button tapped, if any), then opens its link:
        // sortmentexample:// links come back through onOpenURL below.
        Sortment.handleNotificationResponse(response)
        completionHandler()
    }
}

@main
struct SortmentExampleApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @ObservedObject private var shop = Shop.shared

    var body: some Scene {
        WindowGroup {
            ContentView(shop: shop)
                .onOpenURL { shop.open($0) }
        }
    }
}
