import AppKit
import Foundation

@MainActor
enum LogTextViewLayout {
    static func configure(_ textView: NSTextView) {
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
    }
}

enum SessionLogBuffer {
    static let maximumCharacters = 100_000
    static let retainedCharacters = 60_000

    @discardableResult
    static func trim(
        _ buffer: inout String,
        maximum: Int = maximumCharacters,
        retained: Int = retainedCharacters
    ) -> Bool {
        guard maximum > 0, retained > 0, retained < maximum, buffer.count > maximum else {
            return false
        }
        let start = buffer.index(buffer.endIndex, offsetBy: -min(retained, buffer.count))
        if let newline = buffer[start...].firstIndex(of: "\n"), newline < buffer.index(before: buffer.endIndex) {
            buffer = String(buffer[buffer.index(after: newline)...])
        } else {
            buffer = String(buffer[start...])
        }
        return true
    }

    static func lineCount(in buffer: String) -> Int {
        buffer.components(separatedBy: .newlines).filter { !$0.isEmpty }.count
    }
}

extension MainWindowController {

    func makeLogsView() -> NSView {
        let view = NSView()
        view.wantsLayer = true
        view.layer?.backgroundColor = MD3.background.cgColor
        registerThemeObserver { [weak view] in
            view?.layer?.backgroundColor = MD3.background.cgColor
        }

        let logTitle = NSTextField(labelWithString: "日志")
        logTitle.font = .systemFont(ofSize: 30, weight: .bold)
        logTitle.textColor = MD3.onSurface
        logTitle.translatesAutoresizingMaskIntoConstraints = false
        registerThemeObserver { [weak logTitle] in
            logTitle?.textColor = MD3.onSurface
        }

        // Filter toolbar
        let searchField = MD3TextField()
        logSearchField = searchField
        searchField.placeholderString = "搜索日志关键词..."
        searchField.target = self
        searchField.action = #selector(refreshLogDisplay)
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.heightAnchor.constraint(equalToConstant: 32).isActive = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(refreshLogDisplay),
            name: NSControl.textDidChangeNotification, object: searchField
        )

