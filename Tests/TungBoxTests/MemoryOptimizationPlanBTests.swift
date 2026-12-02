import AppKit
import XCTest
@testable import TungBox

final class MemoryOptimizationPlanBTests: XCTestCase {
    @MainActor
    private func makeIsolatedController(baseURL: URL) -> MainWindowController {
        _ = NSApplication.shared
        let store = Store(baseURL: baseURL)
        let proxyManager = SystemProxyManager(
            commandRunner: { _, _, _ in "" },
            settingsReader: { nil }
        )
        return MainWindowController(
            store: store,
            systemProxyManager: proxyManager,
            runtimePortProbe: RuntimePortProbe(),
            runtimeCoordinator: RuntimeCoordinator(),
            makeRunner: { Runner(store: $0) }
        )
    }

    @MainActor
    private func cleanUp(_ controller: MainWindowController, root: URL) async {
        controller.teardownConsoleWindow()
        if let item = controller.statusItem {
            NSStatusBar.system.removeStatusItem(item)
            controller.statusItem = nil
        }
        await controller.stopService(clearSystemProxySynchronously: true, isTerminating: true).value
        try? FileManager.default.removeItem(at: root)
    }

    private func snapshotUserDefaults() -> [String: Any?] {
        let keys = [
            "tunEnabled",
            "systemProxyDefaultEnabled",
            "selectedSubscriptionIndex",
            "activeSubscriptionID",
            "startSilently"
        ]
        var snapshot: [String: Any?] = [:]
        for key in keys {
            snapshot[key] = UserDefaults.standard.object(forKey: key)
        }
        return snapshot
    }

    private func restoreUserDefaults(_ snapshot: [String: Any?]) {
        for (key, value) in snapshot {
            if let value {
                UserDefaults.standard.set(value, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
    }

    @MainActor
    func testControllerStartsHeadlessWithoutAllocatingConsoleWindow() async throws {
        let defaultsBackup = snapshotUserDefaults()
        UserDefaults.standard.set(false, forKey: "tunEnabled")
        defer { restoreUserDefaults(defaultsBackup) }

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("TungBox-PlanB-\(UUID().uuidString)")
        let controller = makeIsolatedController(baseURL: root)

        XCTAssertNil(controller.window)
        XCTAssertFalse(controller.isConsoleWindowLoaded)
        XCTAssertNil(controller.split)
        XCTAssertNil(controller.pages)
        XCTAssertTrue(controller.loadedTabIndices.isEmpty)
        XCTAssertTrue(controller.themeObservers.isEmpty)
        XCTAssertNil(controller.logsStorage)
        XCTAssertGreaterThanOrEqual(controller.profiles.count, 1)
        XCTAssertFalse(controller.editor.string.isEmpty)

        await cleanUp(controller, root: root)
    }

    @MainActor
    func testShowAndTeardownFreesWindowTabsLogsAndObserversWhilePreservingRuntimeState() async throws {
        let defaultsBackup = snapshotUserDefaults()
        UserDefaults.standard.set(false, forKey: "tunEnabled")
        defer { restoreUserDefaults(defaultsBackup) }

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("TungBox-PlanB-\(UUID().uuidString)")
        let controller = makeIsolatedController(baseURL: root)

        controller.ensureConsoleWindowLoaded()
        XCTAssertNotNil(controller.window)
        XCTAssertTrue(controller.isConsoleWindowLoaded)
        XCTAssertEqual(controller.loadedTabIndices, [0])

        for index in 1...6 {
            controller.selectPage(at: index)
        }
        for subpageIndex in 1..<SettingsPageNavigation.titles.count {
            controller.showSettingsSubpage(at: subpageIndex)
        }

        XCTAssertEqual(controller.loadedTabIndices, Set(0...6))
        XCTAssertNotNil(controller.logsStorage)
        XCTAssertEqual(controller.settingsPages.count, SettingsPageNavigation.titles.count)
        XCTAssertFalse(controller.themeObservers.isEmpty)
        XCTAssertEqual(controller.rulesTable.tableColumns.count, RuleTableLayout.columns.count)
        XCTAssertEqual(controller.connectionsTable.tableColumns.count, 8)
        XCTAssertEqual(controller.subscriptionTable.tableColumns.count, 1)

        let savedProfileIDs = controller.profiles.map(\.id)
        let savedConfig = controller.editor.string
        controller.appendLog("[PlanBTest] keep background log buffer\n")
        let savedLogBuffer = controller.logBuffer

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
        XCTAssertEqual(controller.profiles.map(\.id), savedProfileIDs)
        XCTAssertEqual(controller.editor.string, savedConfig)
        XCTAssertEqual(controller.logBuffer, savedLogBuffer)

        await cleanUp(controller, root: root)
    }

    @MainActor
    func testRepeatedMountAndTeardownDoesNotAccumulateColumnsObserversOrConstraints() async throws {
        let defaultsBackup = snapshotUserDefaults()
        UserDefaults.standard.set(false, forKey: "tunEnabled")
        defer { restoreUserDefaults(defaultsBackup) }

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("TungBox-PlanB-\(UUID().uuidString)")
        let controller = makeIsolatedController(baseURL: root)

        func mountAllTabsAndSettings() {
            controller.ensureConsoleWindowLoaded()
            for index in 1...6 {
                controller.selectPage(at: index)
            }
            for subpageIndex in 1..<SettingsPageNavigation.titles.count {
                controller.showSettingsSubpage(at: subpageIndex)
            }
        }

        func snapshotConstraintCounts() -> [Int] {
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

        mountAllTabsAndSettings()
        let cycle1ThemeObservers = controller.themeObservers.count
        let cycle1ConstraintCounts = snapshotConstraintCounts()
        controller.teardownConsoleWindow()

        mountAllTabsAndSettings()
        controller.teardownConsoleWindow()

        mountAllTabsAndSettings()
        XCTAssertEqual(controller.rulesTable.tableColumns.count, RuleTableLayout.columns.count)
        XCTAssertEqual(controller.connectionsTable.tableColumns.count, 8)
        XCTAssertEqual(controller.subscriptionTable.tableColumns.count, 1)
        XCTAssertEqual(controller.themeObservers.count, cycle1ThemeObservers)
        XCTAssertEqual(snapshotConstraintCounts(), cycle1ConstraintCounts)

        await cleanUp(controller, root: root)
    }

    @MainActor
    func testTeardownGuardIgnoresStaleOrVisibleReopenedWindow() async throws {
        let defaultsBackup = snapshotUserDefaults()
        UserDefaults.standard.set(false, forKey: "tunEnabled")
        defer { restoreUserDefaults(defaultsBackup) }

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("TungBox-PlanB-\(UUID().uuidString)")
        let controller = makeIsolatedController(baseURL: root)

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

        activeWindow.orderFront(nil)
        if activeWindow.isVisible {
            controller.teardownConsoleWindow(matching: activeWindow)
            XCTAssertTrue(controller.isConsoleWindowLoaded)
            XCTAssertTrue(controller.window === activeWindow)
            activeWindow.orderOut(nil)
        }

        await cleanUp(controller, root: root)
    }
}
