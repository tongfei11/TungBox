import XCTest
@testable import TungBox

final class RuntimeCoordinatorTests: XCTestCase {
    @MainActor
    func testInputSnapshotKeepsIndependentSwitchesAndOperationOptions() {
        let coordinator = RuntimeCoordinator()
        for systemProxy in [false, true] {
            for tun in [false, true] {
                let input = RuntimeCoordinator.Input(
                    systemProxyEnabled: systemProxy, tunEnabled: tun, mixedProxyPort: 8123,
                    reason: "mock switch", forceRestart: true, refreshNodeDelays: false
                )
                let request = coordinator.begin(input)
                XCTAssertEqual(request.input, input)
                XCTAssertEqual(coordinator.state.request, request)
            }
        }
        XCTAssertEqual(coordinator.generation, 4)
    }

    @MainActor
    func testRapidRequestsInvalidateOlderGenerationEvenWithIdenticalInput() {
        let coordinator = RuntimeCoordinator()
        let first = coordinator.begin(input(systemProxy: true, tun: true))
        let second = coordinator.begin(input(systemProxy: false, tun: true))
        let third = coordinator.begin(input(systemProxy: false, tun: true))
        XCTAssertFalse(coordinator.isCurrent(first))
        XCTAssertFalse(coordinator.isCurrent(second))
        XCTAssertTrue(coordinator.isCurrent(third))
        XCTAssertEqual([first.generation, second.generation, third.generation], [1, 2, 3])
        XCTAssertTrue(first.input.systemProxyEnabled, "旧请求保留自己的不可变快照")
    }

    @MainActor
    func testFeatureTransitionsRemainIndependentAndSetBusyState() {
        let coordinator = RuntimeCoordinator()
        XCTAssertFalse(coordinator.state.isTransitioning)
        coordinator.beginFeatureTransition(systemProxy: .starting)
        coordinator.beginFeatureTransition(tun: .stopping)
        XCTAssertEqual(coordinator.state.systemProxyTransition, .starting)
        XCTAssertEqual(coordinator.state.tunTransition, .stopping)
        coordinator.beginFeatureTransition(systemProxy: RuntimeCoordinator.FeatureTransition.none)
        XCTAssertTrue(coordinator.state.isTransitioning)
        XCTAssertEqual(coordinator.state.tunTransition, .stopping)
        coordinator.beginFeatureTransition(tun: RuntimeCoordinator.FeatureTransition.none)
        XCTAssertFalse(coordinator.state.isTransitioning)
    }

    @MainActor
    func testSwitchOffPresentationDoesNotEndPendingBackgroundCleanup() {
        let coordinator = RuntimeCoordinator()
        let request = coordinator.begin(input(systemProxy: false, tun: false))
        coordinator.beginFeatureTransition(systemProxy: .stopping)
        coordinator.updateFeaturePresentation(systemProxy: RuntimeCoordinator.FeatureTransition.none)
        XCTAssertEqual(coordinator.state.systemProxyTransition, .none)
        XCTAssertTrue(coordinator.state.isTransitioning, "开关已经显示关闭，但收尾完成前不能开始新的测速")
        let newer = coordinator.begin(input(systemProxy: true, tun: false))
        coordinator.beginFeatureTransition(systemProxy: .starting)
        XCTAssertFalse(coordinator.finish(request))
        XCTAssertTrue(coordinator.state.isTransitioning)
        XCTAssertTrue(coordinator.finish(newer))
        XCTAssertFalse(coordinator.state.isTransitioning)
    }

    @MainActor
    func testOnlyLatestCompletionMayClearFeatureTransitions() {
        let coordinator = RuntimeCoordinator()
        let old = coordinator.begin(input(systemProxy: true, tun: false))
        coordinator.beginFeatureTransition(systemProxy: .starting)
        let current = coordinator.begin(input(systemProxy: false, tun: true))
        coordinator.beginFeatureTransition(systemProxy: .stopping, tun: .starting)
        XCTAssertFalse(coordinator.finish(old))
        XCTAssertEqual(coordinator.state.systemProxyTransition, .stopping)
        XCTAssertEqual(coordinator.state.tunTransition, .starting)
        XCTAssertTrue(coordinator.finish(current))
        XCTAssertFalse(coordinator.state.isTransitioning)
        XCTAssertEqual(coordinator.state.request, current)
        XCTAssertTrue(coordinator.isCurrent(current), "完成不另增代次，既有回调仍使用相同运行快照")
    }

    @MainActor
    func testClearingTransitionsDoesNotAlterCurrentIntentOrGeneration() {
        let coordinator = RuntimeCoordinator()
        let request = coordinator.begin(input(systemProxy: true, tun: true))
        coordinator.beginFeatureTransition(systemProxy: .starting, tun: .starting)
        coordinator.clearFeatureTransitions()
        coordinator.clearFeatureTransitions()
        XCTAssertEqual(coordinator.state.request, request)
        XCTAssertEqual(coordinator.generation, request.generation)
        XCTAssertFalse(coordinator.state.isTransitioning)
    }

