import XCTest
@testable import TungBox

final class SelectorAndDelayTests: XCTestCase {
    // MARK: - Outbound Selection Resolution

    func testOutboundSelectionResolvesGlobalRuleAndFallbackChoices() {
        let groups = [
            NodeGroupInfo(tag: "全局", type: "selector", members: ["自动选择", "日本 03"], current: "日本 03"),
            NodeGroupInfo(tag: "节点选择", type: "selector", members: ["自动选择", "日本 03"], current: "自动选择"),
            NodeGroupInfo(tag: "自动选择", type: "urltest", members: ["香港 11", "日本 03"], current: "香港 11")
        ]
        let runtime: [String: Any] = ["proxies": [
            "全局": ["type": "Selector", "now": "日本 03"],
            "节点选择": ["type": "Selector", "now": "自动选择"],
            "自动选择": ["type": "URLTest", "now": "香港 11"],
            "日本 03": ["type": "Trojan"], "香港 11": ["type": "Trojan"]
        ]]

        let global = OutboundSelection.resolve(group: OutboundSelection.group(for: "Global"), proxiesObject: runtime, groups: groups, configText: "{}")
        XCTAssertEqual(global.name, "日本 03")
        XCTAssertFalse(global.isAuto)

        let rule = OutboundSelection.resolve(group: OutboundSelection.group(for: "Rule"), proxiesObject: runtime, groups: groups, configText: "{}")
        XCTAssertEqual(rule.name, "香港 11")
        XCTAssertTrue(rule.isAuto)

        let offlineGlobal = OutboundSelection.resolve(group: OutboundSelection.group(for: "gLoBaL"), proxiesObject: nil, groups: groups, configText: "{}")
        XCTAssertEqual(offlineGlobal.name, "日本 03")
        XCTAssertFalse(offlineGlobal.isAuto)

        let offlineAuto = OutboundSelection.resolve(group: "自动选择", proxiesObject: nil, groups: groups, configText: "{}")
        XCTAssertEqual(offlineAuto.name, "香港 11")
        XCTAssertTrue(offlineAuto.isAuto)
    }

    // MARK: - Selector Selection Coordinator

    private func selectorConfig(manual: String = "自动选择", global: String = "自动选择", members: [String] = ["自动选择", "日本 03", "香港 11"]) throws -> String {
        try ConfigCodec.render(["outbounds": [
            ["type": "selector", "tag": "节点选择", "outbounds": members, "default": manual],
            ["type": "selector", "tag": "全局", "outbounds": members, "default": global]
        ]])
    }

    @MainActor
    func testLateOldRestoreCannotBecomeFinalSelectionAfterManualClick() async throws {
        let coordinator = SelectorSelectionCoordinator()
        let profile = UUID()
        let (started, signal) = AsyncStream<Void>.makeStream()
        var release: CheckedContinuation<Void, Never>?
        defer { release?.resume() }
        var epoch = 0
        var actual = "自动选择"
        var writes: [String] = []
        let old = Task {
            try await coordinator.apply(selections: [.init(group: "全局", node: "自动选择")], ports: [9090],
                isCurrent: { epoch == 0 }, write: { selection, _ in
                    signal.yield(()); signal.finish()
                    await withCheckedContinuation { release = $0 }
                    actual = selection.node
                    writes.append(selection.node)
                })
        }
        var iterator = started.makeAsyncIterator()
        await iterator.next()
        epoch = 1
        coordinator.remember(profile: profile, group: "全局", node: "日本 03")
        let targets = coordinator.selections(in: try selectorConfig(global: "日本 03"), profile: profile)
        let manual = Task {
            try await coordinator.apply(selections: targets, ports: [9090], isCurrent: { epoch == 1 },
                write: { selection, _ in
                    if selection.group == "全局" { actual = selection.node; writes.append(selection.node) }
                })
        }
        await Task.yield()
        XCTAssertTrue(writes.isEmpty, "新选择必须等已经发出的旧 PUT 结束，不能与其竞速")
        release?.resume()
        release = nil
        let oldApplied = try await old.value
        let manualApplied = try await manual.value
        XCTAssertFalse(oldApplied)
        XCTAssertTrue(manualApplied)
        XCTAssertEqual(writes, ["自动选择", "日本 03"])
        XCTAssertEqual(actual, "日本 03")
    }

