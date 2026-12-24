import AppKit
import Darwin
import Foundation
import ServiceManagement

@MainActor
final class ConfigTextStore {
    var string: String = ""
}

final class MainWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate, NSWindowDelegate {
    let store: Store
    nonisolated let systemProxyManager: SystemProxyManager
    nonisolated let runtimePortProbe: RuntimePortProbe
    let runtimeCoordinator: RuntimeCoordinator
    let consoleWindowDelegate = ConsoleWindowDelegate()
    private let makeRunner: (Store) -> Runner
    lazy var runner = makeRunner(store)
    var profiles: [ConfigProfile] = []
    var subscriptions: [Subscription] = []
    var subscriptionRefreshTracker = SubscriptionRefreshTracker()
    var subscriptionRefreshBatch = SubscriptionRefreshBatch()
    var customRules: [CustomRule] = []
    /// Valid rule sets for the current subscription (loaded from disk).
    var customRuleSets: [CustomRuleSet] = []
    /// User-defined node groups for the current subscription (loaded from disk).
    var customNodeGroups: [CustomNodeGroup] = []
    var customNodeGroupDialogContext: CustomNodeGroupDialogContext?
    var isAutoGroupExpanded = false
    var pendingRuleProjection: (UUID, [[String: Any]])?
    var ruleSetApplyStatus = "已保存，待应用"
    var isApplyingRuleSets = false
    let ruleConfigValidator = RuleConfigValidator()
    var ruleSetWatchTimer: Timer?
    var ruleSetFileSignature: [String: Data]?
    var ruleSetWatchSubscriptionID: UUID?
    var systemHostsWatchTimer: Timer?
    var lastKnownSystemHostsFingerprint: String?
    var isSyncingHosts = false
    var pendingDNSApplyReason: String?

    /// Rule-set files for the current subscription that failed to load/validate.
    var invalidRuleSets: [InvalidRuleSet] = []
    /// Rule set being edited (nil when adding a new one).
    var editingRuleSetID: UUID?
    /// The open rule-set dialog's multi-line rules editor, for the AI-preset button.
    weak var ruleSetRulesTextView: NSTextView?
    var nodes: [NodeInfo] = []
    var nodeGroups: [NodeGroupInfo] = []
    var ruleRows: [RuleInfo] = []
    var cachedFilteredRuleRows: [RuleInfo]?
    var cachedRuleSearchQuery: String?
    var expandedRuleSetKeys = Set<String>()
    var expandedRuleSetTagsByKey: [String: String] = [:]
    var expandedRuleSetEntries: [String: [RuleSetEntry]] = [:]
    var ruleSetEntryCounts: [String: Int] = [:]
    var ruleSetSearchMatches: [RuleInfo] = []
    var ruleSetSearchWorkItem: DispatchWorkItem?
    var ruleSetSearchGeneration = 0
    var connections: [ConnectionInfo] = []
    var displayedConnections: [ConnectionInfo] = []
    var ruleSetDownloads = Set<String>()
    var nodeTileActions: [Int: (group: String, node: String)] = [:]
    var groupTestActions: [Int: String] = [:]
    var customGroupButtonActions: [Int: () -> Void] = [:]
    var nextNodeTileTag = 1
    var selectedIndex: Int? {
        didSet {
            if oldValue != selectedIndex {
                nodeDelayTestID = UUID()
                selectorSelectionID = UUID()
                modeChangeTask?.cancel()
                modeChangeID = UUID()
                modeChangeNeedsDelayRefresh = false
            }
        }
    }
    var selectedSubscriptionIndex: Int? {
        didSet {
            if let index = selectedSubscriptionIndex {
                UserDefaults.standard.set(index, forKey: "selectedSubscriptionIndex")
            } else {
                UserDefaults.standard.removeObject(forKey: "selectedSubscriptionIndex")
            }
        }
    }

    var split: FixedSidebarLayout?
    let currentNodeNameLabel = NSTextField(labelWithString: "未连接")
    let currentNodeAutoBadge = CenteredPillLabel(labelWithString: "自动")
    let currentNodeDelayLabel = NSTextField(labelWithString: "—")
    var lastRecordedActiveNode: String?
    var trafficDestinationTracker = TrafficDestinationTracker()
    var lastTrafficSnapshotTime: TimeInterval = 0
    var totalUploadBytes = 0
    var totalDownloadBytes = 0
    let trafficStatsValueLabel = NSTextField(labelWithString: "0 B")
    let trafficStatsDetailLabel = NSTextField(labelWithString: "上传: 0 B   下载: 0 B")

    let trafficPeriodControl = MD3SegmentedControl()

    // Home Dashboard widgets
    let wifiStatusLabel = NSTextField(labelWithString: "Wi-Fi")
    let homeProfileSelectorPopup = MD3PopUpButton()
    let externalIPLabel = NSTextField(labelWithString: "检测中…")
    let externalIPRefreshButton = NSButton()
    var externalIPRefreshTask: Task<Void, Never>?
    var externalIPRefreshID = UUID()
    var trafficTrendChartView = TrafficTrendChartView()
    let trafficTotalValueLabel = NSTextField(labelWithString: "0 B")
    let trafficUploadStatLabel = NSTextField(labelWithString: "2.1 GB")
    let trafficDownloadStatLabel = NSTextField(labelWithString: "1.2 GB")
    var uploadWaveChartView = SpeedWaveChartView()
    var downloadWaveChartView = SpeedWaveChartView()
    var trafficDonutChartView = TrafficDonutChartView()
    let donutProxyLabel = NSTextField(labelWithString: "代理 0 B  0%")
    let donutDirectLabel = NSTextField(labelWithString: "直连 0 B  0%")
    let donutOtherLabel = NSTextField(labelWithString: "其他 0 B  0%")
    let donutProxyAmountLabel = NSTextField(labelWithString: "0 B")
    let donutProxyRatioLabel = NSTextField(labelWithString: "0%")
    let donutDirectAmountLabel = NSTextField(labelWithString: "0 B")
    let donutDirectRatioLabel = NSTextField(labelWithString: "0%")
    let donutOtherAmountLabel = NSTextField(labelWithString: "0 B")
    let donutOtherRatioLabel = NSTextField(labelWithString: "0%")
    let memoryValueLabel = NSTextField(labelWithString: "65.3 MB")
    var memoryRingView = MemoryRingView()
    var equalizerBarsView = EqualizerBarsView()
    var recentStatusStack = NSStackView()
    let recentStatusPill = MD3StatusBadgeView()

