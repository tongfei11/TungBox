import AppKit
import XCTest
@testable import TungBox

final class TrafficAndLogTests: XCTestCase {
    // MARK: - Traffic Destination & History Retention

    private func connection(_ id: String, _ outbound: String, up: Int = 0, down: Int) -> ConnectionInfo {
        ConnectionInfo(id: id, network: "tcp", status: "", source: "", destination: "", rule: "",
                       outbound: outbound, upload: up, download: down)
    }

    func testTrafficClassificationHandlesDeltasPortRestartsAndCorruptedCounters() {
        var tracker = TrafficDestinationTracker()
        let baseline: [Int: (upload: Int64, download: Int64)] = [9090: (0, 100)]
        let first = tracker.record(connectionsByPort: [9090: [connection("p", "proxy", down: 100)]],
                                   totals: baseline, previousTotals: [:], proxyTags: ["proxy"])
        XCTAssertEqual(first.proxy, 0, "首次快照只建基准")

        let delta = tracker.record(connectionsByPort: [9090: [connection("p", "proxy", down: 400),
                                                              connection("d", "DIRECT", down: 50)]],
                                   totals: [9090: (0, 500)], previousTotals: baseline, proxyTags: ["proxy"])
        let stats = TrafficDestinationStats(total: 400, proxy: delta.proxy, direct: delta.direct)
        XCTAssertEqual(stats.proxy, 300)
        XCTAssertEqual(stats.direct, 50)
        XCTAssertEqual(stats.other, 50)
        XCTAssertEqual(stats.total, 400)
        XCTAssertEqual(stats.ratios[0], 0.75)
        XCTAssertEqual(stats.percentages.reduce(0, +), 100)

        let closed = tracker.record(connectionsByPort: [9090: []], totals: [9090: (0, 600)],
                                    previousTotals: [9090: (0, 500)], proxyTags: ["proxy"])
        XCTAssertEqual(TrafficDestinationStats(total: 100, proxy: closed.proxy, direct: closed.direct).other, 100)

        // Ports with identical connection IDs restart and recover independently.
        var multiPort = TrafficDestinationTracker()
        let multiBase: [Int: (upload: Int64, download: Int64)] = [9090: (0, 100), 9091: (0, 100)]
        _ = multiPort.record(connectionsByPort: [9090: [connection("same", "proxy", down: 100)],
                                                 9091: [connection("same", "direct", down: 100)]],
                             totals: multiBase, previousTotals: [:], proxyTags: ["proxy"])
        let restarted = multiPort.record(connectionsByPort: [9090: [connection("same", "proxy", down: 20)],
                                                             9091: [connection("same", "direct", down: 150)]],
                                         totals: [9090: (0, 20), 9091: (0, 150)], previousTotals: multiBase, proxyTags: ["proxy"])
        XCTAssertEqual(restarted.proxy, 0, "重启端口只重设基准")
        XCTAssertEqual(restarted.direct, 50)
        let recovered = multiPort.record(connectionsByPort: [9090: [connection("same", "proxy", down: 40)]],
                                         totals: [9090: (0, 40)], previousTotals: [9091: (0, 150)], proxyTags: ["proxy"])
        XCTAssertEqual(recovered.proxy, 0, "失败端口恢复后重新设基准")
        let next = multiPort.record(connectionsByPort: [9090: [connection("same", "proxy", down: 60)]],
                                    totals: [9090: (0, 60)], previousTotals: [9090: (0, 40)], proxyTags: ["proxy"])
        XCTAssertEqual(next.proxy, 20)

        // Incoherent counters and unknown routes stay in other.
        var incoherent = TrafficDestinationTracker()
        _ = incoherent.record(connectionsByPort: [9090: []], totals: [9090: (0, 0)], previousTotals: [:], proxyTags: ["proxy"])
        let strange = incoherent.record(connectionsByPort: [9090: [connection("p", "proxy", down: 200),
                                                                  connection("d", "direct", up: 10, down: 0),
                                                                  connection("u", "mystery-route", up: 20, down: 0)]],
                                        totals: [9090: (30, 100)], previousTotals: [9090: (0, 0)], proxyTags: ["proxy"])
        XCTAssertEqual(strange.proxy, 0)
        XCTAssertEqual(strange.direct, 10)
        XCTAssertEqual(TrafficDestinationStats(total: 130, proxy: strange.proxy, direct: strange.direct).other, 120)
        let legacy = TrafficDestinationStats(total: 760, proxy: 0, direct: 0)
        XCTAssertEqual(legacy.other, 760)
        XCTAssertEqual(legacy.percentages, [0, 0, 100])
        XCTAssertEqual(TrafficDestinationStats(total: 0, proxy: 0, direct: 0).percentages, [0, 0, 0])
    }