    @MainActor
    func testObservationCapturedDuringWriteCannotReplaceOptimisticChoice() async throws {
        let coordinator = SelectorSelectionCoordinator()
        let before = coordinator.observationToken
        let (started, signal) = AsyncStream<Void>.makeStream()
        var release: CheckedContinuation<Void, Never>?
        defer { release?.resume() }
        let task = Task {
            try await coordinator.apply(selections: [.init(group: "节点选择", node: "日本 03")], ports: [9091],
                isCurrent: { true }, write: { _, _ in
                    signal.yield(()); signal.finish()
                    await withCheckedContinuation { release = $0 }
                })
        }
        var iterator = started.makeAsyncIterator()
        await iterator.next()
        let during = coordinator.observationToken
        XCTAssertNil(during)
        XCTAssertFalse(coordinator.acceptsObservation(before))
        release?.resume()
        release = nil
        _ = try await task.value
        XCTAssertFalse(coordinator.acceptsObservation(during))
        XCTAssertFalse(coordinator.acceptsObservation(before))
        XCTAssertTrue(coordinator.acceptsObservation(coordinator.observationToken))
    }

    @MainActor
    func testCoordinatorRemembersIndependentGroupsAndRecoversFromFailures() async throws {
        enum Failure: Error { case rejected }
        let coordinator = SelectorSelectionCoordinator()
        let profile = UUID()
        let oldSnapshot = try selectorConfig()
        coordinator.remember(profile: profile, group: "节点选择", node: "香港 11")
        coordinator.remember(profile: profile, group: "全局", node: "日本 03")
        XCTAssertEqual(coordinator.selections(in: oldSnapshot, profile: profile),
                       [.init(group: "节点选择", node: "香港 11"), .init(group: "全局", node: "日本 03")])
        XCTAssertEqual(coordinator.selections(in: oldSnapshot, profile: UUID()).map(\.node), ["自动选择", "自动选择"])
        XCTAssertEqual(coordinator.selections(in: try selectorConfig(members: ["自动选择"]), profile: profile).map(\.node), ["自动选择", "自动选择"])

        do {
            _ = try await coordinator.apply(selections: [.init(group: "节点选择", node: "日本 03")], ports: [9090],
                isCurrent: { true }, write: { _, _ in throw Failure.rejected })
            XCTFail("失败必须传播")
        } catch Failure.rejected {}
        XCTAssertTrue(coordinator.acceptsObservation(coordinator.observationToken))

        var writes = 0
        let skipped = try await coordinator.apply(selections: [.init(group: "节点选择", node: "日本 03")], ports: [9090],
            isCurrent: { false }, write: { _, _ in writes += 1 })
        XCTAssertFalse(skipped)
        XCTAssertEqual(writes, 0)

        let recovered = try await coordinator.apply(selections: [.init(group: "节点选择", node: "香港 11")], ports: [9090],
            isCurrent: { true }, write: { _, _ in writes += 1 })
        XCTAssertTrue(recovered)
        XCTAssertEqual(writes, 1)
    }

    // MARK: - Delay Test Policy

    func testProbeIdentityIgnoresModeOnlyChangesAndRefreshesOnlyOnDepartureFromDirect() throws {
        var config: [String: Any] = [
            "experimental": ["clash_api": ["default_mode": "Rule", "external_controller": "127.0.0.1:9090"]],
            "outbounds": [["type": "trojan", "tag": "first", "server": "example.invalid"]],
            "route": ["final": "first"]
        ]
        let baseIdentity = try XCTUnwrap(NodeDelayTestPolicy.configurationIdentity(try ConfigCodec.render(config)))
        for mode in ["Global", "Direct", "Rule"] {
            config["experimental"] = ["clash_api": ["default_mode": mode, "external_controller": "127.0.0.1:9090"]]
            XCTAssertEqual(baseIdentity, NodeDelayTestPolicy.configurationIdentity(try ConfigCodec.render(config)))
        }
        var changedOutbounds = config
        changedOutbounds["outbounds"] = [["type": "trojan", "tag": "first", "server": "changed.invalid"]]
        XCTAssertNotEqual(baseIdentity, NodeDelayTestPolicy.configurationIdentity(try ConfigCodec.render(changedOutbounds)))

        var changedRoute = config
        changedRoute["route"] = ["final": "direct"]
        XCTAssertNotEqual(baseIdentity, NodeDelayTestPolicy.configurationIdentity(try ConfigCodec.render(changedRoute)))
        XCTAssertNil(NodeDelayTestPolicy.configurationIdentity("invalid"))

        for previous in ["Direct", "Global", "Rule"] {
            for next in ["Direct", "Global", "Rule"] {
                XCTAssertEqual(NodeDelayTestPolicy.refreshAfterModeChange(from: previous, to: next),
                               previous == "Direct" && next != "Direct", "\(previous) → \(next)")
            }
        }
        XCTAssertTrue(NodeDelayTestPolicy.refreshAfterModeChange(from: "direct", to: "RULE"))
        XCTAssertTrue(NodeDelayTestPolicy.refreshAfterModeChange(from: "Rule", to: "Global", pendingRefresh: true))
        XCTAssertFalse(NodeDelayTestPolicy.refreshAfterModeChange(from: "Global", to: "Direct", pendingRefresh: true))
    }