    var subscriptionTable = NSTableView()
    var rulesTable = ControlFriendlyTableView()
    var connectionsTable = ControlFriendlyTableView()
    var activeContextMenu: MD3DropdownMenuController?
    var nodeGroupsStack = NSStackView()
    var pages: ConsoleTabView?
    var loadedTabIndices = Set<Int>()
    var nodeGroupsViewNeedsRefresh = false
    var trayIconCache: [String: NSImage] = [:]
    var trafficHistoryCache: [String: [String: Int]]?
    var trafficHistoryLoadedDayKey: String?
    var trafficHistoryDirty = false
    var lastTrafficHistoryFlushTime: TimeInterval = 0
    static let trafficHistoryFlushInterval: TimeInterval = 30.0
    var navButtons: [MD3SidebarItem] = []
    let editor = ConfigTextStore()
    var logsStorage: LogDetailTextView?
    var logs: LogDetailTextView {
        if let existing = logsStorage { return existing }
        let created = LogDetailTextView()
        logsStorage = created
        return created
    }
    let ruleSearchField = MD3TextField()
    let customRuleTypePopup = MD3PopUpButton()
    let customRuleStrategyPopup = MD3PopUpButton()
    let customRuleValueField = MD3TextField()
    let customRuleNoteField = MD3TextField()
    weak var customRuleValueLabel: NSTextField?
    weak var customRuleDescLabel: NSTextField?
    // Strong: this button is detached from the view hierarchy for non-PROCESS types,
    // so nothing else retains it while it's out of the stack.
    var customRuleAppPickerButton: NSButton?
    weak var customRuleValueStack: NSStackView?
    let ruleSetPrivateURLField = MD3TextField()
    let ruleSetCNURLField = MD3TextField()
    let ruleSetGeoIPCNURLField = MD3TextField()
    let ruleSetGeolocationNotCNURLField = MD3TextField()
    let statusChip = MD3StatusChip()
    let tunStatusChip = MD3StatusChip()
    let subscriptionNameField = MD3TextField()
    let subscriptionURLField = MD3TextField()
    let serviceLabel = NSTextField(labelWithString: "sing-box：检测中")
    let nodeTestURLField = MD3TextField(string: TungBoxConfig.urlTestURL)
    let modeControl = MD3SegmentedControl()
    let nodesModeControl = MD3SegmentedControl()
    let modeStatusLabel = NSTextField(labelWithString: "当前模式：规则")
    let apiStatusLabel = NSTextField(labelWithString: "运行态 API：服务未启动")
    let activeSubscriptionLabel = NSTextField(labelWithString: "当前生效订阅：无")
    let subscriptionAutoStatusLabel = NSTextField(labelWithString: "订阅自动刷新：每 60 分钟，尚未执行")
    let nodeTestStatusLabel = NSTextField(labelWithString: "节点 URLTest：尚未测试")
    let coreStatusLabel = NSTextField(labelWithString: "sing-box Core：检测中")
    let logStatusLabel = NSTextField(labelWithString: "日志：0 行")
    let tunRuntimeStatusLabel = NSTextField(labelWithString: "TUN 权限：未启用")
    var colorSchemeRows: [MD3ColorSchemeRow] = []
    var themeObservers: [() -> Void] = []
    var statusItem: NSStatusItem?
    var isSystemProxyDefaultEnabled = UserDefaults.standard.object(forKey: "systemProxyDefaultEnabled") as? Bool ?? false
    var isSystemProxyEnabled = false
    var isTunEnabled = UserDefaults.standard.object(forKey: "tunEnabled") as? Bool ?? false
    var lanSharingMode: LANSharingMode = .off
    var isLANProxyEnabled: Bool { lanSharingMode == .proxy }
    var isLANGatewayEnabled: Bool { lanSharingMode == .gateway }
    var lanDeviceTracker = LANDeviceTracker()
    let lanKeepAwakeManager = LANKeepAwakeManager()
    var lanSelectedItem: LANPageSelection = .proxy
    var lanRenderedSelection: LANPageSelection?
    var lanMasterRenderSignature: String = ""
    var lanAddresses: [LANInterfaceAddress] = []
    var lanSelectedIP: String?
    var lanPort53Conflict: LANPortConflict?
    var lanProxyPortConflict: LANPortConflict?
    var lanFirewallState: LANFirewallState = .disabled
    var lanARPTable: [String: String] = [:]
    var lanHostnameProbeTimes: [String: TimeInterval] = [:]
    var lanBonjourDiscovery: LANBonjourDiscovery?
    var lastLANActiveDiscoveryTime: TimeInterval = 0
    var isProbingLANSSDP = false
    var lastLANARPProbeTime: TimeInterval = 0
    var lastLANDevicesPersistTime: TimeInterval = 0
    var isProbingLANNetwork = false
    weak var lanMasterListStack: NSStackView?
    weak var lanDetailContainer: NSView?
    weak var lanProxySwitch: MD3Switch?
    weak var lanProxyStatusChip: MD3StatusChip?
    weak var lanGatewaySwitch: MD3Switch?
    weak var lanGatewayStatusChip: MD3StatusChip?
    weak var lanGatewayDNSStatusLabel: NSTextField?
    weak var lanKeepAwakeCheckbox: MD3Checkbox?
    weak var lanPortField: MD3TextField?
    weak var lanAuthCheckbox: MD3Checkbox?
    weak var lanAuthUsernameField: MD3TextField?
    weak var lanAuthPasswordField: NSTextField?
    weak var lanIPPopup: MD3PopUpButton?
    weak var lanProxyAddressLabel: NSTextField?
    weak var lanShellCommandLabel: NSTextField?
    weak var lanPasswordVisibilityButton: MD3Button?
    weak var lanGeneratePasswordButton: MD3Button?
    var isLANPasswordVisible = false
    var lanDraftPassword: String?
    var isProxyServiceTransitioning: Bool { runtimeCoordinator.state.isTransitioning }
    /// Per-feature transition direction — drives the "启动中 / 关闭中" status chip and
    /// the loading spinner next to each switch while a runtime change is in flight.
    typealias FeatureTransition = RuntimeCoordinator.FeatureTransition
    var systemProxyTransition: FeatureTransition {
        get { runtimeCoordinator.state.systemProxyTransition }
        set { runtimeCoordinator.updateFeaturePresentation(systemProxy: newValue) }
    }
    var tunTransition: FeatureTransition {
        get { runtimeCoordinator.state.tunTransition }
        set { runtimeCoordinator.updateFeaturePresentation(tun: newValue) }
    }
    // Every reconcile submits an immutable request to the coordinator. Existing
    // callbacks read its generation to reject obsolete results.
    var runtimeTransitionID: Int { runtimeCoordinator.generation }
    var isLaunchAtLoginEnabled: Bool {
        if #available(macOS 13.0, *) {
            return SMAppService.mainApp.status == .enabled
        } else {
            return UserDefaults.standard.bool(forKey: "launchAtLoginEnabled")
        }
    }
    var detectedCoreVersion = "检测中"
    let aboutCoreVersionLabel = NSTextField(labelWithString: "")
    var subscriptionTimer: Timer?
    var connectionsRefreshTimer: Timer?
    var tunRequestHeartbeatTimer: Timer?
    var appliedTunIPv6Egress: Bool?
    var appliedTunNetworkSignature: TunPhysicalNetworkSignature?
    var tunObservedNetworkOffline = false
    var tunNetworkMonitor: TunPhysicalNetworkMonitor?
    var tunNetworkChangeWorkItem: DispatchWorkItem?
    var isCheckingTunNetworkChange = false
    var pendingTunNetworkRecheck = false
    var nextTunNetworkCheck: TimeInterval = 0
    var tunHealthCheckID = 0
    var isRefreshingConnections = false
    weak var zeroStateView: NSView?
    let connectionFilterField = MD3TextField()
    let connectionSourceFilterControl = MD3SegmentedControl()
    var connectionSourceFilter: ConnectionSourceFilter = .all
    let connectionCountLabel = NSTextField(labelWithString: "共 0 条连接")
    var editingRuleID: UUID?
    var logLevelButtons: [MD3Checkbox]?
    weak var logSearchField: NSTextField?
    var logBuffer = ""
    var pendingCoreLog = ""

    let serviceSwitch = MD3Switch()
    let tunSwitch = MD3Switch()
    let homeSystemProxyRadio = MD3RadioButton(radioButtonWithTitle: "系统代理", target: nil, action: nil)
    let homeTunRadio = MD3RadioButton(radioButtonWithTitle: "TUN 模式", target: nil, action: nil)
    let settingsSystemProxyRadio = MD3RadioButton(radioButtonWithTitle: "系统代理", target: nil, action: nil)
    let settingsTunRadio = MD3RadioButton(radioButtonWithTitle: "TUN 模式", target: nil, action: nil)
    let settingsSystemProxyCheckbox = MD3Checkbox(checkboxWithTitle: "默认开启代理服务", target: nil, action: nil)
    let settingsLaunchAtLoginCheckbox = MD3Checkbox(checkboxWithTitle: "开机自启动", target: nil, action: nil)
    let settingsStartSilentlyCheckbox = MD3Checkbox(checkboxWithTitle: "静默启动", target: nil, action: nil)
    let trayIconStylePopup = MD3PopUpButton()
    let dnsLocalServerField = MD3TextField()
    let dnsProxyServerField = MD3TextField()
    let dnsStrategyPopup = MD3PopUpButton()
    let dnsFakeIPCheckbox = MD3Checkbox(checkboxWithTitle: "启用 Fake-IP", target: nil, action: nil)
    let dnsFakeIPRangeField = MD3TextField()
    var dnsFakeIPExcludesTextView: NSTextView?
    let dnsReadSystemHostsCheckbox = MD3Checkbox(checkboxWithTitle: "读取系统 /etc/hosts", target: nil, action: nil)
    var dnsCustomHostsTextView: NSTextView?
    var dnsApplyWorkItem: DispatchWorkItem?
    let tunStackPopup = MD3PopUpButton()
    let tunMTUField = MD3TextField()
    let tunStrictRouteCheckbox = MD3Checkbox(checkboxWithTitle: "严格路由（防泄漏，可能影响局域网共享）", target: nil, action: nil)
    let tunEINCheckbox = MD3Checkbox(checkboxWithTitle: "端点独立 NAT（对 P2P / 游戏 / 语音友好）", target: nil, action: nil)
    var tunRouteExcludeTextView: NSTextView?
    let tunIncludeIfaceField = MD3TextField()
    let tunExcludeIfaceField = MD3TextField()
    var tunApplyWorkItem: DispatchWorkItem?
    var tunSettingsApplyID = UUID()
    let tunServiceStatusLabel = NSTextField(labelWithString: "TUN 服务状态：未检测")
    let tunServiceLogLabel = NSTextField(labelWithString: "最近状态：暂无")
    let tunServiceToggleButton = MD3Button()
    let tunServiceReinstallButton = MD3Button()
    let tunServiceReloadButton = MD3Button()
    var tunServiceOperationInProgress = false
    var tunServicePresentation = TunServicePresentationState()
    var tunServiceUpdatePromptRetry: DispatchWorkItem?
    weak var tunServiceUpdateDialog: MD3Dialog?
    let activeNodeLabel = NSTextField(labelWithString: "")
    let connectionsValueLabel = NSTextField(labelWithString: "0")
    let connectionsDetailLabel = NSTextField(labelWithString: "服务未运行")
    let uploadValueLabel = NSTextField(labelWithString: "0 KB/s")
    let downloadValueLabel = NSTextField(labelWithString: "0 KB/s")
    var currentUploadSpeed = 0
    var currentDownloadSpeed = 0
    var lastTrayPresentation: TrayStatusPresentation?
    var wasTunActiveInThisSession = false
    var wasProxyActiveInThisSession = false
    var lastTrayActiveState: Bool? = nil
    var trayImageView: NSImageView?
    var traySpeedLabel: NSTextField?
    var statsTimer: Timer?
    var isUpdatingRunningStats = false
    var runningStatsMissCount = 0
    var nodeDelayTestState = NodeDelayTestState()
    var nodeDelayTestTask: Task<Void, Never>?
    var modeChangeID = UUID()
    var modeChangeTask: Task<Void, Never>?
    var modeChangeNeedsDelayRefresh = false
    var nodeDelayTestID = UUID() {
        didSet {
            guard oldValue != nodeDelayTestID else { return }
            if let requestID = nodeDelayTestState.requestID {
                nodeDelayTestTask?.cancel()
                finishNodeDelayTest(id: requestID, succeeded: false)
            }
            nodeDelayTestState.clearResultProtection()
        }
    }
    var lastObservedSelectorChoices: [Int: [String: String]] = [:]
    let selectorCoordinator = SelectorSelectionCoordinator()
    var selectorSelectionID = UUID()
    var selectorSelectionTask: Task<Void, Never>?
    var tunCaptureIntentID = UUID()
    var lastProxiesObj: [String: Any]? = nil
    var lastAutomaticNodeByAPIPort: [Int: String] = [:]
    var prevConnections: [ConnectionInfo] = []
    /// 上一次拉到的 sing-box 进程级累计字节数（按端口分别记，因为用户代理 9090 和
    /// TUN 守护 9091 是独立进程）。流量累计用这两个数字相减得 delta，能算上 UDP /
    /// IPv6 / 已关闭的短连接（per-connection delta 会漏算 YouTube 那种 QUIC 短流）。
    var prevTrafficTotals: [Int: (upload: Int64, download: Int64)] = [:]
    var connectionRefreshTime: Date = .distantPast
    var lastRunningSpeedSampleTime: Date = .distantPast
    var lastActiveConnectionCount: Int = 0
    var pendingHeapReliefWorkItems: [DispatchWorkItem] = []
    var settingsPages: [NSView?] = []
    var settingsTabView = NSView()
    let appVersionFooter = MD3AppVersionFooter()
    var latestAppRelease: AppRelease?
    var appUpdateCheckState: AppUpdateCheckState = .notChecked
    var firstConnectionGate = FirstConnectionGate()
    private weak var toastView: NSView?
    private var pendingStatusRefresh: DispatchWorkItem?
    private var pendingLogRefresh: DispatchWorkItem?
    private var hasAppliedDockIcon = false
    private var hasPromptedMissingCore = false
    var logLineCount = 0

    var isConsoleWindowLoaded: Bool {
        window != nil
    }

    var isConsoleWindowVisible: Bool {
        window?.isVisible == true && window?.isMiniaturized == false
    }

    func registerThemeObserver(_ observer: @escaping () -> Void) {
        themeObservers.append(observer)
    }

    func notifyThemeChanged() {
        for observer in themeObservers {
            observer()
        }
        window?.contentView?.layer?.backgroundColor = MD3.background.cgColor
        for item in pages?.tabViewItems ?? [] {
            item.view?.refreshSubviews()
        }
        for page in settingsPages.compactMap({ $0 }) where page.superview == nil {
            page.refreshSubviews()
        }
        window?.contentView?.refreshSubviews()
        if loadedTabIndices.contains(ConsolePage.nodes.rawValue) {
            refreshNodeGroupsView()
        }
    }

    init(store: Store, systemProxyManager: SystemProxyManager,
         runtimePortProbe: RuntimePortProbe, runtimeCoordinator: RuntimeCoordinator,
         makeRunner: @escaping (Store) -> Runner) {
        self.store = store
        self.systemProxyManager = systemProxyManager
        self.runtimePortProbe = runtimePortProbe
        self.runtimeCoordinator = runtimeCoordinator
        self.makeRunner = makeRunner
        super.init(window: nil)
        setup()
    }

    required init?(coder: NSCoder) {
        fatalError("TungBox constructs its window programmatically")
    }

    func setup() {
        profiles = store.loadProfiles()
        subscriptions = store.loadSubscriptions()
        customRules = store.loadCustomRules()
        lanDeviceTracker = LANDeviceTracker(records: store.loadLANDevices())
        runner.onOutput = { [weak self] text in
            self?.appendCoreLog(text)
            self?.scheduleStatusRefreshFromOutput()
        }

        // Apply persisted theme
        NSApp.appearance = NSAppearance(named: MD3.isDark ? .darkAqua : .aqua)

        setupStatusItem()
        startSubscriptionTimer()

        var loadedFromSubscription = false
        if !subscriptions.isEmpty {
            let savedIndex = UserDefaults.standard.object(forKey: "selectedSubscriptionIndex") as? Int ?? 0
            let savedActiveID = UserDefaults.standard.string(forKey: "activeSubscriptionID").flatMap(UUID.init(uuidString:))
            let activeIndex = savedActiveID.flatMap { id in subscriptions.firstIndex { $0.id == id } }
            let targetIndex = activeIndex ?? (subscriptions.indices.contains(savedIndex) ? savedIndex : 0)
            selectedSubscriptionIndex = targetIndex
            if loadedTabIndices.contains(ConsolePage.subscriptions.rawValue) {
                subscriptionTable.reloadData()
            }

            let sub = subscriptions[targetIndex]
            subscriptionNameField.stringValue = sub.name
            subscriptionURLField.stringValue = sub.url
            if let profileID = sub.profileID,
               let profileIndex = profiles.firstIndex(where: { $0.id == profileID }) {
                selectProfile(at: profileIndex)
                loadedFromSubscription = true
            }
        }

        if !loadedFromSubscription {
            if profiles.isEmpty {
                createProfile(named: "默认配置", content: defaultConfig())
            } else {
                selectProfile(at: 0)
            }
        }

        normalizeProxyPreferences()

        refreshStatus()
        checkSingBoxInstall(showAlert: false)
        refreshSubscriptionBadge()
        refreshTunServiceStatus()
        registerSystemWakeObserver()
        startRuleSetWatching()
        startSystemHostsWatching()
    }

    func ensureConsoleWindowLoaded() {
        guard window == nil else { return }
        cancelPendingHeapRelief()

        let consoleWindow = NSWindow(
            contentRect: NSRect(origin: .zero, size: ConsoleLayout.defaultContentSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: true
        )
        consoleWindow.title = "TungBox"
        consoleWindow.titleVisibility = .hidden
        consoleWindow.titlebarAppearsTransparent = true
        consoleWindow.isMovableByWindowBackground = false
        consoleWindow.isReleasedWhenClosed = false
        consoleWindow.center()
        self.window = consoleWindow

        consoleWindowDelegate.configure(consoleWindow)
        consoleWindowDelegate.onClose = { [weak self] notification in self?.windowWillClose(notification) }
        consoleWindowDelegate.onDeminiaturize = { [weak self] _ in
            self?.updateBackgroundAnimationState()
            self?.refreshVisibleConsoleUI()
        }

        let layout = FixedSidebarLayout()
        let tabView = ConsoleTabView()
        self.split = layout
        self.pages = tabView

        guard let content = consoleWindow.contentView else { return }
        content.wantsLayer = true
        content.layer?.backgroundColor = MD3.background.cgColor
        registerThemeObserver { [weak content] in
            content?.layer?.backgroundColor = MD3.background.cgColor
        }

        layout.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(layout)
        NSLayoutConstraint.activate([
            layout.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            layout.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            layout.topAnchor.constraint(equalTo: content.topAnchor),
            layout.bottomAnchor.constraint(equalTo: content.bottomAnchor)
        ])

        setupSidebar(layout.sidebar)
        setupMain(layout.mainContent)

        syncProxyPreferenceControls()
        refreshModeFromEditor()
        refreshHomeProfilePopup()
        refreshSubscriptionBadge()
        refreshHomeFeatureStatus()
        refreshStatus()
        updateTrafficLabels()
        syncRealtimeSpeedViews()
    }

    private func applyDockIconIfNeeded() {
        guard !hasAppliedDockIcon else { return }
        hasAppliedDockIcon = true
        if AppResources.shouldOverrideApplicationIcon(),
           let logoUrl = AppResources.url(forResource: "logo", withExtension: "png", subdirectory: "Tray"),
           let logoImage = AppResources.dockIconImage(from: logoUrl) {
            NSApplication.shared.applicationIconImage = logoImage
        }
    }

    func cancelPendingHeapRelief() {
        for item in pendingHeapReliefWorkItems {
            item.cancel()
        }
        pendingHeapReliefWorkItems.removeAll()
    }

    func scheduleHeapReliefAfterTeardown() {
        cancelPendingHeapRelief()
        guard !isConsoleWindowLoaded, !runtimeCoordinator.state.isTerminating else { return }
        for delay in [0.15, 1.5] {
            let item = DispatchWorkItem { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, !self.isConsoleWindowLoaded, !self.runtimeCoordinator.state.isTerminating else { return }
                    DispatchQueue.global(qos: .utility).async {
                        malloc_zone_pressure_relief(nil, 0)
                    }
                }
            }
            pendingHeapReliefWorkItems.append(item)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
        }
    }

    func teardownConsoleWindow(matching closingWindow: NSWindow? = nil) {
        guard let currentWindow = self.window else { return }
        if let closingWindow {
            guard currentWindow === closingWindow, !currentWindow.isVisible else { return }
        }
        cancelPendingHeapRelief()

        equalizerBarsView.isAnimationEnabled = false
        stopConnectionsRefreshTimer()
        pendingLogRefresh?.cancel()
        pendingLogRefresh = nil
        ruleSetSearchWorkItem?.cancel()
        ruleSetSearchWorkItem = nil
        ruleSetSearchGeneration += 1
        tunServiceUpdatePromptRetry?.cancel()
        tunServiceUpdatePromptRetry = nil
        NetworkReachability.shared.onInterfaceChanged = nil
        RecentStatusTracker.shared.onItemsUpdated = nil
        NotificationCenter.default.removeObserver(self, name: NSControl.textDidChangeNotification, object: nil)
        toastView?.removeFromSuperview()
        toastView = nil
        tunServiceUpdateDialog?.dismiss()
        tunServiceUpdateDialog = nil

        themeObservers.removeAll()
        loadedTabIndices.removeAll()
        settingsPages.removeAll()
        colorSchemeRows.removeAll()
        navButtons.removeAll()
        logLevelButtons = nil
        logSearchField = nil
        dnsFakeIPExcludesTextView = nil
        dnsCustomHostsTextView = nil
        tunRouteExcludeTextView = nil
        ruleSetRulesTextView = nil
        customRuleValueLabel = nil
        customRuleDescLabel = nil
        customRuleAppPickerButton = nil
        customRuleValueStack = nil
        lanMasterListStack = nil
        lanDetailContainer = nil
        lanRenderedSelection = nil
        lanMasterRenderSignature = ""
        lanBonjourDiscovery?.stop()
        lanBonjourDiscovery = nil
        lanProxySwitch = nil
        lanProxyStatusChip = nil
        lanGatewaySwitch = nil
        lanGatewayStatusChip = nil
        lanGatewayDNSStatusLabel = nil
        lanKeepAwakeCheckbox = nil
        lanPortField = nil
        lanAuthCheckbox = nil
        lanAuthUsernameField = nil
        lanAuthPasswordField = nil
        lanIPPopup = nil
        lanProxyAddressLabel = nil
        lanShellCommandLabel = nil
        lanPasswordVisibilityButton = nil
        lanGeneratePasswordButton = nil
        isLANPasswordVisible = false
        lanDraftPassword = nil
        nodeTileActions.removeAll()
        groupTestActions.removeAll()
        customGroupButtonActions.removeAll()
        customNodeGroupDialogContext?.cleanupObservers()
        customNodeGroupDialogContext = nil
        nextNodeTileTag = 1
        nodeGroupsViewNeedsRefresh = true
        ruleRows.removeAll()
        expandedRuleSetKeys.removeAll()
        expandedRuleSetTagsByKey.removeAll()
        expandedRuleSetEntries.removeAll()
        ruleSetSearchMatches.removeAll()
        cachedFilteredRuleRows = nil
        cachedRuleSearchQuery = nil
        connections.removeAll()
        prevConnections.removeAll()
        connectionRefreshTime = .distantPast
        displayedConnections.removeAll()
        zeroStateView = nil
        logsStorage?.setLogText("")
        logsStorage = nil

        subscriptionTable.dataSource = nil
        subscriptionTable.delegate = nil
        subscriptionTable = NSTableView()

        rulesTable.dataSource = nil
        rulesTable.delegate = nil
        rulesTable = ControlFriendlyTableView()

        connectionsTable.dataSource = nil
        connectionsTable.delegate = nil
        connectionsTable = ControlFriendlyTableView()

        nodeGroupsStack = NSStackView()
        settingsTabView = NSView()
        recentStatusStack = NSStackView()
        trafficTrendChartView = TrafficTrendChartView()
        uploadWaveChartView = SpeedWaveChartView()
        downloadWaveChartView = SpeedWaveChartView()
        trafficDonutChartView = TrafficDonutChartView()
        memoryRingView = MemoryRingView()
        equalizerBarsView = EqualizerBarsView()

        resetReusableConsoleControls()

        pages = nil
        split = nil
        currentWindow.delegate = nil
        currentWindow.contentView = nil
        self.window = nil
        scheduleHeapReliefAfterTeardown()
    }

    private func resetReusableConsoleControls() {
        // Composite controls keep internal init-owned size constraints (`width=52/height=28`, `height=24`);
        // only detach them and drop cached layer backing images.
        let compositeControls: [NSView] = [
            statusChip, tunStatusChip,
            serviceSwitch, tunSwitch,
            homeSystemProxyRadio, homeTunRadio, settingsSystemProxyRadio, settingsTunRadio,
            settingsSystemProxyCheckbox, settingsLaunchAtLoginCheckbox, settingsStartSilentlyCheckbox,
            dnsFakeIPCheckbox, dnsReadSystemHostsCheckbox,
            tunStrictRouteCheckbox, tunEINCheckbox
        ]
        for view in compositeControls {
            view.removeFromSuperview()
            view.layer?.contents = nil
        }

        // Other reused leaf views only hold external self-sizing (`secondItem == nil`) constraints from `make*View()`.
        let reusableLeafViews: [NSView] = [
            modeControl, nodesModeControl, trafficPeriodControl, connectionSourceFilterControl,
            homeProfileSelectorPopup, trayIconStylePopup, dnsStrategyPopup, tunStackPopup,
            externalIPRefreshButton, tunServiceToggleButton, tunServiceReinstallButton, tunServiceReloadButton,
            ruleSearchField, connectionFilterField,
            ruleSetPrivateURLField, ruleSetCNURLField, ruleSetGeoIPCNURLField, ruleSetGeolocationNotCNURLField,
            dnsLocalServerField, dnsProxyServerField, dnsFakeIPRangeField,
            tunMTUField, tunIncludeIfaceField, tunExcludeIfaceField,
            subscriptionNameField, subscriptionURLField, nodeTestURLField,
            customRuleTypePopup, customRuleStrategyPopup, customRuleValueField, customRuleNoteField,
            currentNodeNameLabel, currentNodeAutoBadge, currentNodeDelayLabel,
            trafficStatsValueLabel, trafficStatsDetailLabel, wifiStatusLabel, externalIPLabel,
            trafficTotalValueLabel, trafficUploadStatLabel, trafficDownloadStatLabel,
            donutProxyLabel, donutDirectLabel, donutOtherLabel,
            donutProxyAmountLabel, donutProxyRatioLabel,
            donutDirectAmountLabel, donutDirectRatioLabel,
            donutOtherAmountLabel, donutOtherRatioLabel,
            memoryValueLabel, recentStatusPill, serviceLabel,
            modeStatusLabel, apiStatusLabel, activeSubscriptionLabel, subscriptionAutoStatusLabel,
            nodeTestStatusLabel, coreStatusLabel, logStatusLabel, tunRuntimeStatusLabel,
            aboutCoreVersionLabel, connectionCountLabel,
            tunServiceStatusLabel, tunServiceLogLabel,
            activeNodeLabel, connectionsValueLabel, connectionsDetailLabel,
            uploadValueLabel, downloadValueLabel, appVersionFooter
        ]
        for view in reusableLeafViews {
            view.removeFromSuperview()
            let selfExplicit = view.constraints.filter {
                type(of: $0) == NSLayoutConstraint.self
                    && ($0.firstItem as AnyObject?) === view
                    && $0.secondItem == nil
            }
            NSLayoutConstraint.deactivate(selfExplicit)
            view.removeConstraints(selfExplicit)
            view.layer?.contents = nil
        }
    }

    func scheduleStatusRefreshFromOutput() {
        guard pendingStatusRefresh == nil else { return }
        let workItem = DispatchWorkItem { [weak self] in
            self?.pendingStatusRefresh = nil
            self?.refreshStatus()
        }
        pendingStatusRefresh = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: workItem)
    }

    func scheduleLogRefresh() {
        guard pendingLogRefresh == nil else { return }
        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingLogRefresh = nil
            guard self.isLogsPageSelected(), self.isConsoleWindowVisible else { return }
            self.refreshLogDisplay()
            if self.logs.selectedRange().length == 0 { self.logs.scrollToEndOfDocument(nil) }
            self.logStatusLabel.stringValue = "日志：\(self.logLineCount) 行"
        }
        pendingLogRefresh = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: workItem)
    }

    func setupSidebar(_ view: NSView) {
        view.wantsLayer = true
        view.layer?.backgroundColor = (MD3.isDark ? MD3.surface : MD3.surfaceContainerHigh).cgColor
        registerThemeObserver { [weak view] in
            view?.layer?.backgroundColor = (MD3.isDark ? MD3.surface : MD3.surfaceContainerHigh).cgColor
        }

        let title = NSTextField(labelWithString: "TungBox")
        title.font = .systemFont(ofSize: 24, weight: .bold)
        title.textColor = MD3.onSurface
        title.translatesAutoresizingMaskIntoConstraints = false
        registerThemeObserver { [weak title] in
            title?.textColor = MD3.onSurface
        }

        let nav = NSStackView()
        nav.orientation = .vertical
        nav.spacing = 6
        nav.alignment = .leading
        nav.translatesAutoresizingMaskIntoConstraints = false

        navButtons = ConsolePage.allCases.map { page in
            let button = MD3SidebarItem()
            button.title = page.sidebarTitle
            button.iconName = page.iconName
            button.tag = page.rawValue
            button.target = self
            button.action = #selector(navClicked(_:))
            button.isSelected = (page == .home)
            button.translatesAutoresizingMaskIntoConstraints = false
            button.heightAnchor.constraint(equalToConstant: 36).isActive = true
            return button
        }
        navButtons.forEach { button in
            nav.addArrangedSubview(button)
            button.leadingAnchor.constraint(equalTo: nav.leadingAnchor).isActive = true
            button.trailingAnchor.constraint(equalTo: nav.trailingAnchor).isActive = true
        }

        appVersionFooter.versionText = "v\(TungBoxVersion.release)"
        appVersionFooter.target = self
        appVersionFooter.action = #selector(appVersionFooterClicked)
        appVersionFooter.translatesAutoresizingMaskIntoConstraints = false
        registerThemeObserver { [weak self] in
            self?.appVersionFooter.themeChanged()
        }

        view.addSubview(title)
        view.addSubview(nav)
        view.addSubview(appVersionFooter)

        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            title.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            title.topAnchor.constraint(equalTo: view.topAnchor, constant: 44),

            nav.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            nav.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            nav.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 20),

            appVersionFooter.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            appVersionFooter.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -20),
            appVersionFooter.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -18)
        ])
    }

    func setupMain(_ view: NSView) {
        guard let pages, let split else { return }
        view.wantsLayer = true
        view.layer?.backgroundColor = MD3.background.cgColor
        registerThemeObserver { [weak view] in
            view?.layer?.backgroundColor = MD3.background.cgColor
        }

        pages.tabViewType = .noTabsNoBorder
        loadedTabIndices = [ConsolePage.home.rawValue]

        let dashboardItem = NSTabViewItem(identifier: ConsolePage.home.identifier)
        dashboardItem.label = ConsolePage.home.tabLabel
        dashboardItem.view = makeHomeView()
        pages.addTabViewItem(dashboardItem)

        for page in ConsolePage.allCases where page != .home {
            pages.addDeferredTabViewItem(identifier: page.identifier, label: page.tabLabel)
        }

        split.installPages(pages)
    }

    func ensureTabLoaded(at index: Int) {
        guard let pages, isConsoleWindowLoaded, !loadedTabIndices.contains(index),
              let targetPage = ConsolePage(rawValue: index) else { return }
        loadedTabIndices.insert(index)
        let page: NSView
        switch targetPage {
        case .home: return
        case .nodes: page = makeNodesView()
        case .rules: page = makeRulesView()
        case .subscriptions: page = makeSubscriptionsView()
        case .lan: page = makeLANView()
        case .connections: page = makeConnectionsView()
        case .logs: page = makeLogsView()
        case .settings: page = makeSettingsView()
        }
        pages.installPage(page, at: index)
    }
    @objc func navClicked(_ sender: MD3SidebarItem) {
        selectPage(at: sender.tag)
    }

    private func configureCenteredWindowTitle() {
        guard let window,
              let closeButton = window.standardWindowButton(.closeButton),
              let titlebarView = closeButton.superview else { return }

        window.title = "TungBox"
        window.titleVisibility = .hidden

        let titleIdentifier = NSUserInterfaceItemIdentifier("TungBoxCenteredWindowTitle")
        titlebarView.subviews
            .filter { $0.identifier == titleIdentifier }
            .forEach { $0.removeFromSuperview() }

        let titleLabel = NSTextField(labelWithString: "TungBox")
        titleLabel.identifier = titleIdentifier
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.alignment = .center
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titlebarView.addSubview(titleLabel)

        NSLayoutConstraint.activate([
            titleLabel.centerXAnchor.constraint(equalTo: titlebarView.centerXAnchor),
            titleLabel.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),
            titleLabel.widthAnchor.constraint(lessThanOrEqualTo: titlebarView.widthAnchor, constant: -240),
            titleLabel.heightAnchor.constraint(equalToConstant: 20)
        ])
    }

    func selectPage(_ page: ConsolePage) {
        selectPage(at: page.rawValue)
    }

    func selectPage(at index: Int) {
        guard let pages, index >= 0, index < pages.numberOfTabViewItems,
              let targetPage = ConsolePage(rawValue: index) else { return }
        ensureTabLoaded(at: index)
        pages.selectTabViewItem(at: index)
        if let activeView = pages.selectedTabViewItem?.view {
            activeView.wantsLayer = true
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0.0
            fade.toValue = 1.0
            fade.duration = 0.18
            fade.timingFunction = MD3Motion.emphasizedDecelerate
            activeView.layer?.add(fade, forKey: "md3PageFade")
        }
        for button in navButtons {
            button.isSelected = (button.tag == index)
        }
        if targetPage == .nodes, nodeGroupsViewNeedsRefresh {
            refreshNodeGroupsView()
        }
        if targetPage == .rules {
            refreshRuleRowsFromCachesInBackground()
            if !ruleSearchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                filterRulesClicked()
            }
        } else {
            releaseTransientRuleDisplayCaches()
        }
        if targetPage == .lan {
            if lanSharingMode == .gateway {
                lanSelectedItem = .gateway
            } else if lanSharingMode == .proxy {
                lanSelectedItem = .proxy
            }
            refreshLANNetworkInfo(forceARP: true)
            triggerLANActiveDiscovery()
            refreshLANPage()
            if isProxyRuntimeRunning() {
                refreshConnections(showErrors: false)
            }
        } else {
            isLANPasswordVisible = false
            lanDraftPassword = nil
            lanBonjourDiscovery?.stop()
        }
        if targetPage == .settings {
            checkSingBoxInstall(showAlert: false)
        }
        if targetPage == .connections {
            refreshConnectionsTable()
            startConnectionsRefreshTimer()
            refreshConnections(showErrors: false)
        } else {
            stopConnectionsRefreshTimer()
            releaseTransientConnectionsDisplay()
        }
        if targetPage == .logs {
            refreshLogDisplay()
        } else {
            releaseTransientLogDisplay()
        }
        window?.contentView?.refreshSubviews()
        updateBackgroundAnimationState()
    }

    func updateBackgroundAnimationState() {
        let isHomePage = (pages?.selectedTabViewItem?.identifier as? String) == ConsolePage.home.identifier
        equalizerBarsView.isAnimationEnabled = isHomePage
            && isConsoleWindowVisible
            && !runtimeCoordinator.state.isTerminating && isProxyRuntimeRunning()
    }

    func isPageSelected(_ page: ConsolePage) -> Bool {
        guard let pages, let item = pages.selectedTabViewItem else { return false }
        return pages.indexOfTabViewItem(item) == page.rawValue
    }

    func isLANPageSelected() -> Bool {
        isPageSelected(.lan)
    }

    func isConnectionsPageSelected() -> Bool {
        isPageSelected(.connections)
    }

    func isLogsPageSelected() -> Bool {
        isPageSelected(.logs)
    }

    func refreshSubscriptionBadge() {
        let index = ConsolePage.subscriptions.rawValue
        if navButtons.indices.contains(index) {
            navButtons[index].hasBadge = subscriptions.isEmpty
        }
        refreshSubscriptionEmptyState()
    }

    /// Drive a status chip (label + built-in spinner) from a feature's transition.
    private func applyChipState(chip: MD3StatusChip, transition: FeatureTransition, isOn: Bool) {
        switch transition {
        case .starting:
            chip.transitioningText = "启动中"
            chip.status = .transitioning
        case .stopping:
            chip.transitioningText = "关闭中"
            chip.status = .transitioning
        case .none:
            chip.status = isOn ? .active : .inactive
        }
    }

    func refreshStatus() {
        guard !runtimeCoordinator.state.isTerminating else { return }
        let isRunning = isProxyRuntimeRunning()
        let isActiveOrRequested = isProxyServiceActiveOrRequested()
        // 系统代理卡片：过渡中显示 启动中/关闭中（内置转圈），否则显示运行态。
        applyChipState(chip: statusChip, transition: systemProxyTransition, isOn: isSystemProxyEnabled)
        // TUN 卡片
        applyChipState(chip: tunStatusChip, transition: tunTransition, isOn: isTunEnabled)
        syncProxyPreferenceControls()
        refreshTrayIcon()
        refreshHomeFeatureStatus()
        refreshLANPageIfVisible()

        if isActiveOrRequested {
            let activeNodeInfo = resolveActiveOutbound(proxiesObj: lastProxiesObj)
            // 自动模式刚启动 / 切换订阅那一刻，clash API 的 "now" 可能还没填好 →
            // resolved name 是空字符串。给个明确的占位避免节点名行整个空白。
            currentNodeNameLabel.stringValue = activeNodeInfo.name.isEmpty ? "（选择中…）" : activeNodeInfo.name
            currentNodeAutoBadge.isHidden = !activeNodeInfo.isAuto
            let activeDelay = nodes.first(where: { $0.tag == activeNodeInfo.name })?.delay ?? "—"
            currentNodeDelayLabel.stringValue = activeDelay == "未测试" ? "—" : activeDelay
            currentNodeDelayLabel.textColor = MD3.latencyTextColor(currentNodeDelayLabel.stringValue)

            if isRunning {
                if statsTimer == nil {
                    startStatsTimer()
                }
                if externalIPLabel.stringValue == "未获取到公网 IP" {
                    refreshExternalIP(force: false)
                }
            } else {
                currentUploadSpeed = 0
                currentDownloadSpeed = 0
                clearConnections()
                stopConnectionsRefreshTimer()
                stopStatsTimer()
                refreshTrayIcon()
            }
        } else {
            currentNodeNameLabel.stringValue = "未连接"
            currentNodeAutoBadge.isHidden = true
            currentNodeDelayLabel.stringValue = "—"
            currentUploadSpeed = 0
            currentDownloadSpeed = 0
            clearConnections()
            stopConnectionsRefreshTimer()
            stopStatsTimer()
            refreshTrayIcon()
        }
        updateBackgroundAnimationState()
    }

    func startStatsTimer() {
        statsTimer?.invalidate()
        runningStatsMissCount = 0
        updateTrafficLabels()
        statsTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.updateRunningStats()
            }
        }
    }

    func stopStatsTimer() {
        statsTimer?.invalidate()
        statsTimer = nil
        lastAutomaticNodeByAPIPort.removeAll()
        updateConnectionsCard(value: "0", detail: "服务未运行")
        uploadValueLabel.stringValue = "0 B/s"
        downloadValueLabel.stringValue = "0 B/s"
        // 流量统计是按天累计的历史值（代理流量），停止/切换时不应清零——显示累计值。
        updateTrafficLabels()
    }

    @MainActor
    func showError(_ error: Error) {
        // A delayed request timeout must never leave a modal over the console.
        guard !ErrorPresentation.isTimeout(error) else {
            appendLog("[请求] 请求超时：\(error.localizedDescription)\n")
            return
        }
        let dialog = showMD3Dialog(
            title: "错误提示",
            message: error.localizedDescription,
            customView: nil,
            confirmTitle: "确定",
            cancelTitle: ""
        )
        dialog.onConfirm = { [weak dialog] in
            dialog?.dismiss()
        }
        dialog.onCancel = { [weak dialog] in
            dialog?.dismiss()
        }
    }

    enum ToastStyle {
        case info, success, warning, error
        var iconName: String {
            switch self {
            case .info: return "info.circle.fill"
            case .success: return "checkmark.circle.fill"
            case .warning: return "exclamationmark.triangle.fill"
            case .error: return "xmark.octagon.fill"
            }
        }
        @MainActor
        var accentColor: NSColor {
            switch self {
            case .info: return MD3.primary
            case .success: return MD3.success
            case .warning: return MD3.warning
            case .error: return MD3.error
            }
        }
    }

    @MainActor
    func showToast(_ message: String, style: ToastStyle = .info, duration: TimeInterval = 3.0) {
        guard let contentView = window?.contentView else { return }
        toastView?.removeFromSuperview()

        // MD3 Snackbar 容器 (右上角 / inverseSurface / Elevation 3 柔和阴影)
        let card = NSView()
        card.wantsLayer = true
        card.layer?.backgroundColor = MD3.inverseSurface.cgColor
        card.layer?.cornerRadius = 12
        card.layer?.borderWidth = 0
        card.layer?.shadowColor = NSColor.black.cgColor
        card.layer?.shadowOpacity = MD3.isDark ? 0.35 : 0.22
        card.layer?.shadowRadius = 16
        card.layer?.shadowOffset = CGSize(width: 0, height: -4)
        card.alphaValue = 0
        card.translatesAutoresizingMaskIntoConstraints = false

        // 图标
        let iconView = NSImageView()
        iconView.image = NSImage(systemSymbolName: style.iconName, accessibilityDescription: nil)
        iconView.contentTintColor = style.accentColor
        iconView.imageScaling = .scaleProportionallyDown
        iconView.translatesAutoresizingMaskIntoConstraints = false

        // 消息
        let label = NSTextField(labelWithString: message)
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = MD3.inverseOnSurface
        label.lineBreakMode = .byWordWrapping
        label.maximumNumberOfLines = 3
        label.preferredMaxLayoutWidth = 280
        label.translatesAutoresizingMaskIntoConstraints = false

        card.addSubview(iconView)
        card.addSubview(label)
        contentView.addSubview(card)
        toastView = card

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
            iconView.centerYAnchor.constraint(equalTo: card.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 18),
            iconView.heightAnchor.constraint(equalToConstant: 18),

            label.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 10),
            label.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
            label.topAnchor.constraint(equalTo: card.topAnchor, constant: 12),
            label.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -12),

            // 右上角，从顶部下来一点不挡标题栏
            card.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 16),
            card.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20),
            card.widthAnchor.constraint(greaterThanOrEqualToConstant: 220),
            card.widthAnchor.constraint(lessThanOrEqualToConstant: 360)
        ])

        // 滑入：alpha 0→1 + 从右滑入约 12pt
        card.layer?.transform = CATransform3DMakeTranslation(12, 0, 0)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.22
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            card.animator().alphaValue = 1
            card.layer?.transform = CATransform3DIdentity
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self, weak card] in
            guard let card, self?.toastView === card else { return }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.22
                context.timingFunction = CAMediaTimingFunction(name: .easeIn)
                card.animator().alphaValue = 0
                card.layer?.transform = CATransform3DMakeTranslation(12, 0, 0)
            } completionHandler: {
                DispatchQueue.main.async { card.removeFromSuperview() }
            }
        }
    }

}

