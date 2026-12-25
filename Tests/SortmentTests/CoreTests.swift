import XCTest
@testable import Sortment

final class CoreTests: XCTestCase {
    func testJsonRoundTripsNestedValuesAndEscapesStrings() {
        let value: JSON = [
            "s": "quote \" slash \\ line\n tab\t \u{01} é 😀",
            "i": 42,
            "d": 1.5,
            "whole": 3.0,
            "b": true,
            "n": nil,
            "list": [1, "two", ["three": 3]],
        ]
        let text = value.serialized()
        XCTAssertTrue(text.contains(#""whole":3"#))
        XCTAssertTrue(text.contains("\\u0001"))
        // Whole doubles are written as integers.
        var expected = value.object!
        expected["whole"] = 3
        XCTAssertEqual(JSON.parse(text), .object(expected))
        XCTAssertEqual(JSON.double(.nan).serialized(), "null")
        XCTAssertNil(JSON.parse(#"{"a":"#))
        XCTAssertEqual(JSON.parse(#"{"a":"\u00e9"}"#), ["a": "é"])
    }

    func testJsonKeepsBooleansAndNumbersApart() {
        XCTAssertEqual(JSON(any: true), .bool(true))
        XCTAssertEqual(JSON(any: 1), .int(1))
        XCTAssertEqual(JSON(any: 0), .int(0))
        XCTAssertEqual(JSON(any: NSNumber(value: true)), .bool(true))
        XCTAssertEqual(JSON(any: NSNumber(value: 1)), .int(1))
        XCTAssertEqual(JSON(any: NSNumber(value: 1.5)), .double(1.5))
        XCTAssertEqual(JSON(any: ["flag": false, "n": 1] as [String: Any]), ["flag": false, "n": 1])
        XCTAssertEqual(JSON(any: 2.5), .double(2.5))
        XCTAssertEqual(JSON(any: Float(0.5)), .double(0.5))
        let optional: String? = nil
        XCTAssertEqual(JSON(any: optional as Any), .null)
        XCTAssertEqual(JSON(any: Optional("x") as Any), .string("x"))
        XCTAssertEqual(JSON.parse(#"{"t":true,"o":1,"z":0}"#), ["t": true, "o": 1, "z": 0])
        XCTAssertEqual(JSON(any: ["d": Date(timeIntervalSince1970: 1_700_000_000)]), ["d": "2023-11-14T22:13:20.000Z"])
    }

    func testEventsGoToTheProductionHostByDefault() {
        XCTAssertEqual(SortmentOptions().apiHost, "https://chat.sortment.com")
    }

    func testDestinationIdsMatchTheWebAndReactNativeSdks() {
        // Values from the TypeScript implementation.
        XCTAssertEqual(destinationId(apiHost: "https://app.sortment.com/", writeKey: "srt_pk_test"), "dc9e3de8")
        XCTAssertEqual(destinationId(apiHost: "http://10.0.2.2:8090", writeKey: "srt_pk_ünï"), "55838060")
    }

    func testTimestampsAreIsoUtcWithMilliseconds() {
        XCTAssertEqual(isoTimestamp(Date(timeIntervalSince1970: 1_700_000_000)), "2023-11-14T22:13:20.000Z")
    }

    func testReplacesObjectsTooDeepToCheckAndDropsUrlCredentials() {
        let masker = Masker(enabled: true, extraKeys: [])
        var deep = JSON.object(["password": .string("DEEPSECRET"), "apiKey": .string("DEEPAPIKEY")])
        for _ in 0..<11 { deep = .object(["level": deep]) }
        let masked = "\(masker.maskObject(["payload": deep, "plan": .object(["tier": .string("pro")])]))"
        XCTAssertFalse(masked.contains("DEEPSECRET"))
        XCTAssertFalse(masked.contains("DEEPAPIKEY"))
        XCTAssertTrue(masked.contains("pro"))

        XCTAssertEqual(masker.maskUrl("https://alice:URLPASS@shop.example.com/account"), "https://shop.example.com/account")
        XCTAssertEqual(
            masker.maskUrl("https://bob:REFERRERPASS@ref.example.com/p?token=abc&q=1"),
            "https://ref.example.com/p?token=%5Bredacted%5D&q=1"
        )
        XCTAssertEqual(stripUserInfo("myapp://user:pw@open/product"), "myapp://open/product")
        XCTAssertEqual(masker.maskUrl("https://shop.example.com/u/@alice?e=a@b.c"), "https://shop.example.com/u/@alice?e=a@b.c")
        XCTAssertEqual(Masker(enabled: false, extraKeys: []).maskUrl("https://a:b@x.example/"), "https://a:b@x.example/")
    }

    func testMasksSensitiveKeysAtAnyDepth() {
        let masker = Masker(enabled: true, extraKeys: ["Employee_ID"])
        let masked = masker.maskObject([
            "password": "x",
            "userPassword": "x",
            "api_key": "x",
            "accessToken": "x",
            "pin": "1234",
            "shipping": "fast",
            "creditCardNumber": "4111",
            "employee_id": "7",
            "nested": ["otp": "1", "list": [["cvv": "123", "ok": 1]]],
            "spinner": "kept",
        ])
        let hidden = JSON.string(redacted)
        XCTAssertEqual(masked["password"], hidden)
        XCTAssertEqual(masked["userPassword"], hidden)
        XCTAssertEqual(masked["api_key"], hidden)
        XCTAssertEqual(masked["accessToken"], hidden)
        XCTAssertEqual(masked["pin"], hidden)
        XCTAssertEqual(masked["shipping"], "fast")
        XCTAssertEqual(masked["spinner"], "kept")
        XCTAssertEqual(masked["creditCardNumber"], hidden)
        XCTAssertEqual(masked["employee_id"], hidden)
        XCTAssertEqual(masked["nested"], ["otp": hidden, "list": [["cvv": hidden, "ok": 1]]])

        XCTAssertEqual(Masker(enabled: false, extraKeys: []).maskObject(["password": "x"])["password"], "x")
    }

    func testMasksSensitiveParametersInLinks() {
        let masker = Masker(enabled: true, extraKeys: [])
        XCTAssertEqual(masker.maskUrl("myapp://reset?token=abc&utm_source=mail"), "myapp://reset?token=%5Bredacted%5D&utm_source=mail")
        XCTAssertEqual(masker.maskUrl("https://a.com/cb#access_token=abc&state=1"), "https://a.com/cb#access_token=%5Bredacted%5D&state=1")
        XCTAssertEqual(masker.maskUrl("https://a.com/#/reset?code=1&otp=9"), "https://a.com/#/reset?code=1&otp=%5Bredacted%5D")
        XCTAssertEqual(masker.maskUrl("https://a.com/#section"), "https://a.com/#section")
    }

    func testReadsUtmParametersFromDeepLinks() {
        XCTAssertEqual(
            campaignFromUrl("myapp://shop?utm_source=newsletter&utm_medium=email&utm_campaign=spring+sale&gclid=g1&x=1#utm_term=no"),
            ["source": "newsletter", "medium": "email", "name": "spring sale", "gclid": "g1"]
        )
        XCTAssertNil(campaignFromUrl("myapp://shop?x=1"))
        XCTAssertNil(campaignFromUrl("myapp://shop"))
        XCTAssertEqual(campaignFromUrl("a://b?utm_source=\(String(repeating: "x", count: 300))")?["source"]?.string?.count, 255)
    }

    func testOnlyOpensWebLinksAndAppLinks() {
        XCTAssertEqual(safeLink(" https://a.com "), "https://a.com")
        XCTAssertEqual(safeLink("myapp://checkout"), "myapp://checkout")
        XCTAssertNil(safeLink("javascript:alert(1)"))
        XCTAssertNil(safeLink("JavaScript:alert(1)"))
        XCTAssertNil(safeLink("data:text/html,x"))
        XCTAssertNil(safeLink("file:///etc/hosts"))
        XCTAssertNil(safeLink("/relative"))
        XCTAssertNil(safeLink(nil))
        XCTAssertEqual(safeImage("https://img.com/a.png"), "https://img.com/a.png")
        XCTAssertNil(safeImage("http://img.com/a.png"))
    }

    static let goodMessage: [String: JSON] = [
        "messageId": "m1",
        "type": "modal",
        "placementKey": "checkout_modal",
        "title": "Hi",
        "body": "There",
        "imageUrl": nil,
        "ctas": [["label": "Go", "url": "myapp://go"], ["label": "Later", "url": nil]],
        "url": nil,
        "dismissible": true,
        "maxImpressions": 2,
        "campaignUuid": "c1",
        "journeyUuid": nil,
    ]

    func testReadsInAppMessagesAndSkipsOnesItCannotShow() throws {
        let good = Self.goodMessage
        let message = try XCTUnwrap(toInAppMessage(.object(good)))
        XCTAssertEqual(message.type, .modal)
        XCTAssertEqual(message.maxImpressions, 2)
        XCTAssertEqual(message.ctas, [InAppCta(label: "Go", url: "myapp://go"), InAppCta(label: "Later", url: nil)])
        XCTAssertNil(toInAppMessage(.object(good.merging(["type": "popup"]) { $1 })))
        XCTAssertNil(toInAppMessage(.object(good.merging(["ctas": [["label": 1]]]) { $1 })))
        var noDismissible = good
        noDismissible["dismissible"] = nil
        XCTAssertNil(toInAppMessage(.object(noDismissible)))

        let body: JSON = ["status": "ok", "results": ["messages": [.object(good), ["x": 1]]]]
        XCTAssertEqual(try readInAppResponse(HttpResponse(status: 200, body: body.serialized())).map { $0.messageId }, ["m1"])
        XCTAssertThrowsError(try readInAppResponse(HttpResponse(status: 401, body: #"{"error":{"message":"userHash is required"}}"#))) { error in
            XCTAssertEqual("\(error)", #"failed("In-app request failed (HTTP 401): userHash is required")"#)
        }
    }

    func testReadsSortmentFieldsOfNotificationData() {
        XCTAssertEqual(
            readSortmentPushData(["sortmentMessageId": "s1", "campaignUuid": "c1", "journeyUuid": "", "url": ""]),
            ["sortmentMessageId": "s1", "campaignUuid": "c1", "journeyUuid": nil, "url": nil]
        )
        // The APNs payload Sortment sends: the data at the top and under `body`.
        let apns: JSON = ["aps": ["alert": ["title": "Hi"]], "body": ["sortmentMessageId": "s2", "url": "myapp://x"]]
        XCTAssertEqual(readSortmentPushData(apns)?["sortmentMessageId"], "s2")
        XCTAssertEqual(readSortmentPushData(["data": ["sortmentMessageId": "s3"]])?["sortmentMessageId"], "s3")
        XCTAssertNil(readSortmentPushData(["title": "Not ours"]))
        XCTAssertNil(readSortmentPushData(["sortmentMessageId": ""]))
    }

    func testFormatsApnsTokensAsHex() {
        XCTAssertEqual(hexToken(Data([0x00, 0xAB, 0x10, 0xFF])), "00ab10ff")
    }

    func testSendsTheAppsOwnWebLinksToTheAppAndEverythingElseToTheSystem() {
        let hosts = ["shop.example.com", "*.example.org"]
        func route(_ link: String) -> LinkRoute { linkRoute(URL(string: link)!, universalLinkHosts: hosts) }
        XCTAssertEqual(route("https://shop.example.com/p/1"), .universalLink)
        XCTAssertEqual(route("https://SHOP.example.com/p/1"), .universalLink)
        XCTAssertEqual(route("https://example.org/a"), .universalLink)
        XCTAssertEqual(route("https://m.example.org/a"), .universalLink)
        XCTAssertEqual(route("https://example.com/p/1"), .system)
        XCTAssertEqual(route("https://evil-example.org/a"), .system)
        XCTAssertEqual(route("myapp://cart/42"), .system)
        XCTAssertEqual(linkRoute(URL(string: "https://shop.example.com")!, universalLinkHosts: []), .system)
    }

    func testFollowsOnlyLinksWithAScheme() {
        XCTAssertEqual(followableLink(" myapp://cart "), URL(string: "myapp://cart"))
        XCTAssertNotNil(followableLink("https://shop.example.com/p/1"))
        XCTAssertNil(followableLink(""))
        XCTAssertNil(followableLink("/marketplace/1"))
        XCTAssertNil(followableLink("javascript:alert(1)"))
        XCTAssertNil(followableLink("file:///etc/hosts"))
    }

    func testFindsANotificationServiceExtensionAmongTheAppsPlugIns() throws {
        let app = FileManager.default.temporaryDirectory.appendingPathComponent("SortmentTest-\(UUID().uuidString).app")
        defer { try? FileManager.default.removeItem(at: app) }
        func addPlugIn(_ name: String, point: String) throws {
            let appex = app.appendingPathComponent("PlugIns/\(name).appex")
            try FileManager.default.createDirectory(at: appex, withIntermediateDirectories: true)
            let info: [String: Any] = ["CFBundleIdentifier": "com.example.\(name)", "NSExtension": ["NSExtensionPointIdentifier": point]]
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: appex.appendingPathComponent("Info.plist"))
        }
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        XCTAssertFalse(hasNotificationServiceExtension(Bundle(url: app)!))
        try addPlugIn("Widget", point: "com.apple.widgetkit-extension")
        XCTAssertFalse(hasNotificationServiceExtension(Bundle(url: app)!))
        try addPlugIn("NotificationService", point: "com.apple.usernotifications.service")
        XCTAssertTrue(hasNotificationServiceExtension(Bundle(url: app)!))
    }

    func testSaysCarouselOnlyWithAContentExtensionForSortmentsCategory() throws {
        let app = FileManager.default.temporaryDirectory.appendingPathComponent("SortmentTest-\(UUID().uuidString).app")
        defer { try? FileManager.default.removeItem(at: app) }
        func addPlugIn(_ name: String, point: String, category: Any?) throws {
            let appex = app.appendingPathComponent("PlugIns/\(name).appex")
            try FileManager.default.createDirectory(at: appex, withIntermediateDirectories: true)
            var ext: [String: Any] = ["NSExtensionPointIdentifier": point]
            if let category = category { ext["NSExtensionAttributes"] = ["UNNotificationExtensionCategory": category] }
            let info: [String: Any] = ["CFBundleIdentifier": "com.example.\(name)", "NSExtension": ext]
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: appex.appendingPathComponent("Info.plist"))
        }
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try addPlugIn("Other", point: "com.apple.usernotifications.content-extension", category: "myapp.match")
        XCTAssertEqual(appPushCapabilities(Bundle(url: app)!), [])
        try addPlugIn("NotificationService", point: "com.apple.usernotifications.service", category: nil)
        XCTAssertEqual(appPushCapabilities(Bundle(url: app)!), ["rich_push_v1"])
        try addPlugIn("NotificationContent", point: "com.apple.usernotifications.content-extension", category: ["myapp.match", "sortment.content"])
        XCTAssertEqual(appPushCapabilities(Bundle(url: app)!), ["rich_push_v1", "carousel_v1", "countdown_v1"])
    }
}
