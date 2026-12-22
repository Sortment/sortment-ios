import XCTest
@testable import SortmentExtension

final class CarouselTests: XCTestCase {
    private let cardsJson = #"{"autoPlay":true,"cards":[{"id":"mat","title":"Yoga mat","body":"Non-slip","image":"https://cdn.example.com/mat.jpg","url":"shop://mat"},{"id":"block","title":"Yoga block","body":"","image":"https://cdn.example.com/block.jpg","url":null}]}"#

    func testReadsTheCardsSortmentSends() {
        let info: [AnyHashable: Any] = [
            "aps": ["alert": ["title": "t", "body": "b"], "category": "sortment.content", "mutable-content": 1],
            "sortmentMessageId": "m1",
            "sortmentCarousel": cardsJson,
            "body": ["sortmentMessageId": "m1"],
        ]
        let carousel = SortmentPushContent.carousel(info)
        XCTAssertEqual(carousel?.autoPlay, true)
        XCTAssertEqual(carousel?.cards, [
            SortmentCarouselCard(id: "mat", title: "Yoga mat", body: "Non-slip", imageUrl: URL(string: "https://cdn.example.com/mat.jpg")!, url: "shop://mat"),
            SortmentCarouselCard(id: "block", title: "Yoga block", body: nil, imageUrl: URL(string: "https://cdn.example.com/block.jpg")!, url: nil),
        ])
        XCTAssertEqual(carousel?.cards.first?.attachmentId, "sortment-card-mat")
    }

    func testLeavesOutBadCardsAndNeedsTwo() {
        let raw = #"{"cards":[{"id":"a","title":"A","image":"https://x.example/a.png"},{"id":"a","title":"Again","image":"https://x.example/b.png"},{"id":"b","title":"B","image":"http://x.example/b.png"},{"id":"c","title":" ","image":"https://x.example/c.png"},{"id":"d","title":"D","image":"https://x.example/d.png"}]}"#
        let carousel = SortmentPushContent.carousel(["sortmentMessageId": "m", "sortmentCarousel": raw])
        XCTAssertEqual(carousel?.cards.map(\.id), ["a", "d"])
        XCTAssertEqual(carousel?.autoPlay, false)
        let one = #"{"cards":[{"id":"a","title":"A","image":"https://x.example/a.png"}]}"#
        XCTAssertNil(SortmentPushContent.carousel(["sortmentMessageId": "m", "sortmentCarousel": one]))
        XCTAssertNil(SortmentPushContent.carousel(["sortmentMessageId": "m", "sortmentCarousel": "not json"]))
        // Another sender's push.
        XCTAssertNil(SortmentPushContent.carousel(["sortmentCarousel": cardsJson]))
    }

    func testHandsTheTappedCardToTheAppOnce() {
        let suite = "SortmentCarouselTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)
        defer { defaults?.removePersistentDomain(forName: suite) }
        let selection = SortmentCardSelection(defaults: defaults)
        XCTAssertTrue(selection.isAvailable)
        selection.record(cardId: "mat", messageId: "m1")
        XCTAssertEqual(selection.take(messageId: "m1"), "mat")
        XCTAssertNil(selection.take(messageId: "m1"))
        XCTAssertFalse(SortmentCardSelection(defaults: nil).isAvailable)
        XCTAssertNil(SortmentCardSelection(defaults: nil).take(messageId: "m1"))
    }
}