extension MainWindowController {
    func windowWillClose(_ notification: Notification) {
        let closingWindow = notification.object as? NSWindow
        equalizerBarsView.isAnimationEnabled = false
        stopConnectionsRefreshTimer()
        NetworkReachability.shared.onInterfaceChanged = nil
        RecentStatusTracker.shared.onItemsUpdated = nil
        releaseTransientRuleDisplayCaches()
        connections.removeAll()
        prevConnections.removeAll()
        connectionRefreshTime = .distantPast
        releaseTransientConnectionsDisplay()
        releaseTransientLogDisplay()
        flushTrafficHistoryIfNeeded(force: true)
        NSApp.setActivationPolicy(.accessory)
        appendLog("[窗口] 控制台已关闭并释放窗口视图，TungBox 保留在状态栏后台运行。\n")
        DispatchQueue.main.async { [weak self] in
            self?.teardownConsoleWindow(matching: closingWindow)
        }
    }

    func showConsoleWindow() {
        ensureConsoleWindowLoaded()
        applyDockIconIfNeeded()
        NSApp.setActivationPolicy(.regular)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        window?.orderFrontRegardless()
        refreshTunServiceStatus()
        updateBackgroundAnimationState()
        refreshVisibleConsoleUI()
        NSRunningApplication.current.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
        NSApp.activate(ignoringOtherApps: true)
        if detectedCoreVersion == "未找到", !hasPromptedMissingCore {
            hasPromptedMissingCore = true
            showError(NSError.user("未检测到 sing-box Core。请在 设置 > 基础 > Core 管理 中导入 sing-box，或安装：brew install sing-box"))
        }
        appendLog("[窗口] 已从状态栏打开控制台。\n")
    }