        let levels: [(String, String)] = [("INFO", "INFO"), ("WARN", "WARN"), ("ERROR", "ERROR"), ("DEBUG", "DEBUG")]
        var levelButtons: [MD3Checkbox] = []
        for (title, _) in levels {
            let btn = MD3Checkbox(checkboxWithTitle: title, target: self, action: #selector(refreshLogDisplay))
            btn.state = .on
            btn.accentColor = LogLevelStyle.parse(title).color
            registerThemeObserver { [weak btn] in btn?.accentColor = LogLevelStyle.parse(title).color }
            btn.translatesAutoresizingMaskIntoConstraints = false
            levelButtons.append(btn)
        }

        let clearButton = MD3Button()
        clearButton.title = "清空"
        clearButton.style = .outlined
        clearButton.target = self
        clearButton.action = #selector(clearLogsClicked)
        clearButton.translatesAutoresizingMaskIntoConstraints = false
        clearButton.heightAnchor.constraint(equalToConstant: ConsoleControlLayout.actionHeight).isActive = true

        let copyButton = MD3Button()
        copyButton.title = "复制"
        copyButton.style = .outlined
        copyButton.target = self
        copyButton.action = #selector(copyLogsClicked)
        copyButton.translatesAutoresizingMaskIntoConstraints = false
        copyButton.heightAnchor.constraint(equalToConstant: ConsoleControlLayout.actionHeight).isActive = true

        let levelStack = NSStackView(views: levelButtons)
        levelStack.orientation = .horizontal; levelStack.spacing = 4; levelStack.alignment = .centerY
        levelStack.translatesAutoresizingMaskIntoConstraints = false

        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let toolbar = NSStackView(views: [searchField, levelStack, spacer, copyButton, clearButton])
        ConsoleControlLayout.equalizeActionWidths([copyButton, clearButton])
        toolbar.orientation = .horizontal; toolbar.spacing = 12; toolbar.alignment = .centerY
        toolbar.translatesAutoresizingMaskIntoConstraints = false
        searchField.widthAnchor.constraint(equalToConstant: 200).isActive = true

        // Store level buttons for later querying
        logLevelButtons = levelButtons

        let logScroll = MD3ScrollView()
        logScroll.translatesAutoresizingMaskIntoConstraints = false
        logScroll.hasVerticalScroller = true
        logScroll.applyThinOverlayScroller()
        logScroll.documentView = logs

        logs.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        logs.isEditable = false
        logs.isSelectable = true
        logs.isRichText = false
        logs.backgroundColor = .clear
        logs.textColor = MD3.onSurface
        LogTextViewLayout.configure(logs)
        registerThemeObserver { [weak self] in
            guard let self else { return }
            self.logs.setLogText(self.logs.copyableText)
        }

        let countLabel = NSTextField(labelWithString: "")
        countLabel.tag = 9902
        countLabel.font = .systemFont(ofSize: 11, weight: .medium)
        countLabel.textColor = MD3.onSurfaceVariant
        countLabel.translatesAutoresizingMaskIntoConstraints = false
        registerThemeObserver { [weak countLabel] in
            countLabel?.textColor = MD3.onSurfaceVariant
        }

        let panel = MD3Panel()
        panel.type = .filled
        panel.translatesAutoresizingMaskIntoConstraints = false
        panel.addSubview(logScroll)
        panel.addSubview(countLabel)

        view.addSubview(logTitle)
        view.addSubview(toolbar)
        view.addSubview(panel)

        NSLayoutConstraint.activate([
            logTitle.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 32),
            logTitle.topAnchor.constraint(equalTo: view.topAnchor, constant: 28),

            toolbar.leadingAnchor.constraint(equalTo: logTitle.leadingAnchor),
            toolbar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -32),
            toolbar.topAnchor.constraint(equalTo: logTitle.bottomAnchor, constant: 16),

            panel.leadingAnchor.constraint(equalTo: logTitle.leadingAnchor),
            panel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -32),
            panel.topAnchor.constraint(equalTo: toolbar.bottomAnchor, constant: 12),
            panel.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -24),

            logScroll.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 12),
            logScroll.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -12),
            logScroll.topAnchor.constraint(equalTo: panel.topAnchor, constant: 12),
            logScroll.bottomAnchor.constraint(equalTo: countLabel.topAnchor, constant: -8),

            countLabel.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 16),
            countLabel.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -16),
            countLabel.bottomAnchor.constraint(equalTo: panel.bottomAnchor, constant: -8)
        ])

        return view
    }

    // MARK: - Log storage & filtering

    private func enabledLogLevels() -> Set<String> {
        guard let buttons = logLevelButtons else { return ["INFO", "WARN", "ERROR", "DEBUG"] }
        var levels = Set<String>()
        for btn in buttons {
            if btn.state == .on, let title = btn.title.components(separatedBy: " ").first {
                levels.insert(title)
            }
        }
        return levels
    }

    @objc func refreshLogDisplay() {
        guard loadedTabIndices.contains(ConsolePage.logs.rawValue), isLogsPageSelected(), isConsoleWindowVisible else { return }
        let lines = logBuffer.components(separatedBy: .newlines)
        let levels = enabledLogLevels()
        let allLevelsOn = levels.count >= 4
        let query = logSearchField?.stringValue.uppercased() ?? ""

        let filtered = lines.filter { line in
            let upper = line.uppercased()
            // Level match: if all levels on, skip level filter
            if !allLevelsOn {
                guard levels.contains(LogTextPresentation.level(in: line).rawValue) else { return false }
            }
            // Keyword match from search field
            guard query.isEmpty || upper.contains(query) else { return false }
            return true
        }

        logs.setLogText(filtered.isEmpty ? "" : filtered.joined(separator: "\n"), connectionNames: LogTextPresentation.connectionNames(in: logBuffer))
        attachedLogCountLabel?.stringValue = filtered.count == lines.count && allLevelsOn
            ? "共 \(lines.filter { !$0.isEmpty }.count) 条"
            : "显示 \(filtered.count) / \(lines.filter { !$0.isEmpty }.count) 条"
    }

    func releaseTransientLogDisplay() {
        guard loadedTabIndices.contains(ConsolePage.logs.rawValue) else { return }
        logs.setLogText("")
    }

    private var attachedLogCountLabel: NSTextField? {
        logs.enclosingScrollView?.superview?.subviews
            .first(where: { $0.tag == 9902 }) as? NSTextField
    }

    // MARK: - Actions

    @objc func clearLogsClicked() {
        logBuffer = ""
        pendingCoreLog = ""
        logLineCount = 0
        if loadedTabIndices.contains(ConsolePage.logs.rawValue) {
            logs.setLogText("")
            attachedLogCountLabel?.stringValue = "显示 0 条"
        }
        // Also wipe the on-disk log so "清空" actually frees space — otherwise the
        // file keeps growing and the user has no way to truncate it from the UI.
        try? FileManager.default.removeItem(at: store.appLogURL)
        try? FileManager.default.removeItem(at: store.appLogURL.appendingPathExtension("old"))
        refreshHomeFeatureStatus()
        showToast("日志已清空", style: .info)
    }

    @objc func copyLogsClicked() {
        let text = loadedTabIndices.contains(ConsolePage.logs.rawValue) ? logs.copyableText : logBuffer
        guard !text.isEmpty else {
            showToast("日志为空", style: .warning)
            return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        showToast("日志已复制到剪贴板（\(text.components(separatedBy: .newlines).filter { !$0.isEmpty }.count) 行）", style: .success)
    }

    func appendLog(_ text: String) {
        let recorded = LogTimestamp.addingMissing(to: text)
        logBuffer.append(recorded)
        if SessionLogBuffer.trim(&logBuffer) {
            logLineCount = SessionLogBuffer.lineCount(in: logBuffer)
        } else {
            logLineCount += SessionLogBuffer.lineCount(in: recorded)
        }
        logStatusLabel.stringValue = "日志：\(logLineCount) 行"
        appendPersistentLog(recorded)
        scheduleLogRefresh()
    }

    func appendCoreLog(_ text: String) {
        // Pipe callbacks may split a timestamp or a message across chunks.
        pendingCoreLog.append(text)
        if let end = pendingCoreLog.lastIndex(of: "\n") {
            let completeEnd = pendingCoreLog.index(after: end)
            let complete = String(pendingCoreLog[..<completeEnd])
            pendingCoreLog = String(pendingCoreLog[completeEnd...])
            appendLog(complete)
        }
        if pendingCoreLog.count > SessionLogBuffer.maximumCharacters {
            appendLog(pendingCoreLog + "\n")
            pendingCoreLog = ""
        }
    }

    func appendPersistentLog(_ text: String) {
        // Rotate FIRST so a single multi-MB burst can't blow past the cap before
        // we ever look. 2 MiB threshold → at most ~4 MiB on disk (current + .old).
        Store.rotateIfNeeded(at: store.appLogURL, maxBytes: 2 * 1_048_576)
        guard let data = text.data(using: .utf8) else { return }
        if !FileManager.default.fileExists(atPath: store.appLogURL.path) {
            FileManager.default.createFile(atPath: store.appLogURL.path, contents: nil)
        }
        guard let handle = try? FileHandle(forWritingTo: store.appLogURL) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        handle.write(data)
    }
}
