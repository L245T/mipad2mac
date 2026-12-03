import AppKit
import SwiftUI
import ApplicationServices
import IOKit.hid
import MiPadCore

let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.1.0"


final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    let reader = HIDReader()
    let output = PointerOutput()
    let rootTouchHelper = TabletRootTouchHelper()
    let floatingKeyboard = FloatingKeyboardController()
    var permissionPage: PermissionPage!
    var tabs: SystemSettingsController!
    var automaticControl = AutomaticControl()
    var connection = TabletConnection()
    let controlNotification = ControlNotification()
    var automaticNotificationPending = false
    var tabletDisplayIDs: [UInt32] = []
    var targetDisplaySelection = TargetDisplaySelection()
    let startupCoordinator = StartupCoordinator()
    let updateChecker = UpdateChecker()
    let nativeUpdater = NativeUpdater()
    let testRecord = TestRecord()
    let settingsPage = SettingsPage()
    let sponsorSection = SponsorSection()
    let controlSummary = NativeLayout.text("准备启用笔控制")
    let updateLabel = NativeLayout.text("可按所选渠道检查 GitHub Release。")
    let autoUpdate = NativeToggle("自动检查更新")
    let controlMode = NSSegmentedControl(labels: ["macOS 原生处理", "MiPad2Mac 控制"], trackingMode: .selectOne, target: nil, action: nil)
    let menuState = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    let menuUpdateNotice = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    let menuControl = NSMenuItem(title: "启用鼠标控制", action: nil, keyEquivalent: "")
    let menuNavigation = NSMenuItem(title: "笔输入模式", action: nil, keyEquivalent: "")
    let menuTablet = NSMenuItem(title: "压力与倾斜输出", action: nil, keyEquivalent: "")
    let menuScreens = NSMenuItem(title: "目标显示器", action: nil, keyEquivalent: "")
    let rateTestLabel = NSTextField(wrappingLabelWithString: "测试会记录 15 秒实际输入；请持续用笔画圈。无需启用鼠标控制。")
    let rateTestButton = NSButton(title: "测试输入速率（15 秒）", target: nil, action: nil)
    var monitoring = UserDefaults.standard.bool(forKey: "testMonitoringEnabled")
    let monitoringToggle = NativeToggle("开启测试监控与日志")
    let recordStateButton = NSButton(title: "记录当前状态", target: nil, action: nil)
    let tabletToggle = NativeToggle("输出数位笔压力与倾斜")
    let capturePicker = NSPopUpButton()
    let captureButton = NSButton(title: "开始 30 秒笔报文采集", target: nil, action: nil)
    let captureLabel = NativeLayout.text("尚未采集；每次选择一个操作，采集前后静置作对照。")
    var captureActive = false
    var rateTestActive = false
    var window: NSWindow!
    var statusItem: NSStatusItem!
    let statusLabel = NSTextField(wrappingLabelWithString: "尚未启动")
    let countsLabel = NSTextField(wrappingLabelWithString: "")
    let packetLabel = NSTextField(wrappingLabelWithString: "")
    let sampleLabel = NSTextField(wrappingLabelWithString: "尚未收到坐标")
    let permissionsLabel = NSTextField(wrappingLabelWithString: "")
    let controlLabel = NSTextField(wrappingLabelWithString: "MiPad2Mac 控制未启用：目标屏幕映射不生效，macOS 仍可能响应触控笔。")
    let screenPicker = NSPopUpButton()
    let rotationPicker = NSPopUpButton()
    let rotationPreferences = DisplayRotationPreferences()
    let flipX = NSButton(checkboxWithTitle: "水平翻转", target: nil, action: nil)
    let flipY = NSButton(checkboxWithTitle: "垂直翻转", target: nil, action: nil)
    let enableButton = NSButton(title: "启用鼠标控制", target: nil, action: nil)
    var displays: [CGDirectDisplayID] = []
    var enabled = false
    var fingerTouchEnabled = UserDefaults.standard.object(forKey: "fingerTouchEnabled") as? Bool ?? true
    var canEnableFingerTouch: Bool { reader.touchSupported || rootTouchHelper.state.supportsFingerInput }
    var latestSample: Sample?
    var timer: Timer?
    var timerInterval: TimeInterval = 0
    var sleepObserver: NSObjectProtocol?
    var testWindow: NSWindow?
    var rateTime = ProcessInfo.processInfo.systemUptime
    var rateReports = 0
    var rateOutput = 0
    var permissionCheckedAt = -Double.infinity
    var accessibilityAllowed = false
    var postAllowed = false
    var inputAllowed = false
    var readerStartupDeferred = false
    var promptedPenCandidates = Set<UUID>()
    var penSelectionPending = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        let startupSource = SystemStartupSource.detect(NSAppleEventManager.shared().currentAppleEvent)
        // Load directly from this bundle so Dock does not depend on stale Launch Services icon metadata.
        if let iconURL = Bundle.main.url(forResource: "MiPad2Mac", withExtension: "icns"),
           let icon = NSImage(contentsOf: iconURL) {
            NSApp.applicationIconImage = icon
        }
        UserDefaults.standard.register(defaults: ["tabletOutputEnabled": true])
        output.tabletEnabled = UserDefaults.standard.bool(forKey: "tabletOutputEnabled")
        buildWindow()
        buildMenu()
        refreshScreens()
        reader.status = { [weak self] text in self?.statusLabel.stringValue = text; self?.testRecord.append(text) }
        reader.disconnected = { [weak self] in self?.finishPenCapture(reason: "设备断开"); self?.connection.disconnected(); self?.automaticNotificationPending = false; self?.disable(); self?.output.resetConnection() }
        reader.devicesChanged = { [weak self] in self?.connectionChanged() }
        reader.candidatesChanged = { [weak self] in self?.penCandidatesChanged() }
        reader.sample = { [weak self] sample in
            guard let self else { return }
            self.latestSample = sample
            if self.enabled { self.output.receive(sample) }
        }
        reader.touchFrame = { [weak self] frame in
            guard let self else { return }
            if self.enabled && self.fingerTouchEnabled && self.canEnableFingerTouch { self.output.receiveTouch(frame) }
        }
        rootTouchHelper.onStatusChanged = { [weak self] state in
            guard let self else { return }
            self.testRecord.append("Root多指触控：\(state.summary)")
            if state == .deployedNeedsReenterDPIn {
                self.statusLabel.stringValue = state.summary
            }
            self.tabs?.model.sync()
        }
        output.longPressDiagnostic = { [weak self] message in self?.testRecord.append(message) }
        output.didPost = { [weak self] in self?.reader.measurement?.recordPost(at: ProcessInfo.processInfo.systemUptime) }
        output.floatingKeyboardWindowID = { [weak self] in self?.floatingKeyboard.panelWindowID }
        output.testCanvasWindowID = { [weak self] in
            guard let test = self?.testWindow, test.isVisible else { return nil }
            return CGWindowID(test.windowNumber)
        }
        output.onTabletTap = { [weak self] point in self?.floatingKeyboard.noteTabletInteraction(at: point) }
        floatingKeyboard.onScaleChanged = { [weak self] in self?.tabs?.model.sync() }
        applyMonitoring()
        NotificationCenter.default.addObserver(self, selector: #selector(displayChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in self?.disable() }
        refreshStats()
        nativeUpdater.connect(self)
        startupCoordinator.initialize(current: CurrentReleaseIdentity.snapshot(), systemSource: startupSource)
        // Do not implicitly open a protected input device before the startup permission decision.
        readerStartupDeferred = !inputAllowed
        if !readerStartupDeferred {
            reader.start()
            rootTouchHelper.checkAndDeployIfNeeded(alreadyHasTouchHID: reader.touchSupported, inDPIn: reader.readyForControl)
        }
        if startupCoordinator.presentation.shouldSelectPermissions(permissionsReady: permissionsReady) {
            tabs.select(.permissions)
        }
        tabs.model.sync()
        if startupCoordinator.presentation.showMainWindow { presentMainWindow() }
        attemptAutoStart()
        updateRefreshTimer()
        updateChecker.changed = { [weak self] text in self?.updateLabel.stringValue = text }
        updateLabel.stringValue = updateChecker.idleMessage
        updateChecker.start()

    }

    func buildWindow() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 780, height: 700), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.delegate = self
        window.title = "MiPad2Mac \(appVersion)"
        window.minSize = NSSize(width: 720, height: 580)
        window.setFrameAutosaveName("MiPadMainWindow")
        window.center(); window.isReleasedWhenClosed = false
        for label in [statusLabel, countsLabel, packetLabel, sampleLabel, permissionsLabel, controlLabel, rateTestLabel] { label.isSelectable = true }
        packetLabel.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        screenPicker.target = self; screenPicker.action = #selector(targetDisplayChanged)
        screenPicker.setAccessibilityLabel("目标显示器")
        rotationPicker.addItems(withTitles: DisplayRotationMode.allCases.map(\.title))
        rotationPicker.selectItem(at: DisplayRotationMode.allCases.firstIndex(of: rotationPreferences.mode) ?? 0)
        rotationPicker.target = self; rotationPicker.action = #selector(mappingChanged)
        rotationPicker.setAccessibilityLabel("旋转方向")
        for control in [flipX, flipY] { control.target = self; control.action = #selector(mappingChanged) }
        enableButton.target = self; enableButton.action = #selector(toggle)
        enableButton.bezelStyle = .rounded
        enableButton.controlSize = .large
        controlSummary.font = .systemFont(ofSize: 15, weight: .semibold)
        rateTestButton.target = self; rateTestButton.action = #selector(startRateTest)
        tabletToggle.target = self; tabletToggle.action = #selector(tabletModeChanged)
        tabletToggle.state = output.tabletEnabled ? .on : .off
        controlMode.target = self; controlMode.action = #selector(controlModeChanged)
        controlMode.controlSize = .regular
        controlMode.setAccessibilityLabel("输入处理方式")
        monitoringToggle.target = self; monitoringToggle.action = #selector(monitoringChanged)
        monitoringToggle.state = monitoring ? .on : .off
        recordStateButton.target = self; recordStateButton.action = #selector(recordTestState)
        capturePicker.addItems(withTitles: ["轻压与重压", "左右与前后倾斜", "捏笔杆", "双击笔杆", "滑动笔杆", "静置与普通落笔对照"])
        captureButton.target = self; captureButton.action = #selector(startPenCapture)
        autoUpdate.state = UserDefaults.standard.bool(forKey: "checkUpdatesAutomatically") ? .on : .off
        permissionPage = PermissionPage(owner: self)
        tabs = SystemSettingsController(app: self)
        tabs.install(in: window)
    }

    func buildMenu() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.title = "HID"
        statusItem.button?.setAccessibilityLabel("MiPad2Mac 控制菜单")
        let menu = NSMenu(); menu.delegate = self; menu.autoenablesItems = false
        menuState.isEnabled = false; menu.addItem(menuState)
        menuUpdateNotice.isEnabled = false; menuUpdateNotice.isHidden = true; menu.addItem(menuUpdateNotice)
        menuControl.target = self; menuControl.action = #selector(menuToggle); menu.addItem(menuControl)
        menuTablet.target = self; menuTablet.action = #selector(menuToggleTablet); menu.addItem(menuTablet)
        menuTablet.state = output.tabletEnabled ? .on : .off
        menu.addItem(menuNavigation)
        refreshNavigationMenu()
        menu.addItem(menuScreens); menu.addItem(.separator())
        for (title, action, key) in [("打开控制窗口", #selector(showWindow), ""), ("设置…", #selector(showSettings), ""), ("权限检查…", #selector(showPermissions), ""), ("关于 MiPad2Mac", #selector(showAbout), ""), ("检查更新…", #selector(checkUpdates), ""), ("退出 MiPad2Mac", #selector(quit), "q")] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key); item.target = self; menu.addItem(item)
        }
        statusItem.menu = menu
        let main = NSMenu(); let appItem = NSMenuItem(); main.addItem(appItem)
        let appMenu = NSMenu()
        for (title, action, key) in [("关于 MiPad2Mac", #selector(showAbout), ""), ("检查更新…", #selector(checkUpdates), ""), ("设置…", #selector(showSettings), ","), ("权限检查…", #selector(showPermissions), ""), ("退出 MiPad2Mac", #selector(quit), "q")] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key); item.target = self; appMenu.addItem(item)
        }
        appItem.submenu = appMenu; NSApp.mainMenu = main
    }
    func menuWillOpen(_ menu: NSMenu) {
        let modeHint = reader.deviceCount > 0 ? (reader.touchSupported ? "已连接（笔+手指）" : "已连接") : "未连接"
        menuState.title = "笔接口：\(modeHint) · \(enabled ? "控制中" : "已暂停")"
        menuUpdateNotice.title = updateChecker.availableRelease.map { "发现更新：" + $0.tag_name } ?? ""
        menuUpdateNotice.isHidden = updateChecker.availableRelease == nil
        menuControl.title = enabled ? "暂停鼠标控制" : (automaticControl.requested ? "取消软件控制" : "启用鼠标控制")
        menuControl.isEnabled = true
        menuTablet.state = output.tabletEnabled ? .on : .off
        refreshNavigationMenu()
        let screens = NSMenu(); screens.autoenablesItems = false
        for (index, _) in displays.enumerated() {
            let item = NSMenuItem(title: screenPicker.itemTitle(at: index + 1), action: #selector(menuSelectScreen(_:)), keyEquivalent: "")
            item.target = self; item.tag = index + 1
            item.state = screenPicker.indexOfSelectedItem == index + 1 ? .on : .off
            item.isEnabled = true; screens.addItem(item)
        }
        menuScreens.submenu = screens; menuScreens.isEnabled = !displays.isEmpty
    }
    func refreshNavigationMenu() {
        let menu = NSMenu(); menu.autoenablesItems = false
        let defaultItem = NSMenuItem(title: "默认模式：" + output.defaultApplicationMode.title, action: nil, keyEquivalent: "")
        let defaultMenu = NSMenu(); defaultMenu.autoenablesItems = false
        for (index, mode) in PenApplicationMode.allCases.enumerated() {
            let item = NSMenuItem(title: mode == .browse ? "浏览（推荐）" : mode.title,
                                  action: #selector(menuSelectDefaultNavigation(_:)), keyEquivalent: "")
            item.target = self; item.tag = index
            item.state = output.defaultApplicationMode == mode ? .on : .off
            defaultMenu.addItem(item)
        }
        defaultItem.submenu = defaultMenu; menu.addItem(defaultItem); menu.addItem(.separator())
        let title = NSMenuItem(title: output.profileName, action: nil, keyEquivalent: "")
        title.isEnabled = false; menu.addItem(title)
        for (index, mode) in PenApplicationMode.allCases.enumerated() {
            let item = NSMenuItem(title: mode.title, action: #selector(menuSelectNavigation(_:)), keyEquivalent: "")
            item.target = self; item.tag = index
            item.state = output.profileMode == mode ? .on : .off
            item.isEnabled = output.profileID != nil
            menu.addItem(item)
        }
        menuNavigation.submenu = menu
        menuNavigation.title = "笔输入模式：" + output.profileMode.title
    }
    @objc func menuSelectNavigation(_ sender: NSMenuItem) {
        guard PenApplicationMode.allCases.indices.contains(sender.tag) else { return }
        output.changeNavigation(PenApplicationMode.allCases[sender.tag]); refreshNavigationMenu(); refreshStats()
    }
    @objc func menuSelectDefaultNavigation(_ sender: NSMenuItem) {
        guard PenApplicationMode.allCases.indices.contains(sender.tag) else { return }
        output.setDefaultApplicationMode(PenApplicationMode.allCases[sender.tag])
        refreshNavigationMenu(); refreshStats()
    }
    @objc func menuSelectScreen(_ sender: NSMenuItem) {
        guard sender.tag > 0, sender.tag < screenPicker.numberOfItems else { return }
        selectTargetDisplay(sender.tag)
    }
    @objc func menuToggle() {
        startupCoordinator.userDidOpenWindow()
        toggle()
        if !enabled && statusLabel.stringValue != "鼠标控制已暂停" { showWindow() }
    }
    @objc func showSettings() { tabs.select(.settings); settingsPage.refresh(); showSelectedPage() }
    @objc func showPermissions() { refreshPermissions(); tabs.select(.permissions); showSelectedPage() }
    @objc func refreshPermissions() { permissionCheckedAt = -Double.infinity; refreshStats() }
    @objc func showAbout() {
        NSApp.orderFrontStandardAboutPanel(options: [.applicationName: "MiPad2Mac", .applicationVersion: appVersion, .credits: NSAttributedString(string: "作者：力利欧 @L245T\nPowered by GPT6-Astra\nCoding致谢：ChatGPT、Gemini\n基于macOS 27开发，macOS 26暂未测试。\n小米平板DP-in触控笔与多指触控适配")])
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc func openProject() { NSWorkspace.shared.open(UpdateChecker.projectURL) }
    @objc func checkUpdates() { guard !nativeUpdater.busy else { return }; tabs.select(.about); showSelectedPage(); updateChecker.check(manual: true, window: window) }
    @objc func updatePreferenceChanged() {
        updateChecker.setAutomatically(autoUpdate.state == .on)
    }

    func refreshScreens() {
        let oldIndex = screenPicker.indexOfSelectedItem - 1
        let previous = displays.indices.contains(oldIndex) ? displays[oldIndex] : nil
        displays.removeAll(); screenPicker.removeAllItems()
        var candidates: [Int] = []
        tabletDisplayIDs = []
        screenPicker.addItem(withTitle: "请选择平板显示器…")
        for screen in NSScreen.screens {
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { continue }
            let id = number.uint32Value
            displays.append(id)
            if CGDisplayIsBuiltin(id) == 0 && screen.localizedName.uppercased().contains("MI DISPLAY") { candidates.append(displays.count); tabletDisplayIDs.append(id) }
            let bounds = CGDisplayBounds(id)
            screenPicker.addItem(withTitle: "\(screen.localizedName) · 逻辑 \(Int(bounds.width))×\(Int(bounds.height)) · ID \(id)\(CGDisplayIsBuiltin(id) != 0 ? "（内置）" : "")")
        }
        targetDisplaySelection.refresh(available: displays)
        let retained = targetDisplaySelection.isManual ? targetDisplaySelection.displayID : previous
        if let previous = retained, let index = displays.firstIndex(of: previous) { screenPicker.selectItem(at: index + 1) }
        else if !targetDisplaySelection.isManual && reader.readyForControl && candidates.count == 1 { screenPicker.selectItem(at: candidates[0]) }
    }
    @objc func monitoringChanged() {
        monitoring = monitoringToggle.state == .on
        UserDefaults.standard.set(monitoring, forKey: "testMonitoringEnabled")
        applyMonitoring(); refreshStats(); updateRefreshTimer()
    }
    func applyMonitoring() {
        packetLabel.isHidden = !monitoring; sampleLabel.isHidden = !monitoring
        testRecord.enabled = monitoring; reader.diagnosticsEnabled = monitoring
        rateTestButton.isEnabled = monitoring && !rateTestActive
        recordStateButton.isEnabled = monitoring
        captureButton.isEnabled = monitoring && !captureActive
        rateTime = ProcessInfo.processInfo.systemUptime; rateReports = reader.reports
        rateOutput = output.downCount + output.upCount + output.moveCount + output.dragCount + output.rightEventCount
        if monitoring { testRecord.append("测试监控已开启") }
        else {
            reader.measurement = nil; rateTestActive = false
            finishPenCapture(reason: "监控关闭")
            controlLabel.stringValue = "测试监控已关闭"
            countsLabel.stringValue = "监控已暂停 · 开启后显示报文、坐标、压力与倾斜"
            packetLabel.stringValue = "报文快照已关闭"
            sampleLabel.stringValue = "坐标显示已暂停"
            rateTestLabel.stringValue = "开启测试监控后可运行 15 秒速率测试。"
        }
    }
    @objc func recordTestState() {
        guard monitoring else { return }
        testRecord.append("控制：\(enabled ? "已开启" : "未开启") · \(screenPicker.titleOfSelectedItem ?? "未选择屏幕")\n\(permissionsLabel.stringValue)\n\(countsLabel.stringValue)\n\(sampleLabel.stringValue)\n\(packetLabel.stringValue)")
    }
    @objc func exportTestRecord() { testRecord.save(in: window, extra: reader.penCapture?.export ?? "") }
    @objc func tabletModeChanged() { setTabletOutput(tabletToggle.state == .on) }
    @objc func menuToggleTablet() { setTabletOutput(!output.tabletEnabled) }
    func setTabletOutput(_ active: Bool) {
        // Release under the old event mode before switching; keep control/pause ownership intact.
        output.release()
        output.tabletEnabled = active
        UserDefaults.standard.set(active, forKey: "tabletOutputEnabled")
        tabletToggle.state = active ? .on : .off
        menuTablet.state = active ? .on : .off
        testRecord.append("压力与倾斜输出：\(active ? "开启" : "关闭")；已结束当前笔画，控制状态保持不变。")
    }
    func setFingerTouchEnabled(_ active: Bool) {
        guard !active || canEnableFingerTouch else { return }
        fingerTouchEnabled = active
        UserDefaults.standard.set(active, forKey: "fingerTouchEnabled")
        if !active {
            output.cancelTouch()
        } else {
            rootTouchHelper.checkAndDeployIfNeeded(alreadyHasTouchHID: reader.touchSupported, inDPIn: reader.readyForControl)
        }
        testRecord.append("手指输入：\(active ? "开启" : "关闭")")
    }
    func setFingerTouchAutoInject(_ active: Bool) {
        rootTouchHelper.autoInjectEnabled = active
        testRecord.append("Root自动注入：\(active ? "开启" : "关闭")")
        if active {
            rootTouchHelper.checkAndDeployIfNeeded(alreadyHasTouchHID: reader.touchSupported, inDPIn: reader.readyForControl)
        }
    }
    func checkOrDeployRootTouch(forceDeploy: Bool = false) {
        rootTouchHelper.checkAndDeployIfNeeded(alreadyHasTouchHID: reader.touchSupported, inDPIn: reader.readyForControl, forceDeploy: forceDeploy)
    }
    func setFloatingKeyboardEnabled(_ active: Bool) {
        floatingKeyboard.enabled = active
        if active && enabled {
            floatingKeyboard.updateTargetBounds(output.mapping.bounds)
            floatingKeyboard.start()
        } else if !active {
            floatingKeyboard.stop()
        }
        testRecord.append("悬浮触控键盘：\(active ? "开启" : "关闭")")
    }
    @objc func startPenCapture() {
        guard monitoring, !captureActive, reader.deviceCount == 1 else { return }
        reader.penCapture = PenCapture(start: ProcessInfo.processInfo.systemUptime, label: capturePicker.titleOfSelectedItem ?? "笔测试")
        captureActive = true; captureButton.isEnabled = false
        captureLabel.stringValue = "采集中：前 5 秒静置，中间 20 秒操作，最后 5 秒静置。"
        testRecord.append("开始笔接口采集：\(capturePicker.titleOfSelectedItem ?? "")；\(Date())")
        updateRefreshTimer()
    }
    func finishPenCapture(reason: String) {
        guard captureActive, let capture = reader.penCapture else { return }
        capture.stop(); captureActive = false; captureButton.isEnabled = monitoring
        captureLabel.stringValue = "\(reason) · \(capture.summary)"
        testRecord.append(captureLabel.stringValue)
        updateRefreshTimer()
    }
    @objc func clearTestRecord() { testRecord.clear() }
    @objc func startRateTest() {
        guard monitoring else { return }
        guard reader.deviceCount > 0 else { rateTestLabel.stringValue = "未连接笔接口，请先连接平板。"; return }
        reader.measurement = InputRateMeasurement(start: ProcessInfo.processInfo.systemUptime)
        testRecord.append("开始 15 秒笔输入速率测试")
        rateTestActive = true; rateTestButton.isEnabled = false
        rateTestLabel.stringValue = "测试开始：请连续画圈 15 秒。启用控制时也会统计提交事件；暂停或离笔时间会计入平均值。"
        updateRefreshTimer()
    }
    func updateRateTest() {
        guard rateTestActive, let m = reader.measurement else { return }
        let remaining = m.start + m.duration - ProcessInfo.processInfo.systemUptime
        if remaining > 0 {
            rateTestLabel.stringValue = "剩余 \(Int(ceil(remaining))) 秒 · 已接收 \(m.reports) 条 · 已提交 \(m.posted) 次；请持续画圈。"
            return
        }
        rateTestActive = false; rateTestButton.isEnabled = true
        rateTestLabel.stringValue = String(format: "15 秒结果：接收 %.1f 条/秒 · 有效坐标 %.1f 条/秒 · 提交 %.1f 次/秒\n坐标变化 %d 次 · 重置 %d 条 · 相邻回调最长间隔 %.1f 毫秒\n应用层统计，含停顿；提交不代表目标应用收到，无数据时不能判断硬件速率。", m.reportRate, m.positionRate, m.postRate, m.positionChanges, m.resetReports, m.maxGap * 1000)
        testRecord.append(rateTestLabel.stringValue)
        updateRefreshTimer()
    }
    func refreshStats() {
        let windowActive = window != nil && window.isVisible && !window.isMiniaturized
        defer { if windowActive { tabs?.model.sync() } }
        if captureActive, let capture = reader.penCapture {
            let remaining = capture.start + capture.duration - ProcessInfo.processInfo.systemUptime
            if remaining <= 0 { finishPenCapture(reason: "采集完成") }
            else { captureLabel.stringValue = "剩余 \(Int(ceil(remaining))) 秒 · \(capture.summary)" }
        }
        if monitoring { updateRateTest() }
        let permissionsRefreshed = ProcessInfo.processInfo.systemUptime - permissionCheckedAt >= 2
        if permissionsRefreshed {
            accessibilityAllowed = AXIsProcessTrusted()
            postAllowed = CGPreflightPostEventAccess()
            inputAllowed = IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted
            if readerStartupDeferred && inputAllowed {
                readerStartupDeferred = false; reader.start()
            }
            settingsPage.refresh()
            permissionCheckedAt = ProcessInfo.processInfo.systemUptime
        }
        let controlName: String
        if #available(macOS 27, *) { controlName = "设备控制和数据访问" } else { controlName = "辅助功能" }
        permissionsLabel.stringValue = "\(controlName)：\(accessibilityAllowed ? "已授权" : "未授权") · 鼠标事件发送：\(postAllowed ? "已允许" : "未允许") · 输入监控：\(inputAllowed ? "已授权" : "未授权")"
        permissionPage.update(control: accessibilityAllowed, input: inputAllowed, post: postAllowed)
        if monitoring {
        countsLabel.stringValue = "已打开接口：\(reader.deviceCount) · 收到报文：\(reader.reports) · 解析成功：\(reader.decoded)"
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = max(0.001, now - rateTime)
        let totalOutput = output.downCount + output.upCount + output.moveCount + output.dragCount + output.rightEventCount
        countsLabel.stringValue += String(format: "\n实时速率（只读）：接收 %.0f 报文/秒 · 提交 %.0f 事件/秒 · 重置报文 %d", Double(reader.reports - rateReports) / elapsed, Double(totalOutput - rateOutput) / elapsed, reader.resetReports)
        rateTime = now; rateReports = reader.reports; rateOutput = totalOutput
        controlLabel.stringValue = enabled
            ? "控制已启用 · 已提交按下/抬起：\(output.downCount)/\(output.upCount) · 移动/拖动：\(output.moveCount)/\(output.dragCount) · 右键：\(output.rightClickCount)\n定位调用：\(output.lastWarpError == .success ? "成功（待测试页验收）" : "失败")"
            : "MiPad2Mac 控制未启用：目标屏幕映射不生效，macOS 仍可能响应触控笔。"
        controlLabel.textColor = enabled ? .systemGreen : .systemOrange
        if enabled, let cursor = CGEvent(source: nil)?.location {
            controlLabel.stringValue += String(format: "\n目标点 %.0f, %.0f · 当前光标 %.0f, %.0f", output.lastPoint.x, output.lastPoint.y, cursor.x, cursor.y)
        }
        packetLabel.stringValue = reader.lastReport
        if let sample = latestSample {
            sampleLabel.stringValue = String(format: "X %.3f · Y %.3f · 接触 %@ · 范围内 %@ · 压感 %d",
                sample.x, sample.y, sample.touching ? "是" : "否", sample.inRange ? "是" : "否", sample.pressure)
            sampleLabel.stringValue += "\n倾斜 X \(sample.tiltX)° / Y \(sample.tiltY)° · barrel \(sample.barrel) · eraser \(sample.eraser) · 有效位置 \(sample.positionValid)\n压力与倾斜输出 \(output.tabletEnabled ? "开" : "关") · 接近/离开提交 \(output.proximityCount)\n浏览滚动 \(output.scrollGestureCount) 次 · 滚动事件提交 \(output.scrollEventCount)"
        }
        }
        if enabled && !permissionsReady { disable(); statusLabel.stringValue = "权限发生变化，控制已暂停。" }
        if permissionsRefreshed {
            attemptAutoStart()
            updateRefreshTimer()
        }
        controlMode.selectedSegment = automaticControl.requested ? 1 : 0
        controlSummary.textColor = enabled ? .systemGreen : (automaticControl.requested ? .systemOrange : .systemRed)
        statusLabel.textColor = reader.readyForControl ? .secondaryLabelColor : .systemOrange
        if enabled { controlSummary.stringValue = "MiPad2Mac 控制已开启" }
        else if !automaticControl.requested { controlSummary.stringValue = "由 macOS 处理，未启用平板坐标映射" }
        else if !permissionsReady { controlSummary.stringValue = "等待授权，尚未接管" }
        else if !reader.readyForControl { controlSummary.stringValue = "等待受支持的笔设备，尚未接管" }
        else if screenPicker.indexOfSelectedItem <= 0 { controlSummary.stringValue = "请选择目标显示器，尚未接管" }
        else { controlSummary.stringValue = automaticControl.pending ? "等待目标就绪，尚未接管" : "尚未接管，请尝试重新连接" }
        if !enabled {
            enableButton.title = automaticControl.requested ? "取消软件控制" : "启用鼠标控制"
            if monitoring && automaticControl.pending { controlLabel.stringValue = permissionsReady ? "等待平板屏幕和受支持的笔接口，准备自动启用。" : "请完成授权；设备和目标屏幕就绪后尝试启用。" }
        }
    }
    var controlStatusHelp: String {
        if !automaticControl.requested {
            return "当前由macOS原生处理输入，目标显示器映射、旋转与翻转设置暂不生效；画面输出不受影响，建议切换回MiPad2Mac控制。"
        }
        if enabled {
            return "已接管平板HID输入通道，将触控笔（及已解锁的多指触控）精确映射至目标显示器。切换回原生处理或退出应用后自动交还系统。"
        }
        return "已请求接管但尚未就绪，请检查目标显示器、平板连接状态及所需系统权限，或点击「重新连接」。"
    }
    var permissionsReady: Bool { accessibilityAllowed && postAllowed && inputAllowed }
    func attemptAutoStart() {
        guard startupCoordinator.initialized, !enabled else { return }
        let index = screenPicker.indexOfSelectedItem - 1
        switch automaticControl.next(permissions: permissionsReady, target: displays.indices.contains(index), pen: reader.readyForControl) {
        case .wait: break
        case .requestPermissions:
            if !startupCoordinator.suppressPermissionPresentation {
                tabs.select(.permissions); presentMainWindow()
            }
        case .enable: enableControl()
        }
    }

    @objc func requestPermissions() {
        guard !(AXIsProcessTrusted() && CGPreflightPostEventAccess()) else { return }
        if !CGPreflightPostEventAccess() { _ = CGRequestPostEventAccess() }
        openPermissionSettings(anchor: "Privacy_Accessibility")
        permissionCheckedAt = -Double.infinity
        statusLabel.stringValue = "请在隐私与安全 → 设备控制和数据访问（旧系统为辅助功能）授权当前应用。更新后若开关已开但仍未授权，请移除旧条目再添加当前应用。"
    }
    @objc func requestInputPermission() {
        guard IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) != kIOHIDAccessTypeGranted else { return }
        if IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) != kIOHIDAccessTypeGranted {
            _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
        }
        openPermissionSettings(anchor: "Privacy_ListenEvent")
        permissionCheckedAt = -Double.infinity
        statusLabel.stringValue = "请在隐私与安全 → 输入监控中开启MiPad2Mac，再返回权限页点“重新检查”。若系统提示需重开应用，请按提示操作。"
    }
    private func openPermissionSettings(anchor: String) {
        // Request APIs need not display a dialog again after a previous decision.
        // Only missing permissions have an enabled request button.
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")!
        if !NSWorkspace.shared.open(url) {
            let alert = NSAlert()
            alert.messageText = "无法打开系统设置"
            alert.informativeText = "请手动打开系统设置 → 隐私与安全，选择设备控制和数据访问或输入监控。"
            alert.runModal()
        }
    }

    @objc func showTestWindow() {
        let index = screenPicker.indexOfSelectedItem - 1
        guard displays.indices.contains(index), let screen = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == displays[index]
        }) else { statusLabel.stringValue = "请先选择平板显示器。"; return }
        testWindow?.close()
        let frame = screen.visibleFrame.insetBy(dx: 60, dy: 60)
        let test = NSWindow(contentRect: frame, styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        test.title = "MiPad2Mac · 轻点与坐标测试"
        test.isReleasedWhenClosed = false
        test.acceptsMouseMovedEvents = true
        let canvas = PointerTestView(frame: NSRect(origin: .zero, size: frame.size))
        canvas.record = { [weak self] message in self?.testRecord.append(message) }
        test.contentView = canvas
        testRecord.append("打开平板触控笔测试页；该窗口记录实际收到的事件。")
        testWindow = test
        test.makeKeyAndOrderFront(nil)
        test.makeFirstResponder(test.contentView)
        statusLabel.stringValue = "测试页已在目标屏幕打开。完整轻点计数增加才代表单击到达；橙色点应跟随笔尖。"
    }
    @objc func controlModeChanged() {
        if controlMode.selectedSegment == 0 { pause() }
        else if !enabled { automaticControl.request(); refreshPermissions() }
        controlMode.selectedSegment = automaticControl.requested ? 1 : 0
    }
    @objc func toggle() {
        if automaticControl.requested { pause(); return }
        automaticControl.request()
        refreshPermissions()
    }
    func enableControl() {
        guard AXIsProcessTrusted(), CGPreflightPostEventAccess(), IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted else { automaticControl.request(); return }
        let index = screenPicker.indexOfSelectedItem - 1
        guard displays.indices.contains(index), reader.readyForControl else {
            statusLabel.stringValue = "请先选择平板屏幕，并连接支持的笔接口。"
            return
        }
        let id = displays[index]
        guard CGDisplayIsActive(id) != 0 else { statusLabel.stringValue = "目标显示器当前不可用，等待重新连接。"; return }
        guard reader.setExclusive(true) else { return }
        output.mapping = Mapping(bounds: CGDisplayBounds(id), rotation: rotationPreferences.mode.angle(systemAngle: CGDisplayRotation(id)),
                                 flipX: flipX.state == .on, flipY: flipY.state == .on)
        floatingKeyboard.updateTargetBounds(output.mapping.bounds)
        if floatingKeyboard.enabled {
            floatingKeyboard.start()
        }
        output.controlActive = true
        enabled = true
        updateRefreshTimer()
        enableButton.title = "暂停鼠标控制"
        statusItem.button?.title = "HID"
        statusLabel.stringValue = reader.touchSupported
            ? "笔与手指触控接口由 MiPad2Mac 使用；切换为原生处理后交还 macOS。"
            : "笔接口由 MiPad2Mac 使用；切换为原生处理后交还 macOS。"
        if automaticNotificationPending {
            automaticNotificationPending = false
            statusLabel.stringValue = "平板触控笔已由 MiPad2Mac 控制，使用当前选择的目标屏幕。"
            controlNotification.show { [weak self] in self?.enabled == true }
        }
    }
    func disable() {
        controlNotification.cancel()
        floatingKeyboard.stop()
        output.controlActive = false
        output.release(); enabled = false
        updateRefreshTimer()
        statusLabel.stringValue = automaticControl.requested ? "软件控制已释放，等待设备和目标就绪。" : "macOS 原生处理，软件未接管。"
        reader.setExclusive(false)
        enableButton.title = "启用鼠标控制"
        statusItem?.button?.title = "HID"
    }
    @objc func pause() { automaticNotificationPending = false; automaticControl.pause(); disable(); statusLabel.stringValue = "鼠标控制已暂停" }
    @objc func targetDisplayChanged() { selectTargetDisplay(screenPicker.indexOfSelectedItem) }
    func selectTargetDisplay(_ item: Int) {
        guard item >= 0 && item < screenPicker.numberOfItems else { return }
        screenPicker.selectItem(at: item)
        let index = item - 1
        targetDisplaySelection.choose(displays.indices.contains(index) ? displays[index] : nil)
        mappingChanged()
    }
    @objc func mappingChanged() {
        let selection = rotationPicker.indexOfSelectedItem
        if DisplayRotationMode.allCases.indices.contains(selection) {
            rotationPreferences.mode = DisplayRotationMode.allCases[selection]
        }
        guard automaticControl.requested else { return }
        let index = screenPicker.indexOfSelectedItem - 1
        if enabled, displays.indices.contains(index), CGDisplayIsActive(displays[index]) != 0 {
            // End the old stroke/proximity before changing coordinate systems; keep the pen seized.
            output.release()
            output.mapping = Mapping(bounds: CGDisplayBounds(displays[index]), rotation: rotationPreferences.mode.angle(systemAngle: CGDisplayRotation(displays[index])),
                                     flipX: flipX.state == .on, flipY: flipY.state == .on)
            floatingKeyboard.updateTargetBounds(output.mapping.bounds)
            statusLabel.stringValue = "映射已更新，MiPad2Mac 控制继续。"
        } else {
            disable()
            automaticControl.retryIfRequested()
            attemptAutoStart()
        }
        tabs?.model.sync()
    }
    func connectionChanged() {
        refreshScreens()
        if let target = connection.observe(penReady: reader.readyForControl, displayIDs: tabletDisplayIDs),
           let index = displays.firstIndex(of: target) {
            disable()
            if !targetDisplaySelection.isManual { screenPicker.selectItem(at: index + 1) }
            automaticControl.request()
            automaticNotificationPending = true
        }
        attemptAutoStart()
        rootTouchHelper.checkAndDeployIfNeeded(alreadyHasTouchHID: reader.touchSupported, inDPIn: reader.readyForControl)
        tabs?.model.sync()
    }
    func penCandidatesChanged() {
        promptedPenCandidates.formIntersection(Set(reader.candidates.map(\.id)))
        tabs?.model.sync()
        guard !penSelectionPending else { return }
        penSelectionPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self else { return }
            self.penSelectionPending = false
            self.offerManualPenSelection()
        }
    }
    func offerManualPenSelection() {
        guard reader.running, automaticControl.requested, permissionsReady,
              window.isVisible, window.attachedSheet == nil, reader.needsManualSelection else { return }
        let ids = Set(reader.manualCandidates.map(\.id))
        guard !ids.isSubset(of: promptedPenCandidates) else { return }
        promptedPenCandidates.formUnion(ids)
        choosePenDevice()
    }
    @objc func choosePenDevice() {
        guard window.attachedSheet == nil else { return }
        let candidates = reader.manualCandidates
        let alert = NSAlert()
        if candidates.isEmpty {
            alert.messageText = "未找到可用的笔设备"
            alert.informativeText = "请连接平板并进入DP-in，再点击重新连接。仅显示笔用途和完整报文格式匹配的设备。"
            alert.addButton(withTitle: "好")
            alert.beginSheetModal(for: window)
            return
        }
        alert.messageText = "选择笔设备"
        alert.informativeText = "请选择平板对应的笔设备。本次选择不会保存；确认定位、点击和绘画正常后，可在设备与显示页单独保存。"
        let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 360, height: 28))
        for candidate in candidates {
            picker.addItem(withTitle: candidate.name + String(format: "（%04x:%04x）", candidate.vendorID, candidate.productID))
        }
        picker.setAccessibilityLabel("笔设备")
        alert.accessoryView = picker
        alert.addButton(withTitle: "使用此设备"); alert.addButton(withTitle: "取消")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn,
                  candidates.indices.contains(picker.indexOfSelectedItem) else { return }
            let id = candidates[picker.indexOfSelectedItem].id
            guard self.reader.manualCandidates.contains(where: { $0.id == id }) else { return }
            self.finishPenCapture(reason: "切换笔设备")
            self.disable()
            if self.reader.selectCandidate(id) {
                self.automaticControl.request(); self.connectionChanged()
            }
            self.refreshStats()
        }
    }
    @objc func saveCustomPenDevice() {
        guard reader.canSaveManualDevice, let profile = reader.manualProfile,
              window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = "保存为自定义笔设备？"
        alert.informativeText = "请先确认“\(profile.product)”的定位、点击和绘画正常。保存后，下次连接相同身份和报文格式的设备会自动尝试接管；可在设置中删除。"
        alert.addButton(withTitle: "保存"); alert.addButton(withTitle: "取消")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn,
                  self.reader.manualProfile?.id == profile.id else { return }
            self.reader.saveManualDevice(); self.tabs.model.sync()
        }
    }
    func removeCustomPenDevice(_ profile: CustomPenDevice) {
        guard window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = "删除自定义笔设备？"
        alert.informativeText = "删除“\(profile.product)”的保存记录。本次连接仍可使用；下次连接将重新按内置规则识别或由你手动选择。"
        alert.addButton(withTitle: "删除"); alert.addButton(withTitle: "取消")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return }
            self.reader.removeSavedDevice(profile.id); self.tabs.model.sync()
        }
    }
    @objc func displayChanged() { connectionChanged(); mappingChanged() }
    @objc func reconnect() {
        finishPenCapture(reason: "重新连接"); disable(); reader.stop(); reader.resetDiagnostics()
        rateTime = ProcessInfo.processInfo.systemUptime; rateReports = 0
        rateOutput = output.downCount + output.upCount + output.moveCount + output.dragCount + output.rightEventCount
        latestSample = nil; sampleLabel.stringValue = "尚未收到坐标"
        automaticControl.request()
        reader.start()
        rootTouchHelper.checkAndDeployIfNeeded(alreadyHasTouchHID: reader.touchSupported, inDPIn: reader.readyForControl)
    }
    @objc func showWindow() {
        refreshPermissions()
        if !permissionsReady { tabs.select(.permissions) }
        showSelectedPage()
        offerManualPenSelection()
    }
    private func showSelectedPage() {
        startupCoordinator.userDidOpenWindow()
        presentMainWindow()
    }
    private func updateRefreshTimer() {
        let windowActive = window != nil && window.isVisible && !window.isMiniaturized
        let activeDiagnostics = monitoring || captureActive || rateTestActive
        let desiredInterval: TimeInterval
        if windowActive || activeDiagnostics {
            desiredInterval = 0.5
        } else if automaticControl.requested && !permissionsReady {
            desiredInterval = 2.0
        } else if enabled {
            desiredInterval = 5.0
        } else {
            desiredInterval = 0
        }
        guard desiredInterval != timerInterval else { return }
        timer?.invalidate()
        timer = nil
        timerInterval = desiredInterval
        guard desiredInterval > 0 else { return }
        let next = Timer(timeInterval: desiredInterval, repeats: true) { [weak self] _ in
            self?.refreshStats()
        }
        next.tolerance = min(1.5, desiredInterval * 0.25)
        timer = next
        RunLoop.main.add(next, forMode: .common)
    }

    private func presentMainWindow() {
        NSApp.setActivationPolicy(.regular)
        window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
        refreshStats()
        updateRefreshTimer()
    }
    func windowDidMiniaturize(_ notification: Notification) {
        updateRefreshTimer()
    }
    func windowDidDeminiaturize(_ notification: Notification) {
        refreshStats()
        updateRefreshTimer()
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard sender === window else { return true }
        switch CloseBehavior.current {
        case .quit: NSApp.terminate(nil)
        case .menuBar:
            for w in NSApp.windows { w.orderOut(nil) }
            NSApp.setActivationPolicy(.accessory)
        case .dock:
            window.orderOut(nil)
            NSApp.setActivationPolicy(.regular)
        }
        updateRefreshTimer()
        return false
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow(); return true
    }
    @objc func quit() { NSApp.terminate(nil) }
    func applicationWillTerminate(_ notification: Notification) { disable(); reader.stop(); timer?.invalidate(); updateChecker.stop() }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

