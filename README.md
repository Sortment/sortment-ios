# Sortment iOS SDK

Sends events from iOS apps to Sortment, registers devices for push
notifications and shows in-app messages. Same events and behaviour as the web,
React Native and Android SDKs.

- `track`, `identify`, `screen`, `alias`, kept on the device and sent in
  batches, with retries, so nothing is lost offline or when the app is killed.
- Recorded by itself: `app_installed`, `app_updated`, `app_opened`,
  `app_backgrounded` and `session_started`; `deep_link_opened` (with UTM
  parameters as the campaign) and `push_opened` with one call each.
- Values of keys that look sensitive (`password`, `token`, `cardNumber`, `otp`,
  …) are replaced with `[redacted]` before they leave the device, at any
  depth (objects nested more than 10 levels deep are replaced whole), and
  also in deep links. User names and passwords in URLs are removed.
- Toasts, banners and modals drawn natively with UIKit, themed to the app, for
  UIKit and SwiftUI.
- No dependencies: Foundation and UIKit only, iOS 13+.

## Install

Swift Package Manager, from `https://github.com/Sortment/sortment-ios`. In
Xcode: File → Add Package Dependencies…, paste the URL, choose "Up to Next
Major Version" from 0.2.1 and add the `Sortment` product to the app target. Or
in `Package.swift`:

```swift
.package(url: "https://github.com/Sortment/sortment-ios", from: "0.2.1")
// …
.product(name: "Sortment", package: "sortment-ios")
```

## Start

Create a **publishable** key (`srt_pk_…`) in Sortment under Settings → Event
sources. Leave its allowed origins empty: apps have no web origin. Never ship a
secret key in an app; the SDK refuses them.

```swift
import Sortment

func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
    Sortment.start(writeKey: "srt_pk_…")
    return true
}
```

SwiftUI apps call it from an `UIApplicationDelegateAdaptor` delegate. Every
other call can be made from any thread, even before `start`.

```swift
// When the user signs in. Earlier anonymous events stay linked to them.
Sortment.identify("user-42", traits: ["plan": "pro", "email": "a@b.com"])

Sortment.track("Added to cart", properties: ["sku": "TSHIRT-01", "price": 25])
Sortment.screen("Checkout")

// When the user signs out: a new anonymous id and session.
Sortment.reset()
```

### Options

```swift
Sortment.start(
    writeKey: "srt_pk_…",
    options: SortmentOptions(
        apiHost: "https://chat.sortment.com",
        flushIntervalSeconds: 10,          // send after this long…
        flushAt: 20,                       // …or once this many events wait
        autoCapture: AutoCapture(deepLinks: false),   // or .none
        sessionTimeoutMinutes: 30,
        defaultConsent: .pending,          // wait for setConsent
        sensitiveFields: ["employee_id"],  // more keys to redact
        debug: true                        // logs, subsystem com.sortment.sdk
    )
)
```

The app's version and build are read from its Info.plist.

### Consent

With `defaultConsent: .pending` nothing is stored or sent until the user
chooses. Events from before that wait in memory.

```swift
Sortment.setConsent(true)   // sends the waiting events
Sortment.setConsent(false)  // drops queued events and removes the SDK's data
```

The choice is remembered across launches.

### Deep links

Pass the links the app is opened with to the SDK: they are recorded as
`deep_link_opened`, and their UTM parameters become the campaign of the session.

```swift
// SwiftUI
.onOpenURL { url in Sortment.openURL(url) }

// UIKit: application(_:open:options:) or scene(_:openURLContexts:)
Sortment.openURL(url)
```

## Push notifications

Sortment sends iOS pushes through APNs. Upload the APNs key in Sortment, turn
on the Push Notifications capability, then register the token after the user
allows notifications:

```swift
func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
    Sortment.setPushToken(deviceToken: deviceToken)
}
```

Apps that send iOS pushes through Firebase pass the FCM token instead:
`Sortment.setPushToken(PushToken(provider: .fcm, token: fcmToken))`.

The token follows the user: `identify` and `reset` update it. Stop pushes to
the device with `Sortment.disablePush()`. The SDK keeps retrying the disable,
across restarts, until Sortment confirms it; until then `setPushToken` with the
same token is ignored, so registering on launch can't undo the opt-out.