    func testTrafficHistoryRetentionDayKeysTimeZonesAndMigration() throws {
        // Day key formatting matches ISO formatter across time zones and leap/year boundaries.
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        let dates = [
            Date(timeIntervalSince1970: 1_709_164_799), // 2024-02-28 23:59:59 UTC
            Date(timeIntervalSince1970: 1_709_164_800), // 2024-02-29 00:00:00 UTC
            Date(timeIntervalSince1970: 1_709_251_199), // 2024-02-29 23:59:59 UTC
            Date(timeIntervalSince1970: 1_704_067_199), // 2023-12-31 23:59:59 UTC
            Date(timeIntervalSince1970: 1_704_067_200)  // 2024-01-01 00:00:00 UTC
        ]
        for tz in [TimeZone(secondsFromGMT: 0)!, TimeZone(identifier: "Asia/Shanghai")!, TimeZone(identifier: "America/New_York")!] {
            var tzCal = Calendar(identifier: .gregorian)
            tzCal.timeZone = tz
            formatter.calendar = tzCal
            formatter.timeZone = tz
            for date in dates {
                XCTAssertEqual(TrafficHistoryRetention.dayKey(for: date, calendar: tzCal),
                               formatter.string(from: date), "Mismatch for tz=\(tz.identifier) date=\(date)")
            }
        }

        // Retains 30 calendar days across year boundaries.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 1, day: 15, hour: 12)))
        var history: [String: [String: Int]] = [:]
        for offset in -60...1 {
            let date = try XCTUnwrap(calendar.date(byAdding: .day, value: offset, to: now))
            history[TrafficHistoryRetention.dayKey(for: date, calendar: calendar)] = ["upload": 10, "download": 20, "proxy": 5]
        }
        let retained = TrafficHistoryRetention.retained(history, now: now, calendar: calendar)
        XCTAssertEqual(retained.count, 30)
        XCTAssertNotNil(retained["2025-12-17"])
        XCTAssertNil(retained["2025-12-16"])
        XCTAssertNotNil(retained["2026-01-15"])
        XCTAssertNil(retained["2026-01-16"])
        XCTAssertEqual(retained.values.reduce(0) { $0 + ($1["upload"] ?? 0) }, 300)
        XCTAssertEqual(TrafficHistoryRetention.retained(retained, now: now, calendar: calendar), retained)

        // Legacy history resets once while preserving unrelated defaults and persisting new data.
        try withIsolatedDefaults(prefix: "TrafficHistoryMigrationTests") { defaults, suite in
            let current = Date()
            let today = TrafficHistoryRetention.dayKey(for: current)
            let yesterday = TrafficHistoryRetention.dayKey(for: current.addingTimeInterval(-86400))
            defaults.set([today: ["upload": 500_000, "download": 911_000_000, "proxy": 300_000, "direct": 25_000],
                          yesterday: ["upload": 1_000, "download": 2_000]], forKey: TrafficHistoryRetention.historyKey)
            defaults.set("preserved", forKey: "unrelated_preference")

            XCTAssertTrue(TrafficHistoryRetention.load(defaults: defaults, now: current).isEmpty)
            XCTAssertNil(defaults.object(forKey: TrafficHistoryRetention.historyKey))
            XCTAssertEqual(defaults.integer(forKey: TrafficHistoryRetention.versionKey), TrafficHistoryRetention.currentVersion)
            XCTAssertEqual(defaults.string(forKey: "unrelated_preference"), "preserved")

            let newHistory = [today: ["upload": 100, "download": 900, "proxy": 700, "direct": 200]]
            defaults.set(newHistory, forKey: TrafficHistoryRetention.historyKey)
            let reloaded = try XCTUnwrap(UserDefaults(suiteName: suite))
            XCTAssertEqual(TrafficHistoryRetention.load(defaults: reloaded, now: current), newHistory)
            XCTAssertEqual(TrafficHistoryRetention.load(defaults: defaults, now: current), newHistory)
        }
    }

