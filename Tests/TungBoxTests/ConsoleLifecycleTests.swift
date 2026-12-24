import AppKit
import XCTest
@testable import TungBox

final class ConsoleLifecycleTests: XCTestCase {
    @MainActor
    private func withIsolatedController(
        _ body: @MainActor (MainWindowController, URL) async throws -> Void
    ) async throws {
        _ = NSApplication.shared
        let trackedKeys = [
            "tunEnabled",
            "systemProxyDefaultEnabled",
            "selectedSubscriptionIndex",
            "activeSubscriptionID",
            "startSilently"
        ]
        var backup: [String: Any?] = [:]
        for key in trackedKeys {
            backup[key] = UserDefaults.standard.object(forKey: key)
        }
        UserDefaults.standard.set(false, forKey: "tunEnabled")
        defer {
            for (key, value) in backup {
                if let value { UserDefaults.standard.set(value, forKey: key) }
                else { UserDefaults.standard.removeObject(forKey: key) }
            }
        }

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("TungBox-ConsoleLifecycle-\(UUID().uuidString)")
        let store = Store(baseURL: root)
        let proxyManager = SystemProxyManager(commandRunner: { _, _, _ in "" }, settingsReader: { nil })
        let controller = MainWindowController(
            store: store,
            systemProxyManager: proxyManager,
            runtimePortProbe: RuntimePortProbe(),
            runtimeCoordinator: RuntimeCoordinator(),
            makeRunner: { Runner(store: $0) }
        )
        defer { try? FileManager.default.removeItem(at: root) }
        do {
            try await body(controller, root)
        } catch {
            await tearDownAndStop(controller)
            throw error
        }
        await tearDownAndStop(controller)
    }

    @MainActor
    private func tearDownAndStop(_ controller: MainWindowController) async {
        controller.teardownConsoleWindow()
        if let item = controller.statusItem {
            NSStatusBar.system.removeStatusItem(item)
            controller.statusItem = nil
        }
        await controller.stopService(clearSystemProxySynchronously: true, isTerminating: true).value
    }

    @MainActor
    func testPageViewportUsesNonzeroDimensionsUntilFirstLayout() {
        let viewport = PageViewport()
        let page = NSView()
        viewport.install(page)
        let dimensions = page.constraints.filter {
            $0.firstItem === page && ($0.firstAttribute == .width || $0.firstAttribute == .height)
        }
        XCTAssertEqual(dimensions.count, 2)
        XCTAssertTrue(dimensions.allSatisfy { $0.constant > 0 })
        viewport.setFrameSize(NSSize(width: 950, height: 720))
        viewport.layoutSubtreeIfNeeded()
        XCTAssertEqual(page.frame.size, viewport.bounds.size)
        XCTAssertEqual(dimensions.first { $0.firstAttribute == .width }?.constant, 950)
        XCTAssertEqual(dimensions.first { $0.firstAttribute == .height }?.constant, 720)
    }

