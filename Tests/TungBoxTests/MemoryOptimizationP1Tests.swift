import AppKit
import XCTest
@testable import TungBox

final class MemoryOptimizationP1Tests: XCTestCase {
    func testTrafficHistoryRetentionDayKeyMatchesISOFormatterAcrossTimeZones() {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"

        let timeZones = [
            TimeZone(secondsFromGMT: 0)!,
            TimeZone(identifier: "Asia/Shanghai")!,
            TimeZone(identifier: "America/New_York")!
        ]
        let dates = [
            Date(timeIntervalSince1970: 1_709_164_799), // 2024-02-28 23:59:59 UTC
            Date(timeIntervalSince1970: 1_709_164_800), // 2024-02-29 00:00:00 UTC (leap day)
            Date(timeIntervalSince1970: 1_709_251_199), // 2024-02-29 23:59:59 UTC
            Date(timeIntervalSince1970: 1_704_067_199), // 2023-12-31 23:59:59 UTC
            Date(timeIntervalSince1970: 1_704_067_200)  // 2024-01-01 00:00:00 UTC
        ]

        for tz in timeZones {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = tz
            formatter.calendar = calendar
            formatter.timeZone = tz
            for date in dates {
                XCTAssertEqual(
                    TrafficHistoryRetention.dayKey(for: date, calendar: calendar),
                    formatter.string(from: date),
                    "Mismatch for tz=\(tz.identifier) date=\(date)"
                )
            }
        }
    }

    func testTrafficTrendStoreLast7DaysProducesValidMonthDayLabels() {
        let data = TrafficTrendStore.trendData(
            for: .last7Days,
            totalUploadBytes: 128 * 1024 * 1024,
            totalDownloadBytes: 256 * 1024 * 1024
        )
        XCTAssertEqual(data.xLabels.count, 7)
        for label in data.xLabels {
            let parts = label.split(separator: "-")
            XCTAssertEqual(parts.count, 2, "Expected MM-dd label, got \(label)")
            XCTAssertEqual(parts[0].count, 2)
            XCTAssertEqual(parts[1].count, 2)
        }
    }

    @MainActor
    func testMD3ColorsUseSRGBAndCacheInvalidatesOnThemeOrSchemeChange() {
        let originalDark = MD3.isDark
        let originalScheme = MD3.currentSchemeIndex
        let hadSchemeDefault = UserDefaults.standard.object(forKey: "MD3ColorSchemeIndex")
        defer {
            MD3.isDark = originalDark
            MD3.currentSchemeIndex = originalScheme
            if hadSchemeDefault == nil {
                UserDefaults.standard.removeObject(forKey: "MD3ColorSchemeIndex")
            }
        }

        MD3.isDark = false
        MD3.currentSchemeIndex = 0
        let firstPrimary = MD3.primary
        let secondPrimary = MD3.primary
        let lightSurface = MD3.surfaceContainer
        XCTAssertTrue(firstPrimary === secondPrimary, "Cached palette should reuse color instances")
        XCTAssertEqual(firstPrimary.colorSpace, .sRGB)
        XCTAssertEqual(lightSurface.colorSpace, .sRGB)
        XCTAssertEqual(MD3.onPrimary.colorSpace, .sRGB)
        XCTAssertEqual(MD3.secondaryContainer.colorSpace, .sRGB)
        XCTAssertEqual(MD3.background.colorSpace, .sRGB)
        XCTAssertEqual(MD3.downloadColor.colorSpace, .sRGB)

        MD3.isDark = true
        let darkSurface = MD3.surfaceContainer
        XCTAssertNotEqual(lightSurface, darkSurface)
        XCTAssertEqual(darkSurface.colorSpace, .sRGB)

        MD3.currentSchemeIndex = 1
        let emeraldPrimary = MD3.primary
        XCTAssertNotEqual(firstPrimary, emeraldPrimary)
        XCTAssertEqual(emeraldPrimary.colorSpace, .sRGB)
    }

    func testClashAPIDefaultSessionIsEphemeralWithCachingDisabled() {
        let config = ClashAPI.defaultSession.configuration
        XCTAssertNil(config.urlCache)
        XCTAssertEqual(config.requestCachePolicy, .reloadIgnoringLocalCacheData)
        XCTAssertNil(config.httpCookieStorage)
        XCTAssertFalse(config.httpShouldSetCookies)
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

    func testSessionLogBufferCapsAreTightened() {
        XCTAssertEqual(SessionLogBuffer.maximumCharacters, 100_000)
        XCTAssertEqual(SessionLogBuffer.retainedCharacters, 60_000)
    }
}