    @MainActor
    func testTrafficSummaryWidthAndTrendLabels() {
        let bytes = Int(760.4 * 1024 * 1024)
        XCTAssertEqual(MainWindowController.formattedTrafficBytes(bytes, fractionDigits: 0), "760 MB")
        XCTAssertEqual(MainWindowController.formattedTrafficBytes(bytes), "760.4 MB")
        for total in [bytes, Int(999.9 * 1024 * 1024), Int(1023.9 * 1024), Int.max] {
            let text = MainWindowController.formattedTrafficBytes(total, fractionDigits: 0)
            let font = MainWindowController.trafficSummaryFont(for: text)
            let width = (text as NSString).size(withAttributes: [.font: font]).width
            XCTAssertLessThanOrEqual(width, 125, text)
        }

        let todayData = TrafficTrendStore.trendData(for: .today, totalUploadBytes: 1000 * 1024 * 1024, totalDownloadBytes: 500 * 1024 * 1024)
        XCTAssertEqual(todayData.xLabels.count, 5)
        XCTAssertFalse(todayData.uploadValuesMB.isEmpty)
        XCTAssertFalse(todayData.downloadValuesMB.isEmpty)
        XCTAssertGreaterThan(todayData.maxMB, 0)

        let trend = TrafficTrendStore.trendData(for: .last7Days, totalUploadBytes: 128 * 1024 * 1024, totalDownloadBytes: 256 * 1024 * 1024)
        XCTAssertEqual(trend.xLabels.count, 7)
        for label in trend.xLabels {
            let parts = label.split(separator: "-")
            XCTAssertEqual(parts.count, 2, "Expected MM-dd label, got \(label)")
            XCTAssertEqual(parts[0].count, 2)
            XCTAssertEqual(parts[1].count, 2)
        }
    }

    // MARK: - Log Presentation & Buffer Caps

    func testSessionLogBufferCapsAndTrimming() {
        XCTAssertEqual(SessionLogBuffer.maximumCharacters, 100_000)
        XCTAssertEqual(SessionLogBuffer.retainedCharacters, 60_000)

        var buffer = "old-1\nold-2\nnew-1\nnew-2\n"
        XCTAssertTrue(SessionLogBuffer.trim(&buffer, maximum: 20, retained: 14))
        XCTAssertEqual(buffer, "new-1\nnew-2\n")
        XCTAssertEqual(SessionLogBuffer.lineCount(in: buffer), 2)
    }

    @MainActor
    func testLogTextViewExpandsVerticallyInsideItsScrollView() {
        let textView = NSTextView()
        LogTextViewLayout.configure(textView)

        XCTAssertTrue(textView.isVerticallyResizable)
        XCTAssertFalse(textView.isHorizontallyResizable)
        XCTAssertTrue(textView.autoresizingMask.contains(.width))
        XCTAssertEqual(textView.textContainer?.widthTracksTextView, true)
        XCTAssertEqual(textView.textContainer?.containerSize.height, CGFloat.greatestFiniteMagnitude)
    }