**Opens.** Hand taps to the SDK in the notification center delegate. It
records `push_opened`, then opens the link: the tapped button's, or the
notification's own for a tap on the notification.

```swift
func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {
    Sortment.handleNotificationResponse(response)   // false for other senders' notifications
    completionHandler()
}
```

A button tap adds `actionId`, the button's id, to `push_opened`. A button
without a link just opens the app. Each notification counts, and its link
opens, once. The link opens once the app is active, so a tap that launches
the app works too. Pass `followLink: false` if your app opens the link itself.
`Sortment.trackPushOpened(userInfo:)` does the same for a tap on the
notification when you only have its `userInfo`.

**Images and buttons.** iOS shows a notification's image and buttons only
through a Notification Service Extension. Add one, and the SDK tells Sortment
this device can show them; without one, Sortment leaves the buttons off.

1. In Xcode, File → New → Target… → Notification Service Extension. Its
   deployment target must be iOS 13 or later.
2. Add the `SortmentExtension` product of this package to the extension
   target (the app target keeps `Sortment`).
3. Replace the generated `NotificationService.swift` with:

   ```swift
   import SortmentExtension

   class NotificationService: SortmentNotificationService {}
   ```

For a Sortment notification it downloads the image (https only, up to 20
seconds; the text alone is shown if it fails) and registers the message's
buttons under their own category, keeping your app's categories. Other
notifications are delivered unchanged. To handle those too, override
`didReceive(_:withContentHandler:)` and call `super` for Sortment's.

**Badges.** A badge set to a number in Sortment is applied by iOS. A "+1"
badge is counted on the device by the extension, which needs an App Group
shared with the app: add the same App Groups capability (e.g.
`group.com.example.shop`) to both targets and set `SortmentAppGroup` to it in
both Info.plists. Without one, a +1 badge leaves the badge as it is. Clear
the badge, and the count, when the user has seen what it counted:

```swift
Sortment.resetBadge()   // e.g. in sceneDidBecomeActive
```

**Received, dismissed and permission changes.** The SDK records these for
Sortment notifications, so Engagement Analytics can show them per campaign:

- `push_received`: the extension notes each Sortment notification it sees,
  and the app sends them the next time it starts or comes to the
  foreground, with `receivedAt`. The extension runs in its own process, so
  the two share them through an App Group. Add the same App Groups
  capability (e.g. `group.com.example.shop`) to both targets and set
  `SortmentAppGroup` to it in both Info.plists. (Or pass
  `SortmentOptions(appGroup:)` and override
  `SortmentNotificationService.appGroup`.)

  Without the extension iOS gives the app no sign that a notification
  arrived, so there is no `push_received`. To record notifications shown
  while the app is open, call `Sortment.trackPushReceived(userInfo:)` in
  `userNotificationCenter(_:willPresent:withCompletionHandler:)`.
- `push_dismissed`: when the user clears a Sortment notification.
  `handleNotificationResponse` records it. iOS reports this only for
  notifications whose category asks for it, which the extension sets up, so
  it needs the extension too.
- `push_permission_changed`: the SDK reads the notification permission
  (`granted`, `provisional`, `denied` or `not_determined`) on start and each
  time the app comes to the foreground, and sends the previous and current
  state when it changed, with the last Sortment notification received or
  opened. Sortment credits a turn-off to that notification's campaign if it
  arrived within the day before. A change made while the app is closed is
  seen on the next open.

Uninstalls can't be seen on the device: Sortment records them when Apple
reports the token as no longer valid on the next send.

**Carousels.** A carousel push has 2 to 10 cards, each with an image, a
title, a short text and its own link, swiped sideways when the notification
is expanded (long press). iOS draws it only through a Notification Content
Extension. Add one, and the SDK tells Sortment this device can show carousels
(`carousel_v1`); without one, Sortment sends the push with the first card's
image and link only.

1. Add the Notification Service Extension above: it downloads every card's
   image before the notification shows.
