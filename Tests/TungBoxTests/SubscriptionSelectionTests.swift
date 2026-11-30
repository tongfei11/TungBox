import AppKit
import XCTest
@testable import TungBox

final class SubscriptionSelectionTests: XCTestCase {
    func testDeletionPreservesActiveIdentityAndFallsBackToFirstUsableSubscription() {
        let profile = UUID()
        let first = Subscription(id: UUID(), name: "A", url: "https://example.com/a", profileID: profile)
        let second = Subscription(id: UUID(), name: "B", url: "https://example.com/b", profileID: UUID())
        let pending = Subscription(id: UUID(), name: "Pending", url: "https://example.com/c")
        let profiles = Set([profile, second.profileID!])
        XCTAssertEqual(SubscriptionSelection.index(activeID: second.id, subscriptions: [first, second], profileIDs: profiles), 1)
        XCTAssertEqual(SubscriptionSelection.index(activeID: second.id, subscriptions: [second], profileIDs: profiles), 0)
        XCTAssertEqual(SubscriptionSelection.index(activeID: UUID(), subscriptions: [pending, first], profileIDs: profiles), 1)
        XCTAssertNil(SubscriptionSelection.index(activeID: nil, subscriptions: [], profileIDs: profiles))
        XCTAssertNil(SubscriptionSelection.index(activeID: nil, subscriptions: [pending], profileIDs: profiles))
    }

    @MainActor
    func testCardSelectionDoesNotSwitchAndSelectedCardCanRemainInactive() throws {
        let item = MD3SubscriptionItemView(frame: NSRect(x: 0, y: 0, width: 390, height: 168))
        var selections = 0
        var switches = 0
        item.onClick = { selections += 1 }
        item.onSwitch = { switches += 1 }
        item.configure(with: Subscription(id: UUID(), name: "A", url: "https://example.com", profileID: UUID()), selected: true, active: false)
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        item.mouseDown(with: event)
        XCTAssertEqual(selections, 1)
        XCTAssertEqual(switches, 0)
        XCTAssertEqual(item.switchButton.title, "切换")
        XCTAssertTrue(item.switchButton.isEnabled)
        item.switchButton.performClick(nil)
        XCTAssertEqual(selections, 1)
        XCTAssertEqual(switches, 1)
    }

    @MainActor
    func testSwitchButtonFitsBesideExpirationAtDifferentCardWidths() {
        for width: CGFloat in [320, 390, 500] {
            let item = MD3SubscriptionItemView(frame: NSRect(x: 0, y: 0, width: width, height: 168))
            item.configure(with: Subscription(id: UUID(), name: "测试订阅", url: "https://example.com", profileID: UUID()), selected: false)
            item.layoutSubtreeIfNeeded()
            let button = item.convert(item.switchButton.bounds, from: item.switchButton)
            let expiration = item.convert(item.expireRow.bounds, from: item.expireRow)
            XCTAssertGreaterThan(button.width, 0)
            XCTAssertTrue(item.bounds.contains(button))
            XCTAssertFalse(button.intersects(expiration))
        }
    }

    @MainActor
    func testSwitchButtonUsesLatestCallbackAndReflectsActiveState() {
        let item = MD3SubscriptionItemView(frame: NSRect(x: 0, y: 0, width: 390, height: 200))
        let sub = Subscription(id: UUID(), name: "Test", url: "https://example.com/sub", profileID: UUID())
        var switches = 0
        item.configure(with: sub, selected: false)
        item.onSwitch = { switches += 1 }
        item.switchButton.performClick(nil)
        XCTAssertEqual(switches, 1)
        item.configure(with: sub, selected: false, active: true)
        XCTAssertEqual(item.switchButton.title, "使用中")
        XCTAssertFalse(item.switchButton.isEnabled)
        XCTAssertTrue(item.switchButton.isHidden)
        XCTAssertFalse(item.activeStatusLabel.isHidden)
        XCTAssertEqual(item.activeStatusLabel.textColor, MD3.success)
        item.switchButton.performClick(nil)
        XCTAssertEqual(switches, 1)
        item.configure(with: Subscription(id: UUID(), name: "Pending", url: "https://example.com"), selected: false)
        XCTAssertFalse(item.switchButton.isEnabled)
    }
}