    @MainActor
    func testLogConnectionNamesTimestampsAndPartialSelectionCopy() throws {
        let inbound = "+0800 2026-10-30 09:36:23 INFO [2203937364 0ms] inbound/mixed[mixed-in]: example.com:443\n"
        let outbound = "+0800 2026-10-30 09:36:23 INFO [2203937364 1ms] outbound/trojan[日本 03]: connected\n"
        let direct = "+0800 2026-10-30 09:36:23 INFO [42 3ms] outbound/direct[direct]: connected\n"
        let raw = inbound + outbound + direct
        let names = LogTextPresentation.connectionNames(in: raw)
        XCTAssertEqual(names["2203937364"], "日本 03")
        XCTAssertEqual(names["42"], "直连")
        XCTAssertEqual(LogTextPresentation.connectionNames(in: "INFO [17 4ms] outbound/trojan[[A] 日本 03]: connection to [2001:db8::1]:443")["17"], "[A] 日本 03")

        let presentation = LogTextPresentation(source: raw)
        XCTAssertTrue(presentation.text.string.contains("[日本 03]"))
        XCTAssertTrue(presentation.text.string.contains("[直连]"))
        XCTAssertFalse(presentation.text.string.contains("2203937364"))
        XCTAssertFalse(presentation.text.string.contains("1ms"))
        XCTAssertEqual(presentation.copyText(in: NSRange(location: 0, length: presentation.text.length)), raw)
        let zone = (presentation.text.string as NSString).range(of: "+0800")
        let font = try XCTUnwrap(presentation.text.attribute(.font, at: zone.location, effectiveRange: nil) as? NSFont)
        XCTAssertLessThan(font.pointSize, 1, "时区仅在原始复制文本中保留")

        let filtered = LogTextPresentation(source: inbound, connectionNames: names)
        XCTAssertTrue(filtered.text.string.contains("[日本 03]"))

        let view = LogDetailTextView()
        view.setLogText(inbound)
        XCTAssertTrue(view.string.contains("[待识别]"))
        view.setSelectedRange((view.string as NSString).range(of: "example.com:443"))
        view.setLogText(raw, connectionNames: names)
        XCTAssertEqual((view.string as NSString).substring(with: view.selectedRange()), "example.com:443")
        XCTAssertEqual(view.presentation.copyText(in: view.selectedRange()), "example.com:443")

        // Missing timestamps are added without altering core timestamps.
        let date = Date(timeIntervalSince1970: 1_793_326_800)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let time = formatter.string(from: date)
        let core = "+0800 2026-10-30 09:36:23 INFO [2203937364 1ms] outbound/direct[direct]: connected"
        let untimedRaw = "[启动] 恢复状态\n\n\u{001B}[33mWARN\u{001B}[0m[0000] deprecated option\n" + core + "\n"
        let recorded = LogTimestamp.addingMissing(to: untimedRaw, at: date)
        XCTAssertEqual(recorded, "\(time) [启动] 恢复状态\n\n\(time) \u{001B}[33mWARN\u{001B}[0m[0000] deprecated option\n" + core + "\n")
        XCTAssertEqual(LogTimestamp.addingMissing(to: recorded, at: date.addingTimeInterval(60)), recorded)
        let display = LogTextPresentation(source: recorded)
        XCTAssertTrue(display.text.string.contains(time))
        XCTAssertEqual(display.copyText(in: NSRange(location: 0, length: display.text.length)), display.source)
        XCTAssertTrue(display.source.contains(core))

        // Partial selection copy & ANSI level detection.
        let source = "+0800 2026-10-30 10:20:26 INFO [42 3ms] inbound/mixed[mixed-in]: connection to example.com:443\n[节点] 🧪 测速已完成\n2026-10-30 10:20:27 [WARN] retrying request\nDEBUG connection from 127.0.0.1:56622\nFATAL dial timeout\n\n"
        let styled = LogTextPresentation(source: source)
        XCTAssertEqual(styled.copyText(in: NSRange(location: 0, length: styled.text.length)), source)
        for value in ["example.com:443", "🧪 测速已完成", "connection from 127.0.0.1:56622", "retrying request"] {
            let range = (styled.text.string as NSString).range(of: value)
            XCTAssertNotEqual(range.location, NSNotFound)
            XCTAssertEqual(styled.copyText(in: range), value)
        }
        let start = (styled.text.string as NSString).range(of: "[节点]").location
        let end = (styled.text.string as NSString).range(of: "retrying request")
        XCTAssertEqual(styled.copyText(in: NSRange(location: start, length: NSMaxRange(end) - start)),
                       "[节点] 🧪 测速已完成\n2026-10-30 10:20:27 [WARN] retrying request")
        XCTAssertEqual(styled.copyText(in: NSRange(location: NSNotFound, length: 1)), "")

        let ansi = LogTextPresentation(source: "\u{001B}[31mERROR\u{001B}[0m timeout")
        XCTAssertEqual(ansi.source, "ERROR timeout")
        XCTAssertEqual(LogTextPresentation.level(in: "+0800 2026-10-30 10:20:26 \u{001B}[31mERROR\u{001B}[0m timeout"), .error)
        XCTAssertEqual(LogTextPresentation.level(in: "[节点] INFO 请求正文含 ERROR 字样"), .info)
        XCTAssertEqual(LogTextPresentation.level(in: "2026-10-30 10:20:26 FATAL cannot connect"), .error)
        let bracket = LogTextPresentation(source: "[WARN] retry")
        XCTAssertEqual(bracket.copyText(in: (bracket.text.string as NSString).range(of: "AR")), "AR")
    }