    @MainActor
    func testRuntimeReadinessAwaitsTunStartupAndRespectsCancellationOrProxyOnly() async {
        let (stream, signal) = AsyncStream<Bool>.makeStream()
        let startup = Task {
            for await ready in stream { return ready }
            return false
        }
        var tunOnline = false
        var state = NodeDelayTestState()
        let test = Task { @MainActor in
            guard await NodeDelayTestPolicy.runtimeIsReady(tunStartup: startup, isCurrent: { true }) else { return }
            XCTAssertTrue(tunOnline, "不能在 TUN 就绪前捕获运行状态")
            let id = UUID()
            state.begin(id: id, tags: ["first", "second"])
            for tag in ["first", "second"] { state.receivedResult(id: id, tag: tag) }
            state.finish(id: id, succeeded: true)
        }
        await Task.yield()
        XCTAssertEqual(state.phase, .idle)
        tunOnline = true
        signal.yield(true); signal.finish()
        await test.value
        XCTAssertEqual(state.completed, 2)
        XCTAssertEqual(state.phase, .completed)

        let failedReady = await NodeDelayTestPolicy.runtimeIsReady(tunStartup: Task { false }, isCurrent: { true })
        XCTAssertFalse(failedReady)
        let proxyOnlyReady = await NodeDelayTestPolicy.runtimeIsReady(tunStartup: nil, isCurrent: { true })
        XCTAssertTrue(proxyOnlyReady)
        let staleReady = await NodeDelayTestPolicy.runtimeIsReady(tunStartup: nil, isCurrent: { false })
        XCTAssertFalse(staleReady)

        let (supersededStream, supersededSignal) = AsyncStream<Bool>.makeStream()
        let slowStartup = Task {
            for await ready in supersededStream { return ready }
            return false
        }
        var transition = 1
        let gated = Task { @MainActor in
            await NodeDelayTestPolicy.runtimeIsReady(tunStartup: slowStartup, isCurrent: { transition == 1 })
        }
        await Task.yield()
        transition = 2
        supersededSignal.yield(true); supersededSignal.finish()
        let supersededReady = await gated.value
        XCTAssertFalse(supersededReady)
    }

    // MARK: - Delay Test State

    private func makeNodes(_ delays: [String]) -> [NodeInfo] {
        delays.enumerated().map { NodeInfo(tag: "node-\($0.offset)", type: "trojan", server: "", delay: $0.element) }
    }

    private func makeHistory(_ delays: [Int]) -> [String: Any] {
        Dictionary(uniqueKeysWithValues: delays.enumerated().map { ("node-\($0.offset)", ["history": [["delay": $0.element]]]) })
    }

    func testDelayTestLifecycleStatusOwnershipAndDeduplication() {
        let id = UUID()
        var state = NodeDelayTestState()
        XCTAssertFalse(state.begin(id: UUID(), tags: []))
        XCTAssertFalse(state.isActive)

        XCTAssertTrue(state.begin(id: id, tags: ["first", "second", "first"]))
        XCTAssertEqual(state.total, 2)
        XCTAssertTrue(state.covers(["first", "second"]))
        XCTAssertFalse(state.covers(["first", "second", "third"]))

        state.receivedResult(id: id, tag: "first")
        state.receivedResult(id: id, tag: "first")
        state.receivedResult(id: id, tag: "unknown")
        XCTAssertEqual(state.completed, 1)
        XCTAssertEqual(state.statusText, "节点 URLTest：测试中，1/2 个节点")
        XCTAssertFalse(state.begin(id: UUID(), tags: ["replacement"]))

        state.receivedResult(id: id, tag: "second")
        state.refreshSelection(id: id)
        XCTAssertEqual(state.phase, .refreshingSelection)
        XCTAssertEqual(state.statusText, "节点 URLTest：节点测试已完成，正在刷新自动选择")
        XCTAssertFalse(state.begin(id: UUID(), tags: ["replacement"]))
        XCTAssertTrue(state.covers(["first", "second"]))

        XCTAssertTrue(state.finish(id: id, succeeded: true))
        XCTAssertEqual(state.statusText, "节点 URLTest：已完成，2 个节点")
        XCTAssertFalse(state.covers(["first", "second"]))

        // Cancellation clears ownership and isolates stale updates.
        let cancelledID = UUID()
        XCTAssertTrue(state.begin(id: cancelledID, tags: ["first", "second"]))
        state.receivedResult(id: cancelledID, tag: "first")
        XCTAssertTrue(state.finish(id: cancelledID, succeeded: false))
        XCTAssertNil(state.requestID)
        XCTAssertEqual(state.statusText, "节点 URLTest：已取消")
        XCTAssertEqual(state.phase, .cancelled)
        XCTAssertFalse(state.finish(id: cancelledID, succeeded: true))

        let newerID = UUID()
        XCTAssertTrue(state.begin(id: newerID, tags: ["first", "second"]))
        state.receivedResult(id: cancelledID, tag: "first")
        state.refreshSelection(id: cancelledID)
        XCTAssertFalse(state.finish(id: cancelledID, succeeded: false))
        XCTAssertEqual(state.completed, 0)
        XCTAssertEqual(state.requestID, newerID)
        XCTAssertEqual(state.phase, .testing)
    }

