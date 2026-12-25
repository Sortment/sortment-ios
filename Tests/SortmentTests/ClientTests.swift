import XCTest
@testable import Sortment

private let key = "srt_pk_test"
private let host = "https://api.example.com"

final class ClientTests: XCTestCase {
    private var platform: FakePlatform!
    private var transport: FakeTransport { platform.fakeTransport }

    override func setUp() {
        platform = FakePlatform()
    }

    private func client(_ options: SortmentOptions = SortmentOptions(apiHost: host), app: AppInfo? = AppInfo(version: "1.0.0", build: "1")) -> SortmentClient {
        let client = SortmentClient(platform: platform)
        XCTAssertTrue(client.start(writeKey: key, options: options, app: app))
        return client
    }

    private func quiet(flushAt: Int = 20, maxRetries: Int = 10, consent: ConsentState = .granted) -> SortmentOptions {
        SortmentOptions(apiHost: host, flushAt: flushAt, maxRetries: maxRetries, autoCapture: .none, defaultConsent: consent)
    }

    private func events(_ client: SortmentClient) -> [String?] {
        client.queued().map { $0["event"]?.string ?? $0["type"]?.string }
    }

    private func srtKeys() -> [String] { platform.memory.values.keys.filter { $0.hasPrefix("srt:") } }

    func testRefusesSecretKeysAndBadHosts() {
        XCTAssertFalse(SortmentClient(platform: platform).start(writeKey: "srt_secret", options: SortmentOptions(), app: nil))
        XCTAssertFalse(SortmentClient(platform: platform).start(writeKey: key, options: SortmentOptions(apiHost: "ftp://x"), app: nil))
        XCTAssertFalse(SortmentClient(platform: platform).start(writeKey: " ", options: SortmentOptions(), app: nil))
        XCTAssertEqual(platform.errors.count, 3)
    }

    func testSendsMessagesInTheShapeTheServerExpects() throws {
        let client = client()
        client.identify("user-1", traits: ["plan": "pro", "password": "x"], userHash: nil)
        client.track("Added to cart", properties: ["sku": "TSHIRT-01", "price": 25])
        client.screen("Home", properties: [:])
        client.alias("user-2", previousId: nil)

        let messages = client.queued()
        XCTAssertEqual(events(client), ["session_started", "app_installed", "identify", "Added to cart", "screen", "alias"])
        let identify = messages[2]
        XCTAssertEqual(identify["type"], "identify")
        XCTAssertEqual(identify["userId"], "user-1")
        XCTAssertEqual(identify["traits"], ["plan": "pro", "password": "[redacted]"])
        XCTAssertNotNil(identify["anonymousId"]?.nonEmptyString)
        XCTAssertEqual(identify["timestamp"], "2023-11-14T22:13:20.000Z")
        let context = try XCTUnwrap(identify["context"]?.object)
        XCTAssertEqual(context["library"], ["name": "sortment-ios", "version": "0.2.1"])
        XCTAssertEqual(context["os"], ["name": "ios", "version": "26.5"])
        XCTAssertEqual(context["app"], ["version": "1.0.0", "build": "1"])
        XCTAssertEqual(context["screen"], ["width": 402, "height": 874])
        XCTAssertEqual(context["locale"], "en-US")
        XCTAssertEqual(context["timezone"], "Asia/Kolkata")
        XCTAssertNotNil(context["sessionId"]?.nonEmptyString)

        let track = messages[3]
        XCTAssertEqual(track["type"], "track")
        XCTAssertEqual(track["properties"], ["sku": "TSHIRT-01", "price": 25])
        XCTAssertEqual(track["userId"], "user-1")
        XCTAssertEqual(messages[4]["name"], "Home")
        XCTAssertEqual(messages[5]["userId"], "user-2")
        XCTAssertEqual(messages[5]["previousId"], "user-1")
        XCTAssertEqual(Set(messages.compactMap { $0["messageId"]?.string }).count, messages.count)
    }

