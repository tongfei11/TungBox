import AppKit
import XCTest
@testable import TungBox

final class SubscriptionTests: XCTestCase {
    private let sampleYAML = """
    proxies:
      - name: Test
        type: anytls
        server: example.com
        port: 443
        password: test
    proxy-groups: []
    """

    // MARK: - Addition & Selection

    func testAdditionRejectsInvalidPayloadsAndPreparesValidConfig() throws {
        for text in [#"{"outbounds":[{"type":"direct","tag":"direct"}]}"#,
                     sampleYAML.replacingOccurrences(of: "name: Test", with: "name: 剩余流量")] {
            XCTAssertThrowsError(try SubscriptionImporter.prepareAddition(
                urlString: "https://example.com/sub", profileName: "Test",
                fetcher: { _ in (text, "test", .init()) }
            ))
        }

        let prepared = try SubscriptionImporter.prepareAddition(
            urlString: "https://example.com/sub", profileName: "Test",
            fetcher: { _ in (self.sampleYAML, "ClashMeta", .init()) }
        )
        XCTAssertEqual(prepared.nodeCount, 1)
        XCTAssertEqual(prepared.userAgent, "ClashMeta")
        XCTAssertEqual(try SubscriptionImporter.extractNodes(from: prepared.config).count, 1)

        var attempts: [String] = []
        let retried = try SubscriptionImporter.prepareAddition(
            urlString: "https://example.com/sub", profileName: "Test",
            fetcher: { url in
                try SubscriptionImporter.fetchBest(urlString: url, fetcher: { _, ua in
                    attempts.append(ua)
                    return (ua.contains("mihomo") ? self.sampleYAML : #"{"outbounds":[]}"#, nil)
                })
            }
        )
        XCTAssertEqual(attempts.count, 4)
        XCTAssertTrue(retried.userAgent.contains("mihomo"))
        XCTAssertEqual(retried.nodeCount, 1)
    }

    func testSelectionIndexPreservesActiveIdentityAndFallsBackToFirstUsable() {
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

    // MARK: - Refresh Batch

    func testBatchKeepsProxyAliveUntilLastDownloadCompletes() {
        let active = UUID(), second = UUID(), third = UUID(), fourth = UUID()
        var batch = SubscriptionRefreshBatch()
        XCTAssertTrue(batch.begin(subscriptionIDs: [active, second, third, fourth]))
        XCTAssertTrue(batch.deferReload(subscriptionID: active, runtimeGeneration: 7))

        var proxyRunning = true
        var reloadCount = 0
        func complete(_ id: UUID) {
            XCTAssertTrue(proxyRunning, "其他订阅下载期间不能因当前订阅完成而重启代理")
            if batch.finish(subscriptionID: id, currentSubscriptionID: active, runtimeGeneration: 7) == true {
                proxyRunning = false
                reloadCount += 1
            }
        }
        complete(active)
        complete(second)
        complete(third)
        XCTAssertEqual(reloadCount, 0)
        complete(fourth)
        XCTAssertEqual(reloadCount, 1)
        XCTAssertFalse(batch.isActive)
        XCTAssertNil(batch.finish(subscriptionID: fourth, currentSubscriptionID: active, runtimeGeneration: 7))
    }

    func testBatchReleasesSlotsAndRespectsGenerationOrSelectionChanges() {
        let active = UUID(), failed = UUID(), deleted = UUID()
        var batch = SubscriptionRefreshBatch()
        XCTAssertTrue(batch.begin(subscriptionIDs: [active, failed, deleted]))
        XCTAssertTrue(batch.deferReload(subscriptionID: active, runtimeGeneration: 1))
        XCTAssertNil(batch.finish(subscriptionID: active, currentSubscriptionID: active, runtimeGeneration: 1))
        XCTAssertNil(batch.finish(subscriptionID: failed, currentSubscriptionID: active, runtimeGeneration: 1))
        XCTAssertEqual(batch.finish(subscriptionID: deleted, currentSubscriptionID: active, runtimeGeneration: 1), true)
        XCTAssertTrue(batch.begin(subscriptionIDs: [active]), "失败不得卡住后续自动刷新")
        XCTAssertEqual(batch.finish(subscriptionID: active, currentSubscriptionID: active, runtimeGeneration: 1), false,
                       "当前订阅失败、没有成功更新时不应重启")

        // New switch intent supersedes deferred automatic reload.
        var superseded = SubscriptionRefreshBatch()
        XCTAssertTrue(superseded.begin(subscriptionIDs: [active]))
        XCTAssertTrue(superseded.deferReload(subscriptionID: active, runtimeGeneration: 4))
        XCTAssertEqual(superseded.finish(subscriptionID: active, currentSubscriptionID: active, runtimeGeneration: 5), false,
                       "用户的新开关意图优先，不执行旧自动刷新的重启请求")

        // Switching subscription or deleting selection discards deferred reload.
        for current in [UUID(), nil] as [UUID?] {
            var switched = SubscriptionRefreshBatch()
            XCTAssertTrue(switched.begin(subscriptionIDs: [active]))
            XCTAssertTrue(switched.deferReload(subscriptionID: active, runtimeGeneration: 1))
            XCTAssertEqual(switched.finish(subscriptionID: active, currentSubscriptionID: current, runtimeGeneration: 1), false)
        }
    }

    func testBatchHandlesConcurrentManualRefreshOverlappingTimerAndGenerationUpgrade() {
        let active = UUID(), other = UUID()
        var batch = SubscriptionRefreshBatch()
        XCTAssertTrue(batch.begin(subscriptionIDs: [other]))
        XCTAssertTrue(batch.deferReload(subscriptionID: active, runtimeGeneration: 3))
        XCTAssertEqual(batch.finish(subscriptionID: other, currentSubscriptionID: active, runtimeGeneration: 3), true)
        XCTAssertFalse(batch.deferReload(subscriptionID: active, runtimeGeneration: 3),
                       "没有自动下载时手动刷新仍可立即应用")

        var overlapping = SubscriptionRefreshBatch()
        XCTAssertFalse(overlapping.begin(subscriptionIDs: []))
        XCTAssertTrue(overlapping.begin(subscriptionIDs: [active]))
        XCTAssertTrue(overlapping.deferReload(subscriptionID: active, runtimeGeneration: 2))
        XCTAssertTrue(overlapping.deferReload(subscriptionID: active, runtimeGeneration: 3))
        XCTAssertFalse(overlapping.begin(subscriptionIDs: [other]))
        XCTAssertNil(overlapping.finish(subscriptionID: other, currentSubscriptionID: active, runtimeGeneration: 3))
        XCTAssertEqual(overlapping.finish(subscriptionID: active, currentSubscriptionID: active, runtimeGeneration: 3), true)
    }

    // MARK: - Refresh Tracker Security

    func testRefreshTrackerBindsResponsesToIdentityAndLatestURLGeneration() {
        let firstID = UUID()
        let secondID = UUID()
        var subscriptions = [
            (id: firstID, url: "https://example.com/a"),
            (id: secondID, url: "https://example.com/b")
        ]
        var tracker = SubscriptionRefreshTracker()
        let firstToken = tracker.begin(subscriptionID: firstID, url: subscriptions[0].url)

        subscriptions.swapAt(0, 1)
        let swappedURL = subscriptions.first(where: { $0.id == firstToken.subscriptionID })?.url
        XCTAssertTrue(tracker.isCurrent(firstToken, currentURL: swappedURL))

        subscriptions.removeAll { $0.id == firstID }
        XCTAssertEqual(subscriptions.map(\.id), [secondID])
        let removedURL = subscriptions.first(where: { $0.id == firstToken.subscriptionID })?.url
        XCTAssertFalse(tracker.isCurrent(firstToken, currentURL: removedURL))

        let targetID = UUID()
        let oldToken = tracker.begin(subscriptionID: targetID, url: "https://example.com/a")
        XCTAssertFalse(tracker.isCurrent(oldToken, currentURL: "https://example.com/b"))

        let newerToken = tracker.begin(subscriptionID: targetID, url: "https://example.com/b")
        XCTAssertFalse(tracker.isCurrent(oldToken, currentURL: "https://example.com/a"))
        XCTAssertTrue(tracker.isCurrent(newerToken, currentURL: "https://example.com/b"))

        tracker.invalidate(subscriptionID: targetID)
        XCTAssertFalse(tracker.isCurrent(newerToken, currentURL: "https://example.com/b"))
    }

    // MARK: - Refresh Schedule

    func testRefreshScheduleDefaultsPersistenceAndInvalidFallback() throws {
        try withIsolatedDefaults(prefix: "TungBoxSubscriptionRefreshTests") { defaults, suiteName in
            XCTAssertEqual(SubscriptionRefreshSchedule.minutes(defaults: defaults), 0)
            XCTAssertEqual(SubscriptionRefreshSchedule.statusText(minutes: 0), "已关闭")

            let reloaded = try XCTUnwrap(UserDefaults(suiteName: suiteName))
            for option in SubscriptionRefreshSchedule.options {
                defaults.set(option.minutes, forKey: SubscriptionRefreshSchedule.defaultsKey)
                XCTAssertEqual(SubscriptionRefreshSchedule.minutes(defaults: reloaded), option.minutes)
            }
            for value in [-1, 1, 59, Int.max] as [Any] {
                defaults.set(value, forKey: SubscriptionRefreshSchedule.defaultsKey)
                XCTAssertEqual(SubscriptionRefreshSchedule.minutes(defaults: defaults), 0)
            }
            defaults.set("invalid", forKey: SubscriptionRefreshSchedule.defaultsKey)
            XCTAssertEqual(SubscriptionRefreshSchedule.minutes(defaults: defaults), 0)
        }
    }

    @MainActor
    func testRefreshTimerCreationAndTrackingRunLoopExecution() throws {
        XCTAssertNil(SubscriptionRefreshSchedule.makeTimer(minutes: 0) { _ in XCTFail("关闭时不应刷新") })

        let started = Date()
        let longTimer = try XCTUnwrap(SubscriptionRefreshSchedule.makeTimer(minutes: 30) { _ in })
        defer { longTimer.invalidate() }
        XCTAssertEqual(longTimer.timeInterval, 1800)
        XCTAssertEqual(longTimer.fireDate.timeIntervalSince(started), 1800, accuracy: 1)

        let fired = DispatchSemaphore(value: 0)
        let timer = try XCTUnwrap(SubscriptionRefreshSchedule.makeTimer(minutes: 30) { timer in
            timer.invalidate()
            fired.signal()
        })
        defer { timer.invalidate() }
        XCTAssertTrue(CFRunLoopContainsTimer(CFRunLoopGetMain(), timer, CFRunLoopMode.commonModes))
        let commonMode = RunLoop.Mode("TungBoxSubscriptionRefreshTestCommon")
        CFRunLoopAddCommonMode(CFRunLoopGetMain(), CFRunLoopMode(rawValue: commonMode.rawValue as CFString))
        timer.fireDate = Date(timeIntervalSinceNow: 0.01)
        let deadline = Date(timeIntervalSinceNow: 0.5)
        var didFire = false
        repeat {
            RunLoop.main.run(mode: commonMode, before: deadline)
            didFire = fired.wait(timeout: .now()) == .success
        } while !didFire && Date() < deadline
        XCTAssertTrue(didFire)
    }
}