    func startSystemHostsWatching() {
        guard systemHostsWatchTimer == nil else { return }
        lastKnownSystemHostsFingerprint = DNSConfig.systemHostsFingerprint()
        systemHostsWatchTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.checkSystemHostsChanges()
            }
        }
    }

    func stopSystemHostsWatching() {
        systemHostsWatchTimer?.invalidate()
        systemHostsWatchTimer = nil
    }

    func checkSystemHostsChanges() {
        guard DNSConfig.readSystemHosts, !isSyncingHosts else { return }
        guard let current = DNSConfig.systemHostsFingerprint() else { return }
        if current != lastKnownSystemHostsFingerprint {
            syncHostsToRunningConfig(reason: "检测到系统 /etc/hosts 文件变更")
        }
    }

    func syncHostsToRunningConfig(reason: String) {
        Task { @MainActor [weak self] in await self?.applyDNSSettings(reason: reason) }
    }

    private func applyDNSSettings(reason: String) async {
        guard !runtimeCoordinator.state.isTerminating else { return }
        if isSyncingHosts { pendingDNSApplyReason = reason; return }
        // Retry on the next turn rather than racing a rule transaction.
        if isApplyingRuleSets || runtimeCoordinator.state.isTransitioning {
            dnsApplyWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.syncHostsToRunningConfig(reason: reason) }
            dnsApplyWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
            return
        }
        isSyncingHosts = true
        defer {
            isSyncingHosts = false
            if let pending = pendingDNSApplyReason {
                pendingDNSApplyReason = nil
                syncHostsToRunningConfig(reason: pending)
            }
        }
        guard let index = selectedIndex, profiles.indices.contains(index),
              let config = parseConfigObject(from: editor.string) else {
            appendLog("[DNS] 设置已保存，启动配置时应用\n")
            return
        }
        let previous = editor.string
        let hostsFingerprint = DNSConfig.systemHostsFingerprint()
        let url = store.configURL(for: profiles[index])
        // An external hosts update must not silently save in-progress JSON edits.
        if reason == "检测到系统 /etc/hosts 文件变更",
           (try? Data(contentsOf: url)) != Data(previous.utf8) { return }
        let updated = ensureModeSupport(in: DNSConfig.applying(to: config), mode: selectedMode())
        guard canonicalJSON(updated) != canonicalJSON(config) else {
            lastKnownSystemHostsFingerprint = hostsFingerprint
            return
        }
        do {
            let candidate = try renderConfig(updated)
            try await commitRuleConfig(candidate, previous: previous)
            lastKnownSystemHostsFingerprint = hostsFingerprint
            appendLog("[DNS] \(reason)：\(ruleSetApplyStatus)\n")
            showToast(ruleSetApplyStatus, style: .info)
        } catch {
            appendLog("[DNS] 更新失败：\(error.localizedDescription)\n")
            showToast("DNS 更新失败：\(error.localizedDescription)", style: .warning)
        }
    }
}