    @MainActor
    func testNewSwitchIntentIsAcceptedWhileOldBlockingOperationIsPending() async throws {
        let coordinator = RuntimeCoordinator()
        let (started, signal) = AsyncStream<Void>.makeStream()
        let release = DispatchSemaphore(value: 0)
        let old = coordinator.begin(input(systemProxy: true, tun: true))
        coordinator.beginFeatureTransition(systemProxy: .starting, tun: .starting)
        let task = Task {
            try await coordinator.performBlocking {
                XCTAssertFalse(Thread.isMainThread)
                signal.yield(())
                signal.finish()
                guard release.wait(timeout: .now() + 2) == .success else { throw MockFailure.timedOut }
                return "old completed"
            }
        }
        var iterator = started.makeAsyncIterator()
        _ = await iterator.next()
        // A new switch never waits on the serial operation queue.
        let current = coordinator.begin(input(systemProxy: false, tun: false))
        coordinator.beginFeatureTransition(systemProxy: .stopping, tun: .stopping)
        XCTAssertFalse(coordinator.isCurrent(old))
        XCTAssertTrue(coordinator.isCurrent(current))
        release.signal()
        let result = try await task.value
        XCTAssertEqual(result, "old completed")
        XCTAssertFalse(coordinator.finish(old), "旧任务迟到后不能撤销新的开关状态")
        XCTAssertEqual(coordinator.state.request?.input.systemProxyEnabled, false)
        XCTAssertEqual(coordinator.state.tunTransition, .stopping)
    }

    @MainActor
    func testBlockingOperationsKeepSerialOrderAndReturnValues() async throws {
        let coordinator = RuntimeCoordinator()
        let (started, signal) = AsyncStream<Void>.makeStream()
        let release = DispatchSemaphore(value: 0)
        let trace = LockedValue<[String]>([])
        let first = Task {
            try await coordinator.performBlocking {
                trace.mutate { $0.append("first start") }
                signal.yield(())
                signal.finish()
                guard release.wait(timeout: .now() + 2) == .success else { throw MockFailure.timedOut }
                trace.mutate { $0.append("first end") }
                return 1
            }
        }
        var iterator = started.makeAsyncIterator()
        _ = await iterator.next()
        let second = Task {
            try await coordinator.performBlocking {
                trace.mutate { $0.append("second") }
                return 2
            }
        }
        release.signal()
        let firstResult = try await first.value
        let secondResult = try await second.value
        XCTAssertEqual(firstResult, 1)
        XCTAssertEqual(secondResult, 2)
        XCTAssertEqual(trace.get(), ["first start", "first end", "second"])
    }

    @MainActor
    func testOperationFailurePropagatesWithoutLosingLaterRequest() async {
        let coordinator = RuntimeCoordinator()
        let (started, signal) = AsyncStream<Void>.makeStream()
        let release = DispatchSemaphore(value: 0)
        let old = coordinator.begin(input(systemProxy: false, tun: true))
        let failure = Task {
            try await coordinator.performBlocking { () throws -> Bool in
                signal.yield(())
                signal.finish()
                guard release.wait(timeout: .now() + 2) == .success else { throw MockFailure.timedOut }
                throw MockFailure.failed
            }
        }
        var iterator = started.makeAsyncIterator()
        _ = await iterator.next()
        let current = coordinator.begin(input(systemProxy: true, tun: false))
        coordinator.beginFeatureTransition(systemProxy: .starting)
        release.signal()
        do {
            _ = try await failure.value
            XCTFail("模拟操作错误必须回传")
        } catch {
            XCTAssertEqual(error as? MockFailure, .failed)
        }
        XCTAssertFalse(coordinator.finish(old))
        XCTAssertTrue(coordinator.isCurrent(current))
        XCTAssertEqual(coordinator.state.systemProxyTransition, .starting)
    }

    private func input(systemProxy: Bool, tun: Bool) -> RuntimeCoordinator.Input {
        .init(systemProxyEnabled: systemProxy, tunEnabled: tun, mixedProxyPort: 7890,
              reason: "mock", forceRestart: false, refreshNodeDelays: true)
    }
}

private enum MockFailure: Error, Equatable { case failed, timedOut }

extension RuntimeCoordinatorTests {
    @MainActor
    func testProxyOnlyStartupKeepsDisableStartAuthenticateApplyOrder() async {
        let f = RuntimeFlowFixture()
        await f.run(f.request(systemProxy: true, tun: false))
        XCTAssertEqual(f.calls, ["heartbeat:stop", "disableTun", "tun:stopped", "startUser", "verifyUser", "apply:true", "proxy:ready", "restore", "finish:true"])
    }

    @MainActor
    func testTunOnlyStartupKeepsDiscoveryBeforeEnableAndClearsUserProxy() async {
        let f = RuntimeFlowFixture()
        await f.run(f.request(systemProxy: false, tun: true))
        XCTAssertEqual(f.calls, ["status", "network", "prepare", "enableTun", "heartbeat:new", "verifyTun", "proxy:closing", "stopAndClear", "restore", "finish:true"])
    }

    @MainActor
    func testBothSwitchesStartIndependentCoresInExistingOrder() async {
        let f = RuntimeFlowFixture()
        await f.run(f.request(systemProxy: true, tun: true))
        XCTAssertEqual(f.calls, ["status", "network", "prepare", "enableTun", "heartbeat:new", "verifyTun", "startUser", "verifyUser", "apply:true", "proxy:ready", "restore", "finish:true"])
    }