    @MainActor
    func testLogDetailViewPreservesSelectionAcrossUpdatesInLightAndDarkAppearances() throws {
        let size = NSSize(width: 940, height: 300)
        for dark in [true, false] {
            try withAppearance(isDark: dark) {
                try withOffscreenWindow(size: size, styleMask: [.borderless]) { window in
                    let view = LogDetailTextView()
                    view.frame = NSRect(origin: .zero, size: size)
                    view.backgroundColor = MD3.background
                    LogTextViewLayout.configure(view)
                    window.contentView = view

                    let text = "+0800 2026-10-30 10:20:26.123456 INFO [节点] 节点结果已返回，开始刷新自动选择\n2026-10-30 10:20:26 DEBUG inbound connection from 127.0.0.1:56622\n2026-10-30 10:20:27 INFO outbound/trojan[日本 03]: connection to chatgpt.com:443\n2026-10-30 10:20:28 WARN retrying connection to chatgpt.com:443 (1/3)\n2026-10-30 10:20:29 ERROR dial tcp 104.18.12.190:443: i/o timeout\n[节点] 测速已完成\n"
                    view.setLogText(text)
                    let selection = (view.string as NSString).range(of: "chatgpt.com:443")
                    view.setSelectedRange(selection)
                    view.setLogText(text + "2026-10-30 10:20:30 INFO next event\n")
                    XCTAssertEqual(view.selectedRange(), selection)
                    XCTAssertEqual(view.presentation.copyText(in: view.selectedRange()), "chatgpt.com:443")

                    let pasteboard = NSPasteboard.withUniqueName()
                    defer { pasteboard.releaseGlobally() }
                    XCTAssertTrue(view.writeSelection(to: pasteboard, type: .string))
                    XCTAssertEqual(pasteboard.string(forType: .string), "chatgpt.com:443")
                    XCTAssertEqual(view.copyableText, text + "2026-10-30 10:20:30 INFO next event\n")

                    view.setSelectedRange(NSRange(location: 0, length: 0))
                    view.layoutManager?.ensureLayout(for: try XCTUnwrap(view.textContainer))
                    XCTAssertFalse(view.isRichText)
                    XCTAssertTrue(view.isSelectable)

                    view.setLogText("")
                    XCTAssertTrue(view.copyableText.isEmpty)
                }
            }
        }
    }
}
