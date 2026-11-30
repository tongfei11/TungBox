import XCTest
@testable import TungBox

final class SubscriptionAdditionTests: XCTestCase {
    private let yaml = """
    proxies:
      - name: Test
        type: anytls
        server: example.com
        port: 443
        password: test
    proxy-groups: []
    """

    func testAdditionRejectsEmptyAndAnnouncementOnlySubscriptions() {
        for text in [#"{"outbounds":[{"type":"direct","tag":"direct"}]}"#,
                     yaml.replacingOccurrences(of: "name: Test", with: "name: 剩余流量")] {
            XCTAssertThrowsError(try SubscriptionImporter.prepareAddition(
                urlString: "https://example.com/sub", profileName: "Test",
                fetcher: { _ in (text, "test", .init()) }
            ))
        }
    }

    func testAdditionPreparesUsableConfigurationBeforeSaving() throws {
        let prepared = try SubscriptionImporter.prepareAddition(
            urlString: "https://example.com/sub", profileName: "Test",
            fetcher: { _ in (self.yaml, "ClashMeta", .init()) }
        )
        XCTAssertEqual(prepared.nodeCount, 1)
        XCTAssertEqual(prepared.userAgent, "ClashMeta")
        XCTAssertEqual(try SubscriptionImporter.extractNodes(from: prepared.config).count, 1)
    }

    func testAdditionWaitsForClashMetaAfterEmptySingBoxResponses() throws {
        var attempts: [String] = []
        let prepared = try SubscriptionImporter.prepareAddition(
            urlString: "https://example.com/sub", profileName: "Test",
            fetcher: { url in
                try SubscriptionImporter.fetchBest(urlString: url, fetcher: { _, ua in
                    attempts.append(ua)
                    return (ua.contains("mihomo") ? self.yaml : #"{"outbounds":[]}"#, nil)
                })
            }
        )
        XCTAssertEqual(attempts.count, 4)
        XCTAssertTrue(prepared.userAgent.contains("mihomo"))
        XCTAssertEqual(prepared.nodeCount, 1)
    }

    @MainActor
    func testProcessingPreventsDuplicateConfirmAndDismissalIsImmediate() {
        let dialog = MD3Dialog(title: "Test", message: "Test", customView: nil)
        var confirms = 0
        dialog.onConfirm = { confirms += 1 }
        dialog.setProcessing(true, message: "检查中")
        dialog.perform(NSSelectorFromString("confirmClicked"))
        XCTAssertEqual(confirms, 0)
        dialog.setProcessing(false, message: "重试")
        dialog.perform(NSSelectorFromString("confirmClicked"))
        XCTAssertEqual(confirms, 1)
        dialog.dismiss()
        XCTAssertTrue(dialog.isDismissed)
    }
}