    @MainActor
    func testBothOffCompletesWithoutStartupOrOptionalDelayRefresh() async {
        let f = RuntimeFlowFixture()
        await f.run(f.request(systemProxy: false, tun: false, refresh: false))
        XCTAssertEqual(f.calls, ["heartbeat:stop", "disableTun", "tun:stopped", "proxy:closing", "stopAndClear", "restore", "finish:false"])
        XCTAssertFalse(f.coordinator.state.isTransitioning)
    }

    @MainActor
    func testExistingTunRequestResumesHeartbeatWithoutRebuild() async {
        let f = RuntimeFlowFixture()
        await f.run(f.request(systemProxy: true, tun: true), needsTun: false)
        XCTAssertEqual(f.calls, ["heartbeat:resume", "verifyTun", "startUser", "verifyUser", "apply:true", "proxy:ready", "restore", "finish:true"])
    }

    @MainActor
    func testRunningUserProxyOnlyRestartsForExplicitForce() async {
        for force in [false, true] {
            let f = RuntimeFlowFixture()
            f.userRunning = true
            await f.run(f.request(systemProxy: true, tun: false, force: force))
            XCTAssertEqual(f.calls.filter { ["stopUser", "startUser", "verifyUser", "apply:true"].contains($0) }, force ? ["stopUser", "startUser", "verifyUser", "apply:true"] : ["verifyUser", "apply:true"])
        }
    }

    @MainActor
    func testTunFailureDoesNotStopIndependentProxyOrStartDelayRefresh() async {
        let f = RuntimeFlowFixture()
        var services = f.services()
        services.tunStatus = { f.calls.append("status"); return .notInstalled }
        await f.run(f.request(systemProxy: true, tun: true), services: services)
        XCTAssertEqual(f.calls, ["status", "tun:failed", "startUser", "verifyUser", "apply:true", "proxy:ready", "restore", "finish:false"])
        XCTAssertFalse(f.switches.tunEnabled)
        XCTAssertTrue(f.switches.systemProxyEnabled)
        XCTAssertTrue(f.logs.joined().contains("TUN 服务不可用：未安装"))
    }

    @MainActor
    func testProxyAuthenticationFailureKeepsTunAndPerformsExistingCleanup() async {
        let f = RuntimeFlowFixture()
        var services = f.services()
        services.verifyUserAPI = { f.calls.append("verifyUser"); throw MockFailure.failed }
        await f.run(f.request(systemProxy: true, tun: true), needsTun: false, services: services)
        XCTAssertEqual(f.calls, ["heartbeat:resume", "verifyTun", "startUser", "verifyUser", "proxy:failed", "stopUser", "apply:false", "reportError", "restore", "finish:false"])
        XCTAssertTrue(f.switches.tunEnabled)
        XCTAssertFalse(f.switches.systemProxyEnabled)
    }

    @MainActor
    func testProxyShutdownFailureStopsCompletionAndClearsTransitionState() async {
        let f = RuntimeFlowFixture()
        var services = f.services()
        services.stopUserProxyAndClearSystemProxy = { f.calls.append("stopAndClear"); throw MockFailure.failed }
        await f.run(f.request(systemProxy: false, tun: false), services: services)
        XCTAssertEqual(f.calls, ["heartbeat:stop", "disableTun", "tun:stopped", "proxy:closing", "stopAndClear", "shutdownError"])
        XCTAssertFalse(f.coordinator.state.isTransitioning)
    }

    @MainActor
    func testWakeProxyTimeoutKeepsTunAndReportsContextWithoutModal() async {
        let f = RuntimeFlowFixture()
        var services = f.services()
        services.verifyUserAPI = { throw URLError(.timedOut) }
        let request = f.request(systemProxy: true, tun: true)
        let plan = RuntimeCoordinator.Plan(tunNeedsReconcile: false, userProxyURL: URL(fileURLWithPath: "/mock/config.json"),
                                           userConfigText: "mock config", startedAt: Date())
        var failures: [ErrorPresentation.RuntimeFailure] = []
        await f.coordinator.converge(request, plan: plan, services: services) { event in
            if case .reportStartupError(let error) = event {
                failures.append(ErrorPresentation.runtimeFailure(error, operation: .systemProxyStart))
            }
        }
        XCTAssertEqual(failures.count, 1)
        XCTAssertEqual(failures.first?.presentsDialog, false)
        XCTAssertTrue(failures.first?.message.hasPrefix("系统代理启动失败：") == true)
        XCTAssertFalse(f.calls.contains("disableTun"))
        XCTAssertFalse(f.calls.contains("apply:true"))
        XCTAssertTrue(f.calls.contains("apply:false"))
        XCTAssertFalse(f.coordinator.state.isTransitioning)
    }

    @MainActor
    func testLateAuthenticationCannotReenableProxyAfterNewOffIntent() async {
        let f = RuntimeFlowFixture()
        let (started, signal) = AsyncStream<Void>.makeStream()
        let (release, resume) = AsyncStream<Void>.makeStream()
        var services = f.services()
        services.verifyUserAPI = {
            f.calls.append("verifyUser")
            signal.yield(()); signal.finish()
            var iterator = release.makeAsyncIterator()
            _ = await iterator.next()
        }
        let old = f.request(systemProxy: true, tun: false)
        let task = Task { [services] in await f.run(old, services: services) }
        var iterator = started.makeAsyncIterator()
        _ = await iterator.next()
        let current = f.request(systemProxy: false, tun: false)
        resume.yield(()); resume.finish()
        await task.value
        XCTAssertFalse(f.calls.contains("apply:true"))
        XCTAssertFalse(f.calls.contains("proxy:ready"))
        XCTAssertFalse(f.calls.contains { $0.hasPrefix("finish:") })
        XCTAssertTrue(f.coordinator.isCurrent(current))
        XCTAssertEqual(f.coordinator.state.systemProxyTransition, .stopping)
    }

