import Sortment
import SortmentExtension
import SwiftUI
import UserNotifications

/// A small shop that tracks events and shows in-app messages, all configured in Sortment.
struct ContentView: View {
    @ObservedObject var shop: Shop
    @State private var input = "sample-user-1"

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Sortment shop").font(.title2.bold())
                if (Bundle.main.infoDictionary?["SortmentKey"] as? String ?? "").isEmpty {
                    Text("Set SORTMENT_KEY in Example/Config.xcconfig").foregroundColor(.red)
                }
                if let user = shop.userId {
                    switch shop.screen {
                    case .home: home(user)
                    case .checkout: checkout
                    }
                } else {
                    signIn
                }
                if !shop.status.isEmpty {
                    Text(shop.status).font(.subheadline).foregroundColor(.secondary)
                }
            }
            .padding(16)
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
    }

    private var signIn: some View {
        Group {
            Text("Sign in").font(.headline)
            TextField("User id", text: $input)
                .textFieldStyle(.roundedBorder)
                .autocapitalization(.none)
                .accessibilityIdentifier("user-id")
            action("Sign in", id: "sign-in") {
                let id = input.trimmingCharacters(in: .whitespaces)
                if !id.isEmpty { shop.signIn(id) }
            }
        }
    }

    private func home(_ user: String) -> some View {
        Group {
            Text("Home").font(.headline)
            SortmentPlacement("home_top_banner")
            Text("Signed in as \(user)").font(.subheadline).foregroundColor(.secondary)
            action("Add to cart", id: "add-to-cart") {
                Sortment.track("Added to cart", properties: ["sku": "TSHIRT-01", "price": 25])
                shop.status = "Tracked \"Added to cart\"."
            }
            action("Go to checkout", id: "checkout") { shop.show(.checkout) }
            action("Simulate a Sortment notification", id: "simulate-push", run: simulateNotification)
            action("Sign out", id: "sign-out") { shop.signOut() }
        }
    }

    private var checkout: some View {
        Group {
            Text("Checkout").font(.headline)
            // Modals and toasts of this placement show over the screen.
            SortmentPlacement("checkout_modal")
            Text("1 × T-shirt, $25").font(.subheadline).foregroundColor(.secondary)
            action("Back to home", id: "home") { shop.show(.home) }
        }
    }

    private func action(_ label: String, id: String, run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Text(label).bold().frame(maxWidth: .infinity).padding(14)
        }
        .foregroundColor(.white)
        .background(Color(red: 0.07, green: 0.09, blue: 0.15))
        .cornerRadius(8)
        .accessibilityIdentifier(id)
    }

    /**
     A local notification with what a Sortment push carries: a link, an image
     and two buttons, to try them without APNs. The simulator doesn't run
     Notification Service Extensions for `simctl push`, so the app runs the
     same `SortmentNotificationService` on it before scheduling it. Real
     pushes need an APNs key in Sortment: see the README.
     */
    private func simulateNotification() {
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else {
                DispatchQueue.main.async { shop.status = "Notifications are off for this app." }
                return
            }
            let id = "simulated-\(Int(Date().timeIntervalSince1970 * 1000))"
            let buttons = #"[{"id":"checkout","label":"Check out","url":"sortmentexample://checkout"},{"id":"later","label":"Later","url":null}]"#
            let data: [String: Any] = [
                "sortmentMessageId": id,
                "campaignUuid": "",
                "journeyUuid": "",
                "url": "sortmentexample://home",
                "sortmentButtons": buttons,
            ]
            let content = UNMutableNotificationContent()
            content.title = "Your cart is waiting"
            content.body = "Tap to go home, or check out"
            // The shape Sortment sends: the data at the top and under `body`.
            content.userInfo = data.merging(["body": data, "imageUrl": "https://picsum.photos/id/237/600/300.jpg"]) { $1 }
            let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
            let service = SortmentNotificationService()
            service.didReceive(request) { rich in
                let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 3, repeats: false)
                _ = service
                center.add(UNNotificationRequest(identifier: id, content: rich, trigger: trigger)) { error in
                    let images = rich.attachments.count
                    DispatchQueue.main.async {
                        shop.status = error.map { "Couldn't schedule it: \($0.localizedDescription)" }
                            ?? "Notification in 3 s (\(images) image): put the app in the background to see it."
                    }
                }
            }
        }
    }
}
