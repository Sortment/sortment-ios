import UserNotifications
import XCTest
@testable import SortmentExtension

final class CountdownTests: XCTestCase {
    /// 24 Dec 2026, 14:30 UTC.
    private let end = Date(timeIntervalSince1970: 1_798_122_600)
    private let utc = TimeZone(identifier: "UTC")!
    private let english = Locale(identifier: "en_US_POSIX")

    private func push(_ countdown: Any) -> [AnyHashable: Any] {
        [
            "aps": ["alert": ["title": "Flash sale", "body": "50% off"], "category": "sortment.content", "mutable-content": 1],
            "sortmentMessageId": "m1",
            "sortmentCountdown": countdown,
            "body": ["sortmentMessageId": "m1"],
        ]
    }

    func testReadsTheCountdownSortmentSends() {
        let replace = SortmentPushContent.countdown(push(#"{"end":1798122600,"remove":false,"title":"Sale over","body":"See what's new"}"#))
        XCTAssertEqual(replace, SortmentCountdown(endsAt: end, removeAtEnd: false, endedTitle: "Sale over", endedBody: "See what's new"))
        let remove = SortmentPushContent.countdown(push(["end": 1_798_122_600, "remove": true, "title": "x"]))
        XCTAssertEqual(remove, SortmentCountdown(endsAt: end, removeAtEnd: true, endedTitle: nil, endedBody: nil))
    }

    func testLeavesOutACountdownItCantRead() {
        XCTAssertNil(SortmentPushContent.countdown(push(#"{"end":"soon"}"#)))
        XCTAssertNil(SortmentPushContent.countdown(push(#"{"end":0}"#)))
        XCTAssertNil(SortmentPushContent.countdown(push("not json")))
        XCTAssertNil(SortmentPushContent.countdown(["sortmentCountdown": #"{"end":1798122600}"#]))
    }

    func testACarouselWins() {
        var info = push(#"{"end":1798122600}"#)
        info["sortmentCarousel"] = #"{"cards":[{"id":"a","title":"A","image":"https://x.example/a.png"},{"id":"b","title":"B","image":"https://x.example/b.png"}]}"#
        XCTAssertNil(SortmentPushContent.countdown(info))
    }

    func testWritesTheTimeLeft() {
        let countdown = SortmentCountdown(endsAt: end, removeAtEnd: false, endedTitle: nil, endedBody: nil)
        // Newer ICU puts a narrow no-break space before AM/PM.
        func plain(_ text: String?) -> String? { text?.replacingOccurrences(of: "\u{202F}", with: " ") }
        let line = plain(countdown.endsLine(now: end.addingTimeInterval(-(2 * 3600 + 15 * 60)), locale: english, timeZone: utc))
        XCTAssertEqual(line?.hasPrefix("Ends in 2"), true)
        XCTAssertEqual(line?.contains("15"), true)
        XCTAssertEqual(line?.hasSuffix(", at 2:30 PM"), true, line ?? "")
        let far = plain(countdown.endsLine(now: end.addingTimeInterval(-3 * 24 * 3600), locale: english, timeZone: utc))
        XCTAssertEqual(far, "Ends Dec 24 at 2:30 PM")
        XCTAssertNil(countdown.endsLine(now: end, locale: english, timeZone: utc))
    }

    func testTimerText() {
        XCTAssertEqual(SortmentCountdown.timerText(3725), "1:02:05")
        XCTAssertEqual(SortmentCountdown.timerText(725), "12:05")
        XCTAssertEqual(SortmentCountdown.timerText(0.2), "00:01")
        XCTAssertEqual(SortmentCountdown.timerText(-5), "00:00")
    }

    func testTheServiceExtensionWritesTheLineOrTheEndedText() {
        let countdown = SortmentCountdown(endsAt: end, removeAtEnd: false, endedTitle: "Sale over", endedBody: "See what's new")
        let running = UNMutableNotificationContent()
        running.title = "Flash sale"
        running.body = "50% off"
        SortmentNotificationService.write(countdown, into: running, now: end.addingTimeInterval(-600))
        XCTAssertEqual(running.title, "Flash sale")
        XCTAssertTrue(running.body.hasPrefix("50% off\nEnds in 10"))

        let late = UNMutableNotificationContent()
        late.title = "Flash sale"
        late.body = "50% off"
        SortmentNotificationService.write(countdown, into: late, now: end.addingTimeInterval(5))
        XCTAssertEqual(late.title, "Sale over")
        XCTAssertEqual(late.body, "See what's new")
    }
}