    @MainActor
    func testLateFailureCleanupCannotClearNewOnIntent() async {
        let f = RuntimeFlowFixture()
        let (started, signal) = AsyncStream<Void>.makeStream()
        let (release, resume) = AsyncStream<Void>.makeStream()
        var services = f.services()
        services.verifyUserAPI = { throw MockFailure.failed }
        services.stopUserProxy = {
            f.calls.append("stopUser")
            signal.yield(()); signal.finish()
            var iterator = release.makeAsyncIterator()
            _ = await iterator.next()
        }
        let old = f.request(systemProxy: true, tun: false)
        let task = Task { [services] in await f.run(old, services: services) }
        var iterator = started.makeAsyncIterator()
        _ = await iterator.next()
        let current = f.request(systemProxy: true, tun: true)
        resume.yield(()); resume.finish()
        await task.value
        XCTAssertFalse(f.calls.contains("apply:false"))
        XCTAssertFalse(f.calls.contains("reportError"))
        XCTAssertTrue(f.coordinator.isCurrent(current))
        XCTAssertTrue(f.switches.systemProxyEnabled)
    }

    @MainActor
    func testLateTunEnableCannotPublishStartedOrFailureForNewRequest() async {
        for shouldFail in [false, true] {
            let f = RuntimeFlowFixture()
            let (started, signal) = AsyncStream<Void>.makeStream()
            let (release, resume) = AsyncStream<Void>.makeStream()
            var services = f.services()
            services.enableTun = { _ in
                f.calls.append("enableTun")
                signal.yield(()); signal.finish()
                var iterator = release.makeAsyncIterator()
                _ = await iterator.next()
                if shouldFail { throw MockFailure.failed }
            }
            let old = f.request(systemProxy: false, tun: true)
            let task = Task { [services] in await f.run(old, services: services) }
            var iterator = started.makeAsyncIterator()
            _ = await iterator.next()
            let current = f.request(systemProxy: true, tun: false)
            resume.yield(()); resume.finish()
            await task.value
            XCTAssertFalse(f.calls.contains("heartbeat:new"))
            XCTAssertFalse(f.calls.contains("tun:failed"))
            XCTAssertFalse(f.calls.contains("verifyTun"))
            XCTAssertTrue(f.coordinator.isCurrent(current))
            XCTAssertTrue(f.switches.systemProxyEnabled)
            XCTAssertFalse(f.switches.tunEnabled)
        }
    }

    @MainActor
    func testTunReadinessIsAwaitedAndFailedReadinessDoesNotStartDelayRefresh() async {
        let f = RuntimeFlowFixture()
        let (ready, signal) = AsyncStream<Bool>.makeStream()
        let startup = Task {
            var iterator = ready.makeAsyncIterator()
            return await iterator.next() ?? false
        }
        var services = f.services()
        services.verifyTunStartup = { f.calls.append("verifyTun"); return startup }
        let request = f.request(systemProxy: false, tun: true)
        let task = Task { [services] in await f.run(request, services: services) }
        // A yield gives the main-actor flow a chance to reach the readiness await.
        await Task.yield()
        XCTAssertFalse(f.calls.contains { $0.hasPrefix("finish:") })
        signal.yield(false); signal.finish()
        await task.value
        XCTAssertEqual(f.calls.last, "finish:false")
    }

    @MainActor
    func testTunShutdownWaitDoesNotDelayUserProxyOrSwitchIntent() async {
        let f = RuntimeFlowFixture()
        let (started, signal) = AsyncStream<Void>.makeStream()
        let release = DispatchSemaphore(value: 0)
        var services = f.services()
        services.waitForTunStop = {
            signal.yield(()); signal.finish()
            _ = release.wait(timeout: .now() + 2)
        }
        await f.run(f.request(systemProxy: true, tun: false), services: services)
        XCTAssertEqual(f.calls.last, "finish:true", "不等待 TUN 回收才启动独立用户代理")
        var iterator = started.makeAsyncIterator()
        _ = await iterator.next()
        let current = f.request(systemProxy: false, tun: true)
        XCTAssertTrue(f.coordinator.isCurrent(current))
        release.signal()
    }

    @MainActor
    func testQueuedObsoleteSystemOperationIsSkippedBeforeSideEffects() async throws {
        let coordinator = RuntimeCoordinator()
        let (started, signal) = AsyncStream<Void>.makeStream()
        let release = DispatchSemaphore(value: 0)
        let ran = LockedValue(false)
        let blocker = Task {
            try await coordinator.performBlocking {
                signal.yield(()); signal.finish()
                guard release.wait(timeout: .now() + 2) == .success else { throw MockFailure.timedOut }
                return true
            }
        }
        var iterator = started.makeAsyncIterator()
        _ = await iterator.next()
        let old = coordinator.begin(input(systemProxy: false, tun: false))
        let queued = Task { try await coordinator.performBlocking(for: old) { ran.set(true) } }
        _ = coordinator.begin(input(systemProxy: true, tun: false))
        release.signal()
        _ = try await blocker.value
        do { try await queued.value; XCTFail("过时操作必须跳过") }
        catch { XCTAssertTrue(error is RuntimeCoordinator.OperationError) }
        XCTAssertFalse(ran.get())
    }
}