    @MainActor
    func testConsoleTabViewSupportsDeferredPageInstallation() {
        let tabView = ConsoleTabView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))

        let eagerItem = NSTabViewItem(identifier: "eager")
        eagerItem.view = NSView()
        tabView.addTabViewItem(eagerItem)

        tabView.addDeferredTabViewItem(identifier: "deferred", label: "Deferred")
        let deferredItem = tabView.tabViewItem(at: 1)

        XCTAssertTrue(tabView.hasInstalledPage(at: 0))
        XCTAssertFalse(tabView.hasInstalledPage(at: 1))
        XCTAssertTrue(deferredItem.view is PageViewport)

        let lazyPage = NSView()
        tabView.installPage(lazyPage, at: 1)
        XCTAssertTrue(tabView.hasInstalledPage(at: 1))
        XCTAssertTrue(lazyPage.superview === deferredItem.view)
    }

    @MainActor
    func testHeadlessLaunchMountAllTabsTeardownAndRemountPreservesStateWithoutLeakGrowth() async throws {
        try await withIsolatedController { controller, _ in
            // 1. Headless launch allocates no console UI or log storage.
            XCTAssertNil(controller.window)
            XCTAssertFalse(controller.isConsoleWindowLoaded)
            XCTAssertNil(controller.split)
            XCTAssertNil(controller.pages)
            XCTAssertTrue(controller.loadedTabIndices.isEmpty)
            XCTAssertTrue(controller.themeObservers.isEmpty)
            XCTAssertNil(controller.logsStorage)
            XCTAssertGreaterThanOrEqual(controller.profiles.count, 1)
            XCTAssertFalse(controller.editor.string.isEmpty)

            @MainActor
            func mountAllTabsAndSettings() {
                controller.ensureConsoleWindowLoaded()
                for page in ConsolePage.allCases where page != .home {
                    controller.selectPage(page)
                }
                for subpageIndex in 1..<SettingsPageNavigation.titles.count {
                    controller.showSettingsSubpage(at: subpageIndex)
                }
            }

            @MainActor
            func constraintCounts() -> [Int] {
                [
                    controller.statusChip,
                    controller.tunStatusChip,
                    controller.modeControl,
                    controller.nodesModeControl,
                    controller.trafficPeriodControl,
                    controller.externalIPRefreshButton,
                    controller.ruleSearchField,
                    controller.connectionFilterField,
                    controller.dnsLocalServerField,
                    controller.tunStackPopup,
                    controller.trayIconStylePopup,
                    controller.tunServiceToggleButton
                ].map { $0.constraints.count }
            }

            // 2. First mount initializes only tab 0 initially, then lazily loads remaining tabs/subpages.
            controller.ensureConsoleWindowLoaded()
            XCTAssertNotNil(controller.window)
            XCTAssertTrue(controller.isConsoleWindowLoaded)
            XCTAssertEqual(controller.loadedTabIndices, [0])

            mountAllTabsAndSettings()
            XCTAssertEqual(controller.loadedTabIndices, Set(ConsolePage.allCases.map(\.rawValue)))
            XCTAssertNotNil(controller.logsStorage)
            XCTAssertEqual(controller.settingsPages.count, SettingsPageNavigation.titles.count)
            XCTAssertFalse(controller.themeObservers.isEmpty)
            XCTAssertEqual(controller.rulesTable.tableColumns.count, RuleTableLayout.columns.count)
            XCTAssertEqual(controller.connectionsTable.tableColumns.count, 8)
            XCTAssertEqual(controller.subscriptionTable.tableColumns.count, 1)

            let cycle1Observers = controller.themeObservers.count
            let cycle1Constraints = constraintCounts()

            let savedProfileIDs = controller.profiles.map(\.id)
            let savedConfig = controller.editor.string
            controller.appendLog("[LifecycleTest] keep background log buffer\n")
            let savedLogBuffer = controller.logBuffer
            let mockConn = ConnectionInfo(id: "c1", network: "tcp", status: "active", source: "127.0.0.1:1000", destination: "example.com:443", rule: "rule", outbound: "proxy", upload: 10, download: 20)
            controller.connections = [mockConn]
            controller.prevConnections = [mockConn]

            // 3. Teardown releases UI/observers and connection snapshots while keeping background runtime state intact.
            controller.teardownConsoleWindow()
            XCTAssertNil(controller.window)
            XCTAssertFalse(controller.isConsoleWindowLoaded)
            XCTAssertNil(controller.split)
            XCTAssertNil(controller.pages)
            XCTAssertTrue(controller.loadedTabIndices.isEmpty)
            XCTAssertTrue(controller.settingsPages.isEmpty)
            XCTAssertTrue(controller.themeObservers.isEmpty)
            XCTAssertTrue(controller.navButtons.isEmpty)
            XCTAssertNil(controller.logLevelButtons)
            XCTAssertNil(controller.logsStorage)
            XCTAssertTrue(controller.ruleRows.isEmpty)
            XCTAssertTrue(controller.displayedConnections.isEmpty)
            XCTAssertTrue(controller.connections.isEmpty)
            XCTAssertTrue(controller.prevConnections.isEmpty)
            XCTAssertFalse(controller.pendingHeapReliefWorkItems.isEmpty)
            XCTAssertEqual(controller.profiles.map(\.id), savedProfileIDs)
            XCTAssertEqual(controller.editor.string, savedConfig)
            XCTAssertEqual(controller.logBuffer, savedLogBuffer)

            // 4. Repeated remount -> teardown cycles cancel pending heap relief and do not leak columns, observers, or constraints.
            controller.ensureConsoleWindowLoaded()
            XCTAssertTrue(controller.pendingHeapReliefWorkItems.isEmpty)
            mountAllTabsAndSettings()
            controller.teardownConsoleWindow()
            mountAllTabsAndSettings()
            XCTAssertEqual(controller.rulesTable.tableColumns.count, RuleTableLayout.columns.count)
            XCTAssertEqual(controller.connectionsTable.tableColumns.count, 8)
            XCTAssertEqual(controller.subscriptionTable.tableColumns.count, 1)
            XCTAssertEqual(controller.themeObservers.count, cycle1Observers)
            XCTAssertEqual(constraintCounts(), cycle1Constraints)
        }
    }

    @MainActor
    func testTeardownGuardIgnoresStaleWindowAndTearsDownClosedMatchingWindow() async throws {
        try await withIsolatedController { controller, _ in
            controller.ensureConsoleWindowLoaded()
            let activeWindow = try XCTUnwrap(controller.window)

            let staleWindow = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
                styleMask: [.titled],
                backing: .buffered,
                defer: true
            )
            staleWindow.isReleasedWhenClosed = false
            controller.teardownConsoleWindow(matching: staleWindow)
            XCTAssertTrue(controller.isConsoleWindowLoaded)
            XCTAssertTrue(controller.window === activeWindow)

            XCTAssertFalse(activeWindow.isVisible)
            controller.teardownConsoleWindow(matching: activeWindow)
            XCTAssertFalse(controller.isConsoleWindowLoaded)
            XCTAssertNil(controller.window)
        }
    }
}