    func testBatchesByCountAndIntervalKeepsFailuresAndDropsPermanentRejections() {
        let client = client(quiet(flushAt: 3))
        client.track("a", properties: [:])
        client.track("b", properties: [:])
        XCTAssertTrue(transport.pending.isEmpty)
        client.track("c", properties: [:])
        XCTAssertEqual(transport.pending.count, 1)
        let first = transport.pending[0]
        XCTAssertEqual(first.request.url, "\(host)/api/v1/srt/sdk/batch")
        XCTAssertEqual(first.request.headers["Authorization"], "Bearer \(key)")
        XCTAssertEqual(first.events, ["a", "b", "c"])
        XCTAssertNotNil(first.body["sentAt"].string)

        // Offline: kept, retried with backoff (1-2 s, then 2-4 s).
        transport.fail()
        XCTAssertEqual(client.queued().count, 3)
        platform.clock.advance(2000)
        XCTAssertEqual(transport.pending.count, 1)
        transport.respond(500, "")
        XCTAssertEqual(client.queued().count, 3)
        platform.clock.advance(4000)
        transport.respond()
        XCTAssertEqual(client.queued().count, 0)

        // The interval sends what is left.
        client.track("d", properties: [:])
        platform.clock.advance(9999)
        XCTAssertTrue(transport.pending.isEmpty)
        platform.clock.advance(1)
        XCTAssertEqual(transport.pending.first?.events, ["d"])
        // A bad key won't get better by retrying.
        transport.respond(401, #"{"error":"bad key"}"#)
        XCTAssertEqual(client.queued().count, 0)
        XCTAssertTrue(platform.errors.contains { $0.contains("HTTP 401") })
    }

    func testDropsEventsAfterTooManyFailedSendsAndOversizedOnesAtOnce() {
        let client = client(quiet(maxRetries: 2))
        client.track("big", properties: ["blob": .string(String(repeating: "x", count: 40000))])
        XCTAssertEqual(client.queued().count, 0)
        client.track("a", properties: [:])
        client.flush(nil)
        transport.fail()
        platform.clock.advance(60000)
        transport.fail()
        XCTAssertEqual(client.queued().count, 0)
    }

    func testKeepsBatchesUnderTheServersSizeLimit() {
        let client = client(quiet(flushAt: 100))
        for index in 0..<30 { client.track("e\(index)", properties: ["blob": .string(String(repeating: "x", count: 25000))]) }
        client.flush(nil)
        XCTAssertEqual(transport.pending.count, 1)
        let batch = transport.pending[0]
        XCTAssertLessThanOrEqual(byteLength(batch.request.body!), 480 * 1024)
        XCTAssertTrue((15...19).contains(batch.batch.count))
    }

    func testLogsMessagesTheServerRejected() {
        let client = client(quiet())
        client.track("a", properties: [:])
        client.flush(nil)
        transport.respond(200, #"{"status":"ok","results":{"results":[{"index":0,"messageId":"m1","status":"rejected","error":"bad"}]}}"#)
        XCTAssertTrue(platform.errors.contains("Event m1 was rejected: bad"))
    }

    func testSurvivesRestartsThroughStorage() {
        let first = client(quiet())
        first.identify("user-1", traits: [:], userHash: nil)
        first.track("offline", properties: [:])
        let anonymousId = first.anonymousId()
        first.destroy()

        let second = SortmentClient(platform: platform)
        second.start(writeKey: key, options: quiet(), app: nil)
        XCTAssertEqual(second.currentUserId(), "user-1")
        XCTAssertEqual(second.anonymousId(), anonymousId)
        // Left-over events are sent on start.
        XCTAssertEqual(transport.pending.first?.events, ["identify", "offline"])
    }

    func testHoldsEventsWhileConsentIsPendingAndForgetsEverythingOnDenial() {
        let client = client(quiet(consent: .pending))
        client.track("before", properties: [:])
        XCTAssertEqual(client.queued().count, 0)
        XCTAssertTrue(srtKeys().isEmpty, "nothing written before consent")
        client.setConsent(true)
        XCTAssertEqual(events(client), ["before"])
        XCTAssertFalse(srtKeys().isEmpty)

        client.setConsent(false)
        XCTAssertEqual(client.queued().count, 0)
        client.track("after", properties: [:])
        XCTAssertEqual(client.queued().count, 0)
        XCTAssertTrue(srtKeys().isEmpty)
        XCTAssertEqual(platform.memory.values["srt-consent:state"], #""denied""#)
    }

    func testStartsANewSessionAfterInactivityAndKeepsCampaignPerSession() throws {
        let client = client(SortmentOptions(apiHost: host, autoCapture: AutoCapture(appLifecycle: false)))
        client.deepLinkOpened("myapp://shop?utm_source=mail&token=secret")
        client.track("a", properties: [:])
        let messages = client.queued()
        XCTAssertEqual(events(client), ["session_started", "deep_link_opened", "a"])
        XCTAssertEqual(messages[1]["properties"], ["url": "myapp://shop?utm_source=mail&token=%5Bredacted%5D"])
        XCTAssertEqual(messages[2]["context"]?["campaign"], ["source": "mail"])

        transport.autoRespond = { _ in HttpResponse(status: 200, body: FakeTransport.okBody) }
        platform.clock.advance(31 * 60000)
        client.track("b", properties: [:])
        let later = client.queued()
        XCTAssertEqual(events(client), ["session_started", "b"])
        XCTAssertEqual(later[1]["context"]?["campaign"], .null)
        XCTAssertNotEqual(messages[2]["context"]?["sessionId"], later[1]["context"]?["sessionId"])
    }

    func testRecordsInstallOnceAndUpdatesWhenTheVersionChanges() {
        let noSessions = SortmentOptions(apiHost: host, autoCapture: AutoCapture(sessions: false))
        let first = client(noSessions, app: AppInfo(version: "1.0.0", build: "1"))
        XCTAssertEqual(events(first), ["app_installed"])
        first.appOpened(fromBackground: false)
        first.appBackgrounded()
        first.appOpened(fromBackground: true)
        XCTAssertEqual(events(first), ["app_installed", "app_opened", "app_backgrounded", "app_opened"])
        XCTAssertEqual(first.queued()[3]["properties"], ["version": "1.0.0", "build": "1", "fromBackground": true])
        transport.autoRespond = { _ in HttpResponse(status: 200, body: FakeTransport.okBody) }
        first.flush(nil)
        first.destroy()

        let same = client(noSessions, app: AppInfo(version: "1.0.0", build: "1"))
        XCTAssertEqual(events(same), [])
        same.destroy()

        let updated = client(noSessions, app: AppInfo(version: "1.1.0", build: "2"))
        XCTAssertEqual(events(updated), ["app_updated"])
        XCTAssertEqual(updated.queued()[0]["properties"], ["version": "1.1.0", "build": "2", "previousVersion": "1.0.0", "previousBuild": "1"])
    }

    func testResetForgetsTheUserAndStartsOver() {
        let client = client(quiet())
        client.identify("user-1", traits: ["plan": "pro"], userHash: "hash")
        let anonymousId = client.anonymousId()
        client.reset()
        XCTAssertNil(client.currentUserId())
        XCTAssertNotEqual(client.anonymousId(), anonymousId)
        client.identify("user-1", traits: ["age": 3], userHash: nil)
        XCTAssertEqual(client.queued().last?["traits"], ["age": 3])
    }

    func testCallsBeforeStartRunOnceItHas() {
        let client = SortmentClient(platform: platform)
        client.track("early", properties: [:])
        client.start(writeKey: key, options: quiet(), app: nil)
        XCTAssertEqual(events(client), ["early"])
    }

    func testRegistersPushTokensForTheCurrentUser() {
        let client = client(quiet())
        client.setPushToken(PushToken(provider: .apns, token: "apns-token"))
        let register = transport.next()
        XCTAssertEqual(register.request.url, "\(host)/api/v1/srt/sdk/push/devices")
        let body = register.body
        XCTAssertEqual(body["provider"], "apns")
        XCTAssertEqual(body["platform"], "ios")
        XCTAssertEqual(body["token"], "apns-token")
        XCTAssertEqual(body["enabled"], true)
        XCTAssertEqual(body["userId"], .null)
        XCTAssertEqual(body["appVersion"], "1.0.0")
        XCTAssertEqual(body["sdkName"], "sortment-ios")
        XCTAssertEqual(body["sdkVersion"], .string(sdkVersion))
        XCTAssertEqual(body["capabilities"], [])
        XCTAssertEqual(body["osVersion"], "26.5")
        XCTAssertEqual(body["deviceManufacturer"], "Apple")
        XCTAssertEqual(body["deviceModel"], "iPhone18,1")
        register.respond(200, "{}")

        client.identify("user-1", traits: [:], userHash: nil)
        let reRegister = pushRequests().first!
        XCTAssertEqual(reRegister.body["userId"], "user-1")
        transport.pending.removeAll()
        reRegister.respond(200, "{}")

        client.disablePush()
        XCTAssertEqual(transport.next().body["enabled"], false)
    }

    private func pushRequests() -> [FakeTransport.Pending] {
        transport.pending.filter { $0.request.url.hasSuffix("/push/devices") }
    }

    /// Answers the one push registration on its way; returns its body.
    @discardableResult
    private func answerPush(_ status: Int = 200, file: StaticString = #filePath, line: UInt = #line) -> JSON {
        let requests = pushRequests()
        XCTAssertEqual(requests.count, 1, file: file, line: line)
        guard let request = requests.first else { return .null }
        transport.pending.removeAll { $0 === request }
        request.respond(status, "{}")
        return request.body
    }

    func testSendsOnePushRegistrationAtATimeSoTheLatestUserAndOptOutLandLast() {
        let client = client(quiet())
        client.setPushToken(PushToken(provider: .apns, token: "apns-token"))
        answerPush()

        // Logout while user-1's registration is slow: it must not land after the logout's.
        client.identify("user-1", traits: [:], userHash: nil)
        client.reset()
        XCTAssertEqual(pushRequests().count, 1)
        XCTAssertEqual(answerPush()["userId"], "user-1")
        let afterReset = answerPush()
        XCTAssertEqual(afterReset["userId"], .null)
        XCTAssertEqual(afterReset["anonymousId"].string, client.anonymousId())
        XCTAssertTrue(pushRequests().isEmpty)

        // Account switch: user-2's registration is sent only once user-1's is done.
        client.identify("user-1", traits: [:], userHash: nil)
        client.identify("user-2", traits: [:], userHash: nil)
        XCTAssertEqual(answerPush()["userId"], "user-1")
        XCTAssertEqual(answerPush()["userId"], "user-2")
        XCTAssertTrue(pushRequests().isEmpty)

        // Disabling while a registration is on its way: the disable goes last.
        client.identify("user-3", traits: [:], userHash: nil)
        client.disablePush()
        XCTAssertEqual(answerPush()["enabled"], true)
        let disable = answerPush()
        XCTAssertEqual(disable["enabled"], false)
        XCTAssertEqual(disable["userId"], "user-3")
        XCTAssertTrue(pushRequests().isEmpty)
        // Nothing left to register for the next user.
        client.identify("user-4", traits: [:], userHash: nil)
        XCTAssertTrue(pushRequests().isEmpty)
    }

    func testRetriesAPushDisableUntilTheServerConfirmsItAcrossRestarts() {
        let token = PushToken(provider: .apns, token: "apns-token")
        let first = client(quiet())
        first.setPushToken(token)
        answerPush()

        first.disablePush()
        let request = pushRequests()[0]
        transport.pending.removeAll { $0 === request }
        request.completion(.failure(TransportError.failed("offline")))
        XCTAssertTrue(platform.memory.values.keys.contains { $0.hasSuffix(":push_disable") })
        // Retried with backoff: 1 s, then 2 s.
        platform.clock.advance(999)
        XCTAssertTrue(pushRequests().isEmpty)
        platform.clock.advance(1)
        XCTAssertEqual(answerPush(503)["enabled"], false)
        platform.clock.advance(2000)
        XCTAssertEqual(pushRequests().count, 1)

        // The app is killed before the server answers.
        first.destroy()
        transport.pending.removeAll()

        let second = SortmentClient(platform: platform)
        XCTAssertTrue(second.start(writeKey: key, options: quiet(), app: nil))
        XCTAssertEqual(pushRequests().count, 1)
        // Registering on launch and identifying don't undo the opt-out.
        second.setPushToken(token)
        second.identify("user-1", traits: [:], userHash: nil)
        XCTAssertEqual(answerPush()["enabled"], false)
        XCTAssertTrue(pushRequests().isEmpty)
        XCTAssertFalse(platform.memory.values.keys.contains { $0.hasSuffix(":push_disable") })

        // Once confirmed, registering again turns push back on.
        second.setPushToken(token)
        let enable = answerPush()
        XCTAssertEqual(enable["enabled"], true)
        XCTAssertEqual(enable["userId"], "user-1")
    }

    func testKeepsTheRetryDelayWhenNewEventsReachTheBatchSize() {
        let client = client(quiet(flushAt: 3))
        client.track("a", properties: [:])
        client.track("b", properties: [:])
        client.track("c", properties: [:])
        transport.fail()

        // Still three or more queued: no send before the backoff (1-2 s) is over.
        client.track("d", properties: [:])
        client.track("e", properties: [:])
        platform.clock.advance(999)
        XCTAssertTrue(transport.pending.isEmpty)
        XCTAssertEqual(client.queued().count, 5)

        platform.clock.advance(1001)
        XCTAssertEqual(transport.pending.first?.events, ["a", "b", "c"])
        transport.respond()
        XCTAssertEqual(transport.pending.first?.events, ["d", "e"])
        transport.respond()
        XCTAssertEqual(client.queued().count, 0)
    }

    func testCountsEachNotificationOpenOnce() {
        let client = client(quiet())
        let data: JSON = ["sortmentMessageId": "s1", "campaignUuid": "c1", "url": ""]
        XCTAssertTrue(client.trackPushOpened(data))
        XCTAssertTrue(client.trackPushOpened(data))
        XCTAssertFalse(client.trackPushOpened(["title": "other"]))
        XCTAssertEqual(events(client), ["push_opened"])
        XCTAssertEqual(client.queued()[0]["properties"], ["sortmentMessageId": "s1", "campaignUuid": "c1", "journeyUuid": nil, "url": nil])
    }

    func testIgnoresTheSilentUninstallCheck() {
        let client = client(quiet())
        // What the backend sends (silentPush.ts).
        let silent: JSON = ["aps": ["content-available": 1], "sortmentSilent": "1"]
        XCTAssertTrue(isSortmentSilentPush(silent))
        XCTAssertTrue(isSortmentSilentPush(["data": ["sortmentSilent": "1"]]))
        XCTAssertFalse(isSortmentSilentPush(["sortmentMessageId": "s1"]))
        XCTAssertTrue(Sortment.isSilentPush(userInfo: ["aps": ["content-available": 1], "sortmentSilent": "1"]))
        XCTAssertNil(readSortmentPushData(silent))
        XCTAssertFalse(client.trackPushReceived(silent))
        XCTAssertFalse(client.trackPushOpened(silent))
        XCTAssertEqual(client.queued().count, 0)
    }

    func testCountsEachReceivedAndDismissedNotificationOnceWithoutItsLink() {
        let client = client(quiet())
        let data: JSON = ["sortmentMessageId": "s1", "campaignUuid": "c1", "url": "shop://home"]
        XCTAssertTrue(client.trackPushReceived(data))
        XCTAssertTrue(client.trackPushReceived(data))
        XCTAssertTrue(client.trackPushDismissed(data))
        XCTAssertTrue(client.trackPushDismissed(data))
        XCTAssertFalse(client.trackPushReceived(["title": "other"]))
        XCTAssertFalse(client.trackPushDismissed(["title": "other"]))
        XCTAssertEqual(events(client), ["push_received", "push_dismissed"])
        XCTAssertNil(client.queued()[0]["properties"]?["url"].string)
        XCTAssertEqual(client.queued()[1]["properties"]?["campaignUuid"], "c1")
    }

    func testSendsWhatTheExtensionSawArriveWhenTheAppStarts() {
        platform.receivedPushes["group.shop"] = [
            ["sortmentMessageId": "s1", "campaignUuid": "c1", "receivedAt": "2023-11-14T22:00:00.000Z"],
        ]
        var options = quiet()
        options.appGroup = "group.shop"
        let client = client(options)
        XCTAssertEqual(events(client), ["push_received"])
        XCTAssertEqual(client.queued()[0]["properties"]?["receivedAt"], "2023-11-14T22:00:00.000Z")
        XCTAssertEqual(client.queued()[0]["properties"]?["campaignUuid"], "c1")
        XCTAssertTrue(platform.receivedPushes.isEmpty)
    }

    func testReportsAPermissionChangeWithTheLastPushOnTheNextOpen() {
        let client = client(quiet())
        // The first read only records the permission.
        XCTAssertEqual(events(client), [])
        client.trackPushReceived(["sortmentMessageId": "s1", "campaignUuid": "c1", "journeyUuid": "j1"], receivedAt: "2023-11-14T22:00:00.000Z")
        client.appOpened(fromBackground: true)
        XCTAssertEqual(events(client), ["push_received"])

        platform.permission = "denied"
        client.appOpened(fromBackground: true)
        XCTAssertEqual(events(client), ["push_received", "push_permission_changed"])
        XCTAssertEqual(client.queued()[1]["properties"], [
            "previous": "granted", "current": "denied", "lastSortmentMessageId": "s1",
            "lastCampaignUuid": "c1", "lastJourneyUuid": "j1", "lastPushAt": "2023-11-14T22:00:00.000Z",
        ])

        // Remembered across launches: no change on the next start.
        let again = SortmentClient(platform: platform)
        XCTAssertTrue(again.start(writeKey: key, options: quiet(), app: AppInfo(version: "1.0.0", build: "1")))
        XCTAssertEqual(events(again).filter { $0 == "push_permission_changed" }.count, events(client).filter { $0 == "push_permission_changed" }.count)
    }

    func testRecordsTheButtonTappedWithTheOpen() {
        let client = client(quiet())
        client.trackPushOpened(["sortmentMessageId": "s3", "url": "shop://home"], actionId: "buy")
        XCTAssertEqual(client.queued()[0]["properties"]?["actionId"], "buy")
        client.trackPushOpened(["sortmentMessageId": "s4", "url": "shop://home"], card: ("mat", 1))
        XCTAssertEqual(client.queued()[1]["properties"]?["cardId"], "mat")
        XCTAssertEqual(client.queued()[1]["properties"]?["cardIndex"], .int(1))
        XCTAssertEqual(client.queued()[0]["properties"]?["url"], "shop://home")
    }

    func testSaysItDrawsRichPushOnlyWhenTheAppHasANotificationServiceExtension() {
        platform.pushCapabilities = ["rich_push_v1"]
        let client = client(quiet())
        client.setPushToken(PushToken(provider: .apns, token: "apns-token"))
        XCTAssertEqual(transport.next().body["capabilities"], ["rich_push_v1"])
    }
}