@MainActor
private final class RuntimeFlowFixture {
    let coordinator = RuntimeCoordinator()
    var calls: [String] = []
    var logs: [String] = []
    var userRunning = false
    var switches = RuntimeCoordinator.Switches(systemProxyEnabled: false, tunEnabled: false)

    func request(systemProxy: Bool, tun: Bool, force: Bool = false, refresh: Bool = true) -> RuntimeCoordinator.Request {
        switches = .init(systemProxyEnabled: systemProxy, tunEnabled: tun)
        coordinator.beginFeatureTransition(systemProxy: systemProxy ? .starting : .stopping, tun: tun ? .starting : .stopping)
        return coordinator.begin(.init(systemProxyEnabled: systemProxy, tunEnabled: tun, mixedProxyPort: 8123,
                                       reason: "mock", forceRestart: force, refreshNodeDelays: refresh))
    }

    func services() -> RuntimeCoordinator.Services {
        .init(
            tunStatus: { self.calls.append("status"); return .installedIdle },
            discoverTunNetwork: { _ in self.calls.append("network"); return .init(physicalInterface: "mock0", resolvedAddressesByHost: [:]) },
            prepareTunConfig: { _, _ in self.calls.append("prepare"); return "prepared mock" },
            enableTun: { _ in self.calls.append("enableTun") },
            disableTun: { self.calls.append("disableTun") },
            waitForTunStop: {},
            verifyTunStartup: { self.calls.append("verifyTun"); return Task { true } },
            userProxyIsRunning: { self.userRunning },
            stopUserProxy: { self.calls.append("stopUser"); self.userRunning = false },
            startUserProxy: { _ in self.calls.append("startUser"); self.userRunning = true },
            verifyUserAPI: { self.calls.append("verifyUser") },
            applySystemProxy: { self.calls.append("apply:\($0)") },
            stopUserProxyAndClearSystemProxy: { self.calls.append("stopAndClear"); self.userRunning = false },
            restoreSelectors: { self.calls.append("restore") },
            currentSwitches: { self.switches }
        )
    }

    func run(_ request: RuntimeCoordinator.Request, needsTun: Bool = true, services: RuntimeCoordinator.Services? = nil) async {
        let plan = RuntimeCoordinator.Plan(tunNeedsReconcile: needsTun, userProxyURL: URL(fileURLWithPath: "/mock/config.json"),
                                           userConfigText: "mock config", startedAt: Date())
        await coordinator.converge(request, plan: plan, services: services ?? self.services()) { event in
            switch event {
            case .log(let text): self.logs.append(text)
            case .tunResumed: self.calls.append("heartbeat:resume")
            case .tunStarted: self.calls.append("heartbeat:new")
            case .tunWillStop: self.calls.append("heartbeat:stop")
            case .tunStopped: self.calls.append("tun:stopped")
            case .tunFailed:
                self.calls.append("tun:failed")
                self.switches = .init(systemProxyEnabled: self.switches.systemProxyEnabled, tunEnabled: false)
            case .userProxyFailed:
                self.calls.append("proxy:failed")
                self.switches = .init(systemProxyEnabled: false, tunEnabled: self.switches.tunEnabled)
            case .reportStartupError: self.calls.append("reportError")
            case .userProxyClosing: self.calls.append("proxy:closing")
            case .shutdownFailed: self.calls.append("shutdownError")
            case .userProxyReady: self.calls.append("proxy:ready")
            case .finished(let refresh): self.calls.append("finish:\(refresh)")
            }
        }
    }
}

// MARK: - Lifecycle, Reload, Configuration Update & Error Presentation

extension RuntimeCoordinatorTests {
    @MainActor
    func testDelayedCallbackRunsOnlyForItsOriginalGeneration() async {
        for delay: TimeInterval in [2, 3] {
            let coordinator = RuntimeCoordinator()
            var calls = 0
            let task = coordinator.schedule(after: delay, sleep: { seconds in XCTAssertEqual(seconds, delay) }) { calls += 1 }
            await task.value
            XCTAssertEqual(calls, 1)
        }
    }

    @MainActor
    func testNewSwitchCancelsWakeAndSelectorRestoreCallbacks() async {
        for delay: TimeInterval in [2, 3] {
            let coordinator = RuntimeCoordinator()
            let started = AsyncGate()
            let release = AsyncGate()
            var called = false
            let task = coordinator.schedule(after: delay, sleep: { _ in
                started.signal()
                await release.wait()
            }) { called = true }
            await started.wait()
            _ = coordinator.begin(Self.lifecycleInput(tun: false))
            release.signal()
            await task.value
            XCTAssertFalse(called)
        }
    }