2. In Xcode, File → New → Target… → Notification Content Extension
   (iOS 13 or later). Add the `SortmentContentExtension` product to it, and
   replace the generated view controller with:

   ```swift
   import SortmentContentExtension

   class NotificationViewController: SortmentNotificationViewController {}
   ```

   Delete the generated storyboard, and in the extension's Info.plist, under
   `NSExtension`, remove `NSExtensionMainStoryboard` and set:

   ```xml
   <key>NSExtensionPrincipalClass</key>
   <string>$(PRODUCT_MODULE_NAME).NotificationViewController</string>
   <key>NSExtensionAttributes</key>
   <dict>
       <key>UNNotificationExtensionCategory</key>
       <string>sortment.content</string>
       <key>UNNotificationExtensionUserInteractionEnabled</key>
       <true/>
       <key>UNNotificationExtensionInitialContentSizeRatio</key>
       <real>0.7</real>
   </dict>
   ```

   If your app has its own content extension, add `sortment.content` to its
   categories (an array) and hand Sortment's notifications to a
   `SortmentNotificationViewController` instead.
3. So taps count per card, give the app and the content extension the same
   App Group as the service extension (Signing & Capabilities → App Groups)
   and name it in each Info.plist:

   ```xml
   <key>SortmentAppGroup</key>
   <string>group.com.example.app</string>
   ```

Tapping a card opens the app with the card's link (or the push's own, if the
card has none) through `handleNotificationResponse`, which records
`push_opened` with `cardId` and `cardIndex`. Without the App Group a card tap
opens the push's own link and counts as a plain open. The push's buttons show
under the cards. iOS has no auto-play: a carousel set to auto-play on Android
is swiped on iPhones.

**Countdowns.** A countdown push counts down to an end time, such as the end
of a sale or a person's cart expiry. iOS can't redraw a notification banner,
so the Service Extension writes the time left under the message when the push
arrives ("Ends in 2 hr, 15 min, at 20:00", in the phone's language and time
zone). The content extension above shows a live timer, ticking every second,
when the notification is expanded, and at the end it shows the template's
ended title and text (or "Ended"). iOS has no way to remove a delivered
notification at a set time, so a template set to remove the notification at
the end shows "Ended" on iPhones. The same content extension and
`sortment.content` category draw carousels and countdowns: with it the SDK
reports `countdown_v1` too. Without it, Sortment writes the end time into the
message itself, in the template's time zone. Sortment never sends a countdown
push after its end time, and sets `apns-expiration` to the end time so Apple
drops one still waiting. Live Activities are not used yet.

**Links.** Links from notifications and in-app messages open like this:

1. Your link handler, if you set one and it returns true:

   ```swift
   Sortment.setLinkHandler { url in
       router.open(url)   // return false to let the SDK open it
   }
   ```

2. Links to your app's universal link hosts go to your app, through
   `scene(_:continue:)` or `application(_:continue:restorationHandler:)`.
   iOS would open them in Safari, because your app is the one opening them.
   List the hosts from your Associated Domains:

   ```swift
   Sortment.start(writeKey: "srt_pk_…", options: SortmentOptions(universalLinkHosts: ["shop.example.com"]))
   ```

3. Every other link goes to `UIApplication.open`. Your own custom scheme
   (`myapp://cart`) comes back to `application(_:open:options:)`,
   `scene(_:openURLContexts:)` or SwiftUI's `onOpenURL`; web links open in
   Safari or the app they belong to.

### Uninstall tracking

Once a day Sortment sends each device that got no push that day a silent
background push (`content-available`, no alert, `sortmentSilent: "1"`).
Apple refuses the token of an uninstalled app, so Sortment can switch the
device off and mark the person `app_uninstalled`. Nothing is shown and no
event is recorded. With the remote-notification background mode the app
wakes for it in `application(_:didReceiveRemoteNotification:fetchCompletionHandler:)`:
skip it there.

```swift
if Sortment.isSilentPush(userInfo: userInfo) {
    completionHandler(.noData)
    return
}
```

## In-app messages

Messages are set up in Sortment for a **placement**, a named spot in the app
such as `home_top_banner`. Show a placement where its messages belong:

```swift
// SwiftUI
SortmentPlacement("home_top_banner")

// UIKit
stack.addArrangedSubview(SortmentPlacementView(placement: "home_top_banner"))
```

