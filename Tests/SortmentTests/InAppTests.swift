import XCTest
@testable import Sortment

final class InAppTests: XCTestCase {
    private var platform: FakePlatform!
    private var transport: FakeTransport { platform.fakeTransport }
    private var opened: [String] = []
    private var snapshot = InAppSnapshot.empty
    private var unsubscribe: (() -> Void)?

    override func setUp() {
        platform = FakePlatform()
        opened = []
        snapshot = .empty
    }

    private func message(_ id: String, type: String = "banner", placement: String = "home_top_banner", max: Int? = nil) -> JSON {
        [
            "messageId": .string(id),
            "type": .string(type),
            "placementKey": .string(placement),
            "title": .string("Title \(id)"),
            "body": "Body",
            "imageUrl": nil,
            "ctas": [["label": "Go", "url": "myapp://checkout"]],
            "url": nil,
            "dismissible": true,
            "maxImpressions": max.map { JSON.int(Int64($0)) } ?? .null,
            "campaignUuid": "c1",
            "journeyUuid": nil,
        ]
    }

    private func respondMessages(_ messages: JSON...) {
        let body: JSON = ["status": "ok", "results": ["messages": .array(messages)]]
        transport.respond(200, body.serialized())
    }

    /// Answers every in-app request with no messages; returns how many there were.
    private func answerGets() -> Int {
        let gets = transport.pending.filter { $0.request.method == "GET" }
        transport.pending.removeAll { $0.request.method == "GET" }
        gets.forEach { $0.respond(200, #"{"results":{"messages":[]}}"#) }
        return gets.count
    }

    private func client(pollSeconds: Int = 300) -> SortmentClient {
        let client = SortmentClient(platform: platform)
        client.start(
            writeKey: "srt_pk_test",
            options: SortmentOptions(apiHost: "https://api.example.com", autoCapture: .none, inApp: InAppOptions(pollIntervalSeconds: pollSeconds)),
            app: nil
        )
        client.openUrl = { [weak self] url in self?.opened.append(url) }
        unsubscribe = client.inApp.subscribe { [weak self] next in self?.snapshot = next }
        return client
    }

    private func inAppEvents(_ client: SortmentClient) -> [String] {
        client.queued().compactMap { $0["event"]?.string }.filter { $0.hasPrefix("in_app_") }
    }

    private func banners() -> [String] { snapshot.banners("home_top_banner").map { $0.messageId } }

    func testFetchesAPlacementOnlyForAnIdentifiedUser() {
        let client = client()
        client.inApp.mount("home_top_banner")
        XCTAssertTrue(transport.pending.isEmpty, "no request before identify")

        client.identify("user 1", traits: [:], userHash: "hash/1")
        XCTAssertEqual(transport.pending.count, 1)
        let request = transport.pending[0].request
        XCTAssertEqual(request.url, "https://api.example.com/api/v1/srt/sdk/in-app/messages?placement=home_top_banner&userId=user%201&userHash=hash%2F1")
        XCTAssertEqual(request.headers["Authorization"], "Bearer srt_pk_test")
        respondMessages(message("b1"), message("t1", type: "toast"), message("m1", type: "modal"), message("m2", type: "modal"))
        XCTAssertEqual(banners(), ["b1"])
        XCTAssertEqual(snapshot.toasts.map { $0.messageId }, ["t1"])
        XCTAssertEqual(snapshot.modal?.messageId, "m1")
    }

    func testRecordsImpressionsPerShowingAndClosesOnClickOrDismiss() {
        let client = client()
        client.identify("u1", traits: [:], userHash: nil)
        client.inApp.mount("home_top_banner")
        respondMessages(message("b1"), message("b2"))
        let shown = snapshot.banners("home_top_banner")
        let b1 = shown[0]
        let b2 = shown[1]

        client.inApp.shown(b1)
        client.inApp.shown(b1)
        client.inApp.hidden(b1)
        client.inApp.hidden(b1)
        client.inApp.shown(b1)
        XCTAssertEqual(inAppEvents(client), ["in_app_impression", "in_app_impression"])
        XCTAssertEqual(client.queued().last?["properties"], ["messageId": "b1", "placementKey": "home_top_banner", "campaignUuid": "c1", "journeyUuid": nil])

        client.inApp.click(b1, url: "myapp://checkout")
        XCTAssertEqual(opened, ["myapp://checkout"])
        client.inApp.click(b2, url: "javascript:alert(1)")
        XCTAssertEqual(opened, ["myapp://checkout"])
        XCTAssertEqual(banners(), [])

        // Closed messages stay closed when the server sends them again.
        transport.pending.removeAll()
        client.inApp.refresh()
        respondMessages(message("b1"), message("b2"), message("b3"))
        XCTAssertEqual(banners(), ["b3"])
        client.inApp.dismiss(snapshot.banners("home_top_banner")[0])
        XCTAssertEqual(inAppEvents(client), ["in_app_impression", "in_app_impression", "in_app_click", "in_app_click", "in_app_dismiss"])
    }

    func testRespectsTheViewLimitOnThisDevice() {
        let client = client()
        client.identify("u1", traits: [:], userHash: nil)
        client.inApp.mount("home_top_banner")
        respondMessages(message("b1", max: 1))
        let b1 = snapshot.banners("home_top_banner")[0]
        client.inApp.shown(b1)
        // On screen: stays until closed, even though the limit is used up.
        client.inApp.refresh()
        respondMessages(message("b1", max: 1))
        XCTAssertEqual(banners(), ["b1"])
        client.inApp.hidden(b1)
        client.inApp.refresh()
        respondMessages(message("b1", max: 1))
        XCTAssertEqual(banners(), [])

        var direct: [InAppMessage]?
        client.getInAppMessages("home_top_banner") { direct = $0 }
        respondMessages(message("b1", max: 1), message("b9"))
        XCTAssertEqual(direct?.map { $0.messageId }, ["b9"])
    }

    func testRefreshesAfterEventsOnReturnToTheForegroundAndOnAPoll() throws {
        let client = client(pollSeconds: 60)
        client.identify("u1", traits: [:], userHash: nil)
        client.inApp.mount("home_top_banner")
        respondMessages()

        client.track("Added to cart", properties: [:])
        client.track("Added to cart", properties: [:])
        platform.clock.advance(10000)
        transport.respond()
        platform.clock.advance(7999)
        XCTAssertEqual(answerGets(), 0)
        platform.clock.advance(1)
        XCTAssertEqual(answerGets(), 1)

        // Our own events don't trigger a check.
        client.trackInApp(try XCTUnwrap(toInAppMessage(message("x"))), .impression)
        platform.clock.advance(10000)
        transport.respond()
        platform.clock.advance(8000)
        XCTAssertEqual(answerGets(), 0)

        client.appBackgrounded()
        platform.clock.advance(60000)
        XCTAssertEqual(answerGets(), 0, "no polling in the background")
        client.appOpened(fromBackground: true)
        XCTAssertEqual(answerGets(), 1)
        platform.clock.advance(60000)
        XCTAssertEqual(answerGets(), 1)
    }

    func testNeverOverlapsFetchesAndDropsAnswersForAPreviousUser() {
        let client = client()
        client.identify("u1", traits: [:], userHash: nil)
        client.inApp.mount("home_top_banner")
        client.inApp.refresh()
        client.inApp.refresh()
        XCTAssertEqual(transport.pending.count, 1)
        client.identify("u2", traits: [:], userHash: nil)
        // u1's answer arrives after the switch: not shown.
        respondMessages(message("b1"))
        XCTAssertEqual(banners(), [])
        // One more fetch, for u2.
        XCTAssertEqual(transport.pending.count, 1)
        XCTAssertTrue(transport.pending[0].request.url.contains("userId=u2"))
        respondMessages(message("b2"))
        XCTAssertEqual(banners(), ["b2"])
    }

    func testUnmountingAPlacementHidesItsMessagesAndBadKeysAreRefused() {
        let client = client()
        client.identify("u1", traits: [:], userHash: nil)
        client.inApp.mount("home_top_banner")
        respondMessages(message("b1"))
        client.inApp.unmount("home_top_banner")
        XCTAssertEqual(banners(), [])
        XCTAssertNil(snapshot.modal)

        var result: [InAppMessage]?
        client.getInAppMessages("Home Banner") { result = $0 }
        XCTAssertEqual(result, [])
        XCTAssertTrue(platform.errors.contains { $0.contains("not a placement key") })
    }

    func testChecks8sAfterTheTriggeringEventReachedTheServerWithTheDefault10sFlush() {
        let client = client(pollSeconds: 0)
        client.identify("u1", traits: [:], userHash: nil)
        client.inApp.mount("home_top_banner")
        respondMessages()
        client.flush(nil)
        transport.respond()

        // A lone event on an empty queue.
        client.track("Added to cart", properties: [:])
        platform.clock.advance(9999)
        XCTAssertTrue(transport.pending.isEmpty, "nothing before the batch goes")
        platform.clock.advance(1)
        XCTAssertEqual(transport.pending.first?.events, ["Added to cart"])
        platform.clock.advance(8000)
        XCTAssertEqual(answerGets(), 0, "not before the event reached the server")
        transport.respond()
        platform.clock.advance(7999)
        XCTAssertEqual(answerGets(), 0)
        platform.clock.advance(1)
        XCTAssertEqual(answerGets(), 1)

        // A failed send doesn't count: the check waits for the retry to land.
        client.track("Added to cart", properties: [:])
        platform.clock.advance(10000)
        transport.fail()
        platform.clock.advance(2000)
        platform.clock.advance(8000)
        XCTAssertEqual(answerGets(), 0)
        transport.respond()
        platform.clock.advance(8000)
        XCTAssertEqual(answerGets(), 1)
    }

    func testConsentDenialClearsMessagesOnScreenAndDropsAnswersOnTheirWay() {
        let client = client()
        client.identify("u1", traits: [:], userHash: nil)
        client.inApp.mount("home_top_banner")
        respondMessages(message("b1"))
        client.inApp.shown(snapshot.banners("home_top_banner")[0])

        // Fetches started before the denial.
        client.inApp.refresh()
        var direct: [InAppMessage]?
        client.getInAppMessages("home_top_banner") { direct = $0 }
        XCTAssertEqual(transport.pending.count, 2)

        client.setConsent(false)
        XCTAssertEqual(banners(), [], "the visible message is gone")
        respondMessages(message("b1"), message("b2"))
        respondMessages(message("b2"))
        XCTAssertEqual(banners(), [])
        XCTAssertEqual(direct, [])

        // No fetching, even on a poll, until consent is granted again.
        platform.clock.advance(300_000)
        XCTAssertEqual(answerGets(), 0)

        client.setConsent(true)
        XCTAssertEqual(transport.pending.count, 1)
        XCTAssertTrue(transport.pending[0].request.url.contains("userId=u1"))
        respondMessages(message("b3"))
        XCTAssertEqual(banners(), ["b3"])
    }

    func testRemembersImpressionsAcrossRestarts() {
        let first = client()
        first.identify("u1", traits: [:], userHash: nil)
        first.trackInApp(toInAppMessage(message("b1", max: 1))!, .impression)
        first.destroy()
        transport.pending.removeAll()

        let second = client()
        // The events left over from the first launch.
        transport.respond()
        second.inApp.mount("home_top_banner")
        respondMessages(message("b1", max: 1), message("b2", max: 1))
        XCTAssertEqual(banners(), ["b2"])
    }
}