    @MainActor
    func testShutdownIsTerminalDoesNotTouchUnownedServicesAndDrainsStartup() async throws {
        let terminal = LifecycleFixture()
        let old = terminal.coordinator.begin(Self.lifecycleInput(tun: true))
        let first = terminal.stop()
        let duplicate = terminal.stop()
        XCTAssertFalse(terminal.coordinator.isCurrent(old))
        XCTAssertTrue(terminal.coordinator.state.isTerminating)
        XCTAssertFalse(terminal.coordinator.isCurrent(terminal.coordinator.begin(Self.lifecycleInput(tun: true))))
        await first.value
        await duplicate.value
        await terminal.stop().value
        XCTAssertEqual(terminal.trace.get(), ["cancel", "disable", "disable", "stop", "clear"])
        XCTAssertEqual(terminal.events.filter { $0 == "finished:false" }.count, 1)
        XCTAssertFalse(terminal.trace.get().contains { $0.hasPrefix("wait:") }, "退出不能等待 TUN 网卡回收")

        let postStopRequest = terminal.coordinator.begin(Self.lifecycleInput(tun: true))
        do {
            try await terminal.coordinator.performBlocking(for: postStopRequest) { XCTFail("退出后不得执行新的系统操作") }
            XCTFail("应拒绝退出后的操作")
        } catch { XCTAssertTrue(error is RuntimeCoordinator.OperationError) }
        await terminal.coordinator.schedule(after: 2, sleep: { _ in XCTFail("退出后不应再安排等待") }) {
            XCTFail("退出后不应执行回调")
        }.value
        let reloadedAfterExit = await terminal.reload("after exit")
        XCTAssertFalse(reloadedAfterExit)

        let unowned = LifecycleFixture()
        await unowned.stop(disableTun: false, stopProxy: false, clearProxy: false).value
        XCTAssertEqual(unowned.trace.get(), ["cancel"])
        XCTAssertEqual(unowned.events, ["finished:false"])

        let draining = LifecycleFixture()
        let inFlight = draining.coordinator.begin(Self.lifecycleInput(tun: true))
        let started = AsyncGate()
        let release = DispatchSemaphore(value: 0)
        let startup = Task {
            try await draining.coordinator.performBlocking(for: inFlight) { [trace = draining.trace, request = draining.requestFile] in
                started.signal()
                guard release.wait(timeout: .now() + 2) == .success else { throw LifecycleFailure.timedOut }
                request.set(true)
                trace.mutate { $0.append("late enable") }
            }
        }
        await started.wait()
        let cleanup = draining.stop()
        XCTAssertTrue(draining.coordinator.state.isTerminating, "主线程立即接受退出，不等待旧操作")
        XCTAssertFalse(draining.events.contains("finished:false"))
        release.signal()
        try await startup.value
        await cleanup.value
        XCTAssertFalse(draining.requestFile.get(), "排队收尾后必须再次删除迟到的启动请求")
        XCTAssertEqual(draining.trace.get(), ["cancel", "disable", "late enable", "disable", "stop", "clear"])
    }

    @MainActor
    func testNonterminalStopWaitModesAndSupersession() async {
        let superseded = LifecycleFixture()
        let cleanup = superseded.stop(terminating: false)
        let latest = superseded.coordinator.begin(Self.lifecycleInput(tun: true))
        await cleanup.value
        XCTAssertTrue(superseded.coordinator.isCurrent(latest))
        XCTAssertEqual(superseded.trace.get(), ["cancel", "disable"])
        XCTAssertFalse(superseded.events.contains { $0.hasPrefix("finished:") })

        let syncFixture = LifecycleFixture()
        await syncFixture.stop(terminating: false, synchronous: true).value
        XCTAssertEqual(syncFixture.trace.get(), ["cancel", "disable", "disable", "wait:8.0", "stop", "clear"])
        XCTAssertTrue(syncFixture.events.contains("warning"))
        XCTAssertEqual(syncFixture.events.last, "finished:true")
        XCTAssertFalse(syncFixture.coordinator.state.isTerminating)

        let bgFixture = LifecycleFixture()
        let warned = AsyncGate()
        bgFixture.onWarning = { warned.signal() }
        await bgFixture.stop(terminating: false, synchronous: false).value
        XCTAssertTrue(bgFixture.events.contains("finished:true"))
        await warned.wait()
        XCTAssertTrue(bgFixture.trace.get().contains("wait:6.0"))

        let ownership = RuntimeCoordinator()
        _ = ownership.begin(Self.lifecycleInput(tun: true))
        _ = ownership.begin(Self.lifecycleInput(tun: false))
        XCTAssertTrue(ownership.state.hasRequestedTun)
        XCTAssertFalse(ownership.state.hasRequestedProxy)
    }