Banners show inside the view; toasts and modals of placements on screen show
in a window over the app. The view takes no space when there is nothing to
show. Without a view, `let hide = Sortment.showPlacement("checkout_modal")`
and call `hide()` when the screen goes away.

Messages need an identified user. The SDK looks for new ones when a placement
appears, when the user changes, when the app becomes active, a few seconds
after events (they may start a journey) and every 5 minutes while the app is
open (`InAppOptions(pollIntervalSeconds: …)`, 0 for never). It records
`in_app_impression`, `in_app_click` and `in_app_dismiss`, and respects each
message's view limit.

Theme them:

```swift
SortmentOptions(
    inApp: InAppOptions(
        theme: InAppTheme(accentColor: 0x4F46E5, cornerRadius: 16, fontName: "Avenir Next"),
        closeLabel: NSLocalizedString("Close", comment: "")
    )
)
```

Links open with `UIApplication.open`: web links and the app's own deep links.
`javascript:`, `file:`, `data:` and similar links are never opened, and images
load over https only.

With **identity verification** on in Sortment, pass the user's hash, computed
on your server:

```swift
Sortment.identify("user-42", traits: traits, userHash: hashFromYourServer)
```

To draw messages yourself:

```swift
Sortment.getInAppMessages(placementKey: "home_top_banner") { messages in
    // Show them, then record what happened:
    Sortment.trackInApp(message, action: .impression)
}
```

## Example app

`Example/` is a small SwiftUI shop: sign in, track events, banners on Home, a
modal on Checkout, a Notification Service Extension, and a simulated Sortment
notification with an image and two buttons to try them.

1. Copy `Example/Config.example.xcconfig` to `Example/Config.xcconfig` (not
   committed) and set the key and host. The simulator reaches your Mac at
   `http://localhost:8090`.
2. Open `Example/SortmentExample.xcodeproj` and run it on a simulator.

The project is generated from `Example/project.yml` with
[XcodeGen](https://github.com/yonaskolb/XcodeGen): run `xcodegen generate` in
`Example/` after changing it.

To try a real push payload on the simulator:

```bash
xcrun simctl push booted com.sortment.example.ios payload.json
```

with `{"aps": {"alert": {"title": "Hi"}}, "sortmentMessageId": "m1", "url": "sortmentexample://checkout"}`.
The simulator doesn't run Notification Service Extensions for `simctl push`,
so such a push shows no image or buttons; the simulated notification runs
`SortmentNotificationService` in the app instead. Real pushes on a device go
through the extension.

## Development

```bash
swift test    # unit tests, on macOS
xcodebuild -project Example/SortmentExample.xcodeproj -scheme SortmentExample -destination 'generic/platform=iOS Simulator' build
```

## Releasing

Swift Package Manager installs from version tags of a repository with
`Package.swift` at its root, so releases go to the mirror
[Sortment/sortment-ios](https://github.com/Sortment/sortment-ios), not this
monorepo.

1. Bump `sdkVersion` in `Sources/Sortment/Core/Context.swift` (and the version
   in `Tests/SortmentTests/ClientTests.swift` and the install instructions
   above), and merge it into `prod2`.
2. Tag that commit on `prod2` and push the tag:

   ```bash
   git tag ios-sdk-v0.2.1 origin/prod2
   git push origin ios-sdk-v0.2.1
   ```

`.github/workflows/publish-ios-sdk.yml` then checks that the tag matches
`sdkVersion` and runs the tests. It then commits `packages/sdk-ios` as it is at
the tag onto the mirror's `main` and tags that commit `0.2.1`: one commit per
release, without the monorepo's history. Customer apps pick the version up from
that tag. A published tag is never moved, and the workflow refuses a version
the mirror already has: fix a bad release with a new version.

The workflow needs the repository secret `IOS_SDK_PUSH_TOKEN`: a classic
personal access token with only the `public_repo` scope, from an account that
can push to the mirror (the organization disables deploy keys and fine-grained
tokens). It expires, so renew it before then. Never edit the mirror by hand,
because the next release is committed on top of its `main`.
