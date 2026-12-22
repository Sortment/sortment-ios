import XCTest
@testable import SortmentExtension

final class PushContentTests: XCTestCase {
    private let buttonsJson = #"[{"id":"buy","label":"Buy now","url":"shop://cart/1"},{"id":"later","label":"Later","url":null}]"#

    func testReadsButtonsSortmentSendsDirectlyAndThroughFirebase() {
        // Sortment's own APNs payload: keys at the top and under `body`.
        let apns: [AnyHashable: Any] = [
            "aps": ["alert": ["title": "t", "body": "b"], "category": "sortment.m1", "mutable-content": 1],
            "sortmentMessageId": "m1",
            "sortmentButtons": buttonsJson,
            "imageUrl": "https://cdn.example.com/a.png",
            "body": ["sortmentMessageId": "m1", "sortmentButtons": buttonsJson],
        ]
        let expected = [
            SortmentPushButton(id: "buy", label: "Buy now", url: "shop://cart/1"),
            SortmentPushButton(id: "later", label: "Later", url: nil),
        ]
        XCTAssertEqual(SortmentPushContent.buttons(apns), expected)
        XCTAssertEqual(SortmentPushContent.imageUrl(apns), URL(string: "https://cdn.example.com/a.png"))
        XCTAssertEqual(SortmentPushContent.category(apns, current: "sortment.m1"), "sortment.m1")

        // Through Firebase: data at the top, the image in fcm_options.
        let fcm: [AnyHashable: Any] = [
            "aps": ["alert": ["title": "t", "body": "b"], "mutable-content": 1],
            "sortmentMessageId": "m2",
            "sortmentButtons": buttonsJson,
            "fcm_options": ["image": "https://cdn.example.com/b.jpg"],
        ]
        XCTAssertEqual(SortmentPushContent.buttons(fcm), expected)
        XCTAssertEqual(SortmentPushContent.imageUrl(fcm), URL(string: "https://cdn.example.com/b.jpg"))
        XCTAssertEqual(SortmentPushContent.category(fcm, current: ""), "sortment.m2")
    }

    func testLeavesOutBadButtonsAndKeepsAtMostThree() {
        let raw = #"[{"id":"a","label":"A"},{"id":"a","label":"Again"},{"id":"","label":"No id"},{"id":"b","label":" "},{"id":"c","label":"C"},{"id":"d","label":"D"},{"id":"e","label":"E"}]"#
        let info: [AnyHashable: Any] = ["sortmentMessageId": "m", "sortmentButtons": raw]
        XCTAssertEqual(SortmentPushContent.buttons(info).map(\.id), ["a", "c", "d"])
        XCTAssertEqual(SortmentPushContent.buttons(["sortmentMessageId": "m", "sortmentButtons": "not json"]), [])
    }

    func testIgnoresOtherSendersAndNonHttpsImages() {
        let other: [AnyHashable: Any] = ["aps": ["alert": "hi"], "sortmentButtons": buttonsJson, "imageUrl": "https://x.example/a.png"]
        XCTAssertNil(SortmentPushContent.messageId(other))
        XCTAssertEqual(SortmentPushContent.buttons(other), [])
        XCTAssertNil(SortmentPushContent.category(other, current: ""))
        XCTAssertNil(SortmentPushContent.imageUrl(["sortmentMessageId": "m", "imageUrl": "http://x.example/a.png"]))
        XCTAssertNil(SortmentPushContent.imageUrl(["sortmentMessageId": "m", "imageUrl": NSNull()]))
    }

    func testNamesTheImageFileSoIosKnowsItsType() {
        let url = URL(string: "https://cdn.example.com/image")!
        XCTAssertEqual(SortmentNotificationService.imageExtension(mimeType: "image/png", url: url), "png")
        XCTAssertEqual(SortmentNotificationService.imageExtension(mimeType: "image/jpeg", url: url), "jpg")
        XCTAssertEqual(SortmentNotificationService.imageExtension(mimeType: nil, url: URL(string: "https://c.example/x.GIF")!), "gif")
        XCTAssertNil(SortmentNotificationService.imageExtension(mimeType: "text/html", url: url))
    }

    func testKeepsReceivedSortmentPushesUntilTheAppTakesThem() {
        let defaults = UserDefaults(suiteName: "sortment.tests.received")!
        defaults.removePersistentDomain(forName: "sortment.tests.received")
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        SortmentReceivedPushes.record(["sortmentMessageId": "m1", "campaignUuid": "c1", "journeyUuid": " "], at: date, in: defaults)
        SortmentReceivedPushes.record(["aps": ["alert": "not ours"]], at: date, in: defaults)
        XCTAssertEqual(SortmentReceivedPushes.take(from: defaults), [
            ["sortmentMessageId": "m1", "campaignUuid": "c1", "receivedAt": "2023-11-14T22:13:20.000Z"],
        ])
        XCTAssertEqual(SortmentReceivedPushes.take(from: defaults), [])
    }
}