    @MainActor
    func testReloadOrderingFailurePreservationAndConcurrencyCancellation() async throws {
        let ok = LifecycleFixture()
        let succeeded = await ok.reload("node change")
        XCTAssertTrue(succeeded)
        XCTAssertEqual(ok.trace.get(), ["discover:node change", "prepare:node change", "write:node change"])
        XCTAssertTrue(ok.events.contains("reloaded"))

        let failing = LifecycleFixture()
        let baseServices = failing.reloadServices()
        let failServices = RuntimeCoordinator.ReloadServices(
            discover: baseServices.discover, prepare: baseServices.prepare,
            write: { _ in throw LifecycleFailure.failed }, tunEnabled: baseServices.tunEnabled
        )
        let failed = await failing.reload("mock", services: failServices)
        XCTAssertFalse(failed)
        XCTAssertFalse(failing.events.contains("reloaded"))
        XCTAssertTrue(failing.events.contains { $0.contains("保持当前运行不变") })
        XCTAssertFalse(failing.trace.get().contains("stop"))

        let dropped = LifecycleFixture()
        let dropStarted = AsyncGate()
        let dropRelease = AsyncGate()
        let droppedOrig = dropped.reloadServices()
        let dropServices = RuntimeCoordinator.ReloadServices(discover: { _ in
            dropStarted.signal()
            await dropRelease.wait()
            return .init(physicalInterface: nil, resolvedAddressesByHost: [:])
        }, prepare: droppedOrig.prepare, write: droppedOrig.write, tunEnabled: droppedOrig.tunEnabled)
        let droppedTask = Task { await dropped.reload("old", services: dropServices) }
        await dropStarted.wait()
        _ = dropped.coordinator.begin(Self.lifecycleInput(tun: false))
        dropRelease.signal()
        let dropResult = await droppedTask.value
        XCTAssertFalse(dropResult)
        XCTAssertTrue(dropped.trace.get().isEmpty)
        XCTAssertFalse(dropped.events.contains("reloaded"))

        let racer = LifecycleFixture()
        let raceStarted = AsyncGate()
        let raceRelease = AsyncGate()
        let raceOrig = racer.reloadServices()
        let raceServices = RuntimeCoordinator.ReloadServices(discover: { _ in
            raceStarted.signal()
            await raceRelease.wait()
            return .init(physicalInterface: nil, resolvedAddressesByHost: [:])
        }, prepare: raceOrig.prepare, write: raceOrig.write, tunEnabled: raceOrig.tunEnabled)
        let firstRace = Task { await racer.reload("first", services: raceServices) }
        await raceStarted.wait()
        let latestRace = await racer.reload("latest")
        XCTAssertTrue(latestRace)
        raceRelease.signal()
        let firstRaceResult = await firstRace.value
        XCTAssertFalse(firstRaceResult)
        XCTAssertEqual(racer.trace.get(), ["discover:latest", "prepare:latest", "write:latest"])

        let queued = LifecycleFixture()
        let blocked = AsyncGate()
        let release = DispatchSemaphore(value: 0)
        let blocker = Task {
            try await queued.coordinator.performBlocking {
                blocked.signal()
                guard release.wait(timeout: .now() + 2) == .success else { throw LifecycleFailure.timedOut }
            }
        }
        await blocked.wait()
        let (prepared, signalPrepared) = AsyncStream<String>.makeStream()
        let qOrig = queued.reloadServices()
        let qServices = RuntimeCoordinator.ReloadServices(discover: qOrig.discover, prepare: { source, network in
            signalPrepared.yield(source)
            return try qOrig.prepare(source, network)
        }, write: qOrig.write, tunEnabled: qOrig.tunEnabled)
        let qFirst = Task { await queued.reload("first", services: qServices) }
        var iterator = prepared.makeAsyncIterator()
        let qFirstPrepared = await iterator.next()
        XCTAssertEqual(qFirstPrepared, "first")
        let qLatest = Task { await queued.reload("latest", services: qServices) }
        let qLatestPrepared = await iterator.next()
        XCTAssertEqual(qLatestPrepared, "latest")
        release.signal()
        try await blocker.value
        let qOldResult = await qFirst.value
        let qNewResult = await qLatest.value
        XCTAssertFalse(qOldResult)
        XCTAssertTrue(qNewResult)
        XCTAssertEqual(queued.trace.get().filter { $0.hasPrefix("write:") }, ["write:latest"])
        signalPrepared.finish()
    }

    @MainActor
    func testRuntimeConfigurationUpdateOrderRollbackAndSupersession() async throws {
        enum UpdateFailure: Error { case update }

        var events: [String] = []
        let applied = try await RuntimeConfigurationUpdate.apply(tun: true, proxy: true, services: .init(
            current: { true }, updateTun: { events.append("tun") },
            updateProxy: { events.append("proxy") }, restoreTun: { events.append("restore") }
        ))
        XCTAssertTrue(applied)
        XCTAssertEqual(events, ["tun", "proxy"])

        var rollbackEvents: [String] = []
        do {
            _ = try await RuntimeConfigurationUpdate.apply(tun: true, proxy: true, services: .init(
                current: { true }, updateTun: { rollbackEvents.append("tun") },
                updateProxy: { rollbackEvents.append("proxy"); throw UpdateFailure.update },
                restoreTun: { rollbackEvents.append("restore") }
            ))
            XCTFail("应报告失败而不是显示已生效")
        } catch UpdateFailure.update {}
        XCTAssertEqual(rollbackEvents, ["tun", "proxy", "restore"])

        var current = true
        var supersededEvents: [String] = []
        let supersededApplied = try await RuntimeConfigurationUpdate.apply(tun: true, proxy: true, services: .init(
            current: { current }, updateTun: { supersededEvents.append("tun"); current = false },
            updateProxy: { supersededEvents.append("proxy") }, restoreTun: { supersededEvents.append("restore") }
        ))
        XCTAssertFalse(supersededApplied)
        XCTAssertEqual(supersededEvents, ["tun"])
    }

    func testErrorPresentationTimeoutClassificationAndNonModalContext() {
        for description in ["The request timed out.", "请求超时", "unrelated localized description"] {
            let error = NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut, userInfo: [NSLocalizedDescriptionKey: description])
            XCTAssertTrue(ErrorPresentation.isTimeout(error))
        }
        XCTAssertFalse(ErrorPresentation.isTimeout(NSError.user("超时规则不是合法规则")))
        XCTAssertFalse(ErrorPresentation.isTimeout(URLError(.cannotConnectToHost)))