    func testBackgroundDelaySyncProtectsManualResultsAndClearsOnlyPending() {
        var pending = ["测试中", "20 ms", "失败", "超时", "未测试"].enumerated().map {
            NodeInfo(tag: "node-\($0.offset)", type: "trojan", server: "", delay: $0.element)
        }
        NodeDelayTestState.clearPendingDelays(in: &pending)
        XCTAssertEqual(pending.map(\.delay), ["未测试", "20 ms", "失败", "超时", "未测试"])

        // Latest history entry formatting and missing/zero delay handling.
        let idleState = NodeDelayTestState()
        var idleNodes = makeNodes(["未测试", "未测试", "30 ms"])
        let rawHistory: [String: Any] = [
            "node-0": ["history": [["delay": 10], ["delay": 20]]],
            "node-1": ["history": [["delay": 0]]],
            "node-2": ["history": []]
        ]
        XCTAssertTrue(idleState.syncBackgroundDelays(proxies: rawHistory, in: &idleNodes))
        XCTAssertEqual(idleNodes.map(\.delay), ["20 ms", "超时", "30 ms"])

        // Manual test results stay protected during and after test until explicitly cleared.
        let id = UUID()
        var active = NodeDelayTestState()
        var nodes = makeNodes(["20 ms", "测试中", "未测试"])
        active.begin(id: id, tags: ["node-0", "node-1"])
        active.receivedResult(id: id, tag: "node-0")
        let history = makeHistory([80, 90, 100])
        XCTAssertTrue(active.syncBackgroundDelays(proxies: history, in: &nodes))
        XCTAssertEqual(nodes.map(\.delay), ["20 ms", "测试中", "100 ms"])
        nodes[1].delay = "失败"
        active.receivedResult(id: id, tag: "node-1")
        active.refreshSelection(id: id)
        XCTAssertFalse(active.syncBackgroundDelays(proxies: history, in: &nodes))
        XCTAssertEqual(nodes.map(\.delay), ["20 ms", "失败", "100 ms"])
        active.finish(id: id, succeeded: true)
        XCTAssertFalse(active.syncBackgroundDelays(proxies: history, in: &nodes))
        XCTAssertEqual(nodes.map(\.delay), ["20 ms", "失败", "100 ms"])
        active.clearResultProtection()
        XCTAssertTrue(active.syncBackgroundDelays(proxies: history, in: &nodes))
        XCTAssertEqual(nodes.map(\.delay), ["80 ms", "90 ms", "100 ms"])

        // Cancellation protects already-returned results only until superseded or cleared.
        let cancelID = UUID()
        var cancelled = NodeDelayTestState()
        var cancelNodes = makeNodes(["20 ms", "测试中"])
        cancelled.begin(id: cancelID, tags: ["node-0", "node-1"])
        cancelled.receivedResult(id: cancelID, tag: "node-0")
        cancelled.finish(id: cancelID, succeeded: false)
        NodeDelayTestState.clearPendingDelays(in: &cancelNodes)
        XCTAssertFalse(cancelled.isActive)
        XCTAssertTrue(cancelled.syncBackgroundDelays(proxies: makeHistory([80, 90]), in: &cancelNodes))
        XCTAssertEqual(cancelNodes.map(\.delay), ["20 ms", "90 ms"])
        XCTAssertTrue(cancelled.begin(id: UUID(), tags: ["node-1"]))
        XCTAssertTrue(cancelled.syncBackgroundDelays(proxies: makeHistory([80, 100]), in: &cancelNodes))
        XCTAssertEqual(cancelNodes.map(\.delay), ["80 ms", "90 ms"])
    }
}