if CommandLine.arguments.contains("--window-button-manual-fixture") {
    let app = NSApplication.shared
    let fixture = ManualWindowButtonFixture()
    app.delegate = fixture
    app.setActivationPolicy(.regular)
    app.run()
} else if CommandLine.arguments.contains("--window-button-event-check") {
    let app = NSApplication.shared
    let check = WindowButtonEventCheck()
    app.delegate = check
    app.setActivationPolicy(.regular)
    app.run()
} else if CommandLine.arguments.contains("--pointer-event-check") {
    let app = NSApplication.shared
    let check = PointerEventCheck()
    app.delegate = check
    app.setActivationPolicy(.regular)
    app.run()
} else if CommandLine.arguments.contains("--probe") {
    // Read-only probe: never requests Accessibility and never posts mouse events.
    print("MiPad2Mac \(appVersion) read-only probe")
    print("Input monitoring status: \(IOHIDCheckAccess(kIOHIDRequestTypeListenEvent).rawValue)")
    for screen in NSScreen.screens { print("Display: \(screen.localizedName), \(screen.frame)") }
    let reader = HIDReader()
    reader.start()
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 15))
    print("Devices: \(reader.deviceCount); reports: \(reader.reports); decoded: \(reader.decoded)")
    print(reader.lastReport)
    reader.stop()
} else {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    // Delay foreground presentation until the startup source and migration decision are known.
    app.setActivationPolicy(.accessory)
    app.run()
}