        let wrapper = NSError(domain: "TungBox", code: 1, userInfo: [
            NSUnderlyingErrorKey: URLError(.timedOut), NSLocalizedDescriptionKey: "模式同步失败"
        ])
        XCTAssertTrue(ErrorPresentation.isTimeout(wrapper))
        let wrappedFailure = ErrorPresentation.runtimeFailure(wrapper, operation: .systemProxyStart)
        XCTAssertFalse(wrappedFailure.presentsDialog)
        XCTAssertTrue(wrappedFailure.message.hasPrefix("系统代理启动失败："))
        XCTAssertTrue(wrappedFailure.message.contains("超时"))
        XCTAssertFalse(wrappedFailure.message.contains("TUN"))

        for operation: ErrorPresentation.RuntimeOperation in [.tunStart, .systemProxyStart, .systemProxyStop, .tunControlVerification, .modeSynchronization] {
            let failure = ErrorPresentation.runtimeFailure(URLError(.timedOut), operation: operation)
            XCTAssertFalse(failure.presentsDialog)
            XCTAssertTrue(failure.message.hasPrefix(operation.title + "："))
            XCTAssertFalse(failure.message.contains("The request timed out"))
        }

        let tunControl = ErrorPresentation.runtimeFailure(URLError(.timedOut), operation: .tunControlVerification)
        XCTAssertEqual(tunControl.message, "TUN 启动失败：本地控制接口 \(TungBoxConfig.tunDaemonClashPort) 响应超时，已停止 TUN。请查看 TUN 日志后重试。")
        XCTAssertFalse(tunControl.presentsDialog)
        XCTAssertFalse(tunControl.message.contains("认证失败"))

        let explicit = NSError.user("本地控制接口未拒绝无认证请求")
        let quietFailure = ErrorPresentation.runtimeFailure(explicit, operation: .tunControlVerification, allowDialog: false)
        XCTAssertFalse(quietFailure.presentsDialog)
        XCTAssertTrue(quietFailure.message.contains("\(TungBoxConfig.tunDaemonClashPort) 校验失败，已停止 TUN"))
        XCTAssertTrue(quietFailure.message.contains(explicit.localizedDescription))

        let startFailure = ErrorPresentation.runtimeFailure(NSError.user("TUN 服务不可用：未安装"), operation: .tunStart)
        XCTAssertTrue(startFailure.presentsDialog)
        XCTAssertEqual(startFailure.message, "TUN 启动失败：TUN 服务不可用：未安装")
    }

    private static func lifecycleInput(tun: Bool) -> RuntimeCoordinator.Input {
        .init(systemProxyEnabled: false, tunEnabled: tun, mixedProxyPort: 7890,
              reason: "mock", forceRestart: false, refreshNodeDelays: false)
    }
}

private enum LifecycleFailure: Error { case failed, timedOut }

@MainActor
private final class LifecycleFixture {
    let coordinator = RuntimeCoordinator()
    let trace = LockedValue<[String]>([])
    let requestFile = LockedValue(false)
    var events: [String] = []
    var onWarning: (() -> Void)?

    func stop(disableTun: Bool = true, stopProxy: Bool = true, clearProxy: Bool = true,
              terminating: Bool = true, synchronous: Bool = true) -> Task<Void, Never> {
        let trace = trace
        let requestFile = requestFile
        return coordinator.shutdown(.init(disableTun: disableTun, stopUserProxy: stopProxy, clearSystemProxy: clearProxy,
                                           synchronously: synchronous, isTerminating: terminating), services: .init(
            cancelTasks: { trace.mutate { $0.append("cancel") } },
            disableTun: { requestFile.set(false); trace.mutate { $0.append("disable") } },
            waitForTunStop: { timeout in
                XCTAssertFalse(Thread.isMainThread)
                trace.mutate { $0.append("wait:\(timeout)") }
                return .init(success: false, residue: "mock residue")
            },
            stopUserProxy: { trace.mutate { $0.append("stop") } },
            clearSystemProxy: { trace.mutate { $0.append("clear") } }
        )) { self.record($0) }
    }

    func reloadServices() -> RuntimeCoordinator.ReloadServices {
        let trace = trace
        return .init(discover: { source in
            self.trace.mutate { $0.append("discover:\(source)") }
            return .init(physicalInterface: "mock0", resolvedAddressesByHost: [:])
        }, prepare: { source, _ in
            self.trace.mutate { $0.append("prepare:\(source)") }
            return source
        }, write: { source in trace.mutate { $0.append("write:\(source)") } }, tunEnabled: { true })
    }

    func reload(_ source: String, services: RuntimeCoordinator.ReloadServices? = nil) async -> Bool {
        await coordinator.reloadTun(source: source, services: services ?? reloadServices()) { record($0) }
    }

    func record(_ event: RuntimeCoordinator.LifecycleEvent) {
        switch event {
        case .log(let text): events.append(text)
        case .tunReloaded: events.append("reloaded")
        case .tunStopWarning: events.append("warning"); onWarning?()
        case .shutdownFinished(let refresh): events.append("finished:\(refresh)")
        }
    }
}
