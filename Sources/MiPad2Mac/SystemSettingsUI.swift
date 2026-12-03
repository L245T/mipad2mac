import AppKit
import SwiftUI
import MiPadCore

enum SettingsDestination: Int, CaseIterable {
    case control, applicationModes, permissions, testing, settings, about
    var title: String {
        switch self {
        case .control: return "控制"
        case .applicationModes: return "应用输入模式"
        case .permissions: return "权限检查"
        case .testing: return "测试"
        case .settings: return "设置"
        case .about: return "关于"
        }
    }
    var symbol: String {
        switch self {
        case .control: return "pencil"
        case .applicationModes: return "square.stack"
        case .permissions: return "checkmark.shield"
        case .testing: return "waveform.path"
        case .settings: return "gearshape"
        case .about: return "info.circle"
        }
    }
}

/// The presentation bridge refreshes at the existing 2 Hz UI cadence, never the HID cadence.
final class SettingsPresentation: ObservableObject {
    unowned let app: AppDelegate
    @Published var generation = 0
    @Published var selection = SettingsDestination.control
    @Published var contentTopInset: CGFloat = 0
    private var signature = ""
    init(_ app: AppDelegate) { self.app = app }
    func sync() {
        let fields = [app.statusLabel.stringValue, app.controlSummary.stringValue,
            app.permissionsLabel.stringValue, app.updateLabel.stringValue,
            app.reader.candidates.map { $0.id.uuidString }.joined(),
            app.reader.customPens.devices.map { $0.id.uuidString }.joined(),
            String(app.reader.canSaveManualDevice), app.reader.manualProfile?.id.uuidString ?? "",
            app.settingsPage.loginStatus.stringValue, app.settingsPage.loginError.stringValue,
            app.captureLabel.stringValue, app.rateTestLabel.stringValue,
            app.screenPicker.itemTitles.joined(), String(app.screenPicker.indexOfSelectedItem),
            String(app.enabled), String(app.output.tabletEnabled), String(app.output.momentumEnabled), String(app.monitoring),
            String(app.fingerTouchEnabled), String(app.rootTouchHelper.autoInjectEnabled), app.rootTouchHelper.state.summary, String(app.reader.touchSupported),
            String(app.output.touchPreferences.naturalScrolling), String(app.output.touchPreferences.twoFingerZoomEnabled), app.output.touchPreferences.threeFingerMode.rawValue, app.output.touchPreferences.longPressAction.rawValue, String(app.output.touchPreferences.fourFingerPinchEnabled), String(app.output.touchPreferences.palmRejectionEnabled),
            String(app.output.buttonPreferences.radius),
            app.output.defaultApplicationMode.rawValue,
            app.output.configuredProfiles.map { "\($0.bundleID):\($0.name):\($0.mode.rawValue)" }.joined(separator: "|"),
            app.output.profileID ?? "", app.output.profileName, app.output.profileMode.rawValue, String(app.output.profileExcluded),
            String(app.rotationPicker.indexOfSelectedItem), String(app.flipX.state.rawValue), String(app.flipY.state.rawValue),
            String(app.automaticControl.requested), String(app.captureActive), String(app.rateTestActive), String(app.automaticControl.pending),
            String(app.settingsPage.materialToggle.state.rawValue), String(app.settingsPage.loginToggle.state.rawValue), String(app.autoUpdate.state.rawValue), String(app.updateChecker.interval.rawValue), app.updateChecker.channel.rawValue, app.startupCoordinator.notices.map { $0.rule.key }.joined(), app.nativeUpdater.message, String(app.nativeUpdater.busy), String(app.updateChecker.scheduler.state.active != nil)]
            + (app.monitoring ? [app.countsLabel.stringValue, app.sampleLabel.stringValue, app.packetLabel.stringValue, app.controlLabel.stringValue, app.testRecord.displayText] : [])
        let next = fields.joined(separator: "\u{1f}")
        if next != signature { signature = next; generation += 1 }
    }
    func act(_ action: () -> Void) { action(); app.refreshStats(); generation += 1 }
}

final class SystemSettingsController: NSSplitViewController {
    let model: SettingsPresentation
    private var opaqueSidebar: NSView?
    static let names = SettingsDestination.allCases.map(\.title)
    init(app: AppDelegate) { model = SettingsPresentation(app); super.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { fatalError() }
    override func viewDidLoad() {
        super.viewDidLoad()
        splitView.isVertical = true
        let sidebarController = SettingsNavigation(model: model)
        let sidebar = NSSplitViewItem(sidebarWithViewController: sidebarController)
        sidebar.canCollapse = false; sidebar.minimumThickness = 180; sidebar.maximumThickness = 180
        let detail = NSSplitViewItem(viewController: SettingsContentController(model: model))
        detail.minimumThickness = 480
        addSplitViewItem(sidebar); addSplitViewItem(detail)
        NotificationCenter.default.addObserver(self, selector: #selector(updateMaterial), name: Notification.Name("MiPadSidebarAppearanceChanged"), object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(updateMaterial), name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        updateMaterial()
    }
    func install(in window: NSWindow) {
        window.contentViewController = self
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.toolbarStyle = .unified
        let toolbar = NSToolbar(identifier: "MiPadSettingsToolbar")
        toolbar.showsBaselineSeparator = true
        window.toolbar = toolbar
        (splitViewItems.last?.viewController as? SettingsContentController)?.install(in: window)
        (splitViewItems.first?.viewController as? SettingsNavigation)?.install(in: window)
        select(.control)
    }
    func selectTabViewItem(at index: Int) {
        guard let destination = SettingsDestination(rawValue: index) else { return }
        select(destination)
    }
    func select(_ destination: SettingsDestination) {
        model.selection = destination
        (splitViewItems.first?.viewController as? SettingsNavigation)?.select(destination.rawValue)
        model.app.window.title = destination.title
        (splitViewItems.last?.viewController as? SettingsContentController)?.heading.stringValue = destination.title
    }
    @objc private func updateMaterial() {
        guard let sidebar = splitViewItems.first?.viewController.view else { return }
        let enabled = UserDefaults.standard.object(forKey: "sidebarTransparency") as? Bool ?? true
        // NSSplitViewItem's sidebar behavior supplies the native material.
        let useSystemMaterial = enabled && !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        if !useSystemMaterial {
            if opaqueSidebar == nil {
                let background = OpaqueSidebarBackground()
                background.frame = sidebar.bounds; background.autoresizingMask = [.width, .height]
                sidebar.addSubview(background, positioned: .below, relativeTo: nil); opaqueSidebar = background
            }
        } else { opaqueSidebar?.removeFromSuperview(); opaqueSidebar = nil }
    }
    deinit { NotificationCenter.default.removeObserver(self); NSWorkspace.shared.notificationCenter.removeObserver(self) }
}

struct SettingsDetail: View {
    @ObservedObject var model: SettingsPresentation
    @StateObject private var longPressHelpState = LongPressHelpState()
    private var app: AppDelegate { model.app }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                switch model.selection {
                case .control: control
                case .applicationModes: AppPenModesPage(model: model)
                case .permissions: permissions
                case .testing: testing
                case .settings: settings
                case .about: about
                }
            }.padding(20).padding(.top, model.contentTopInset).frame(maxWidth: .infinity, alignment: .leading)
                .background(SettingsScrollTrack(extendsUnderTitlebar: true, topInset: model.contentTopInset))
        }.scrollIndicators(.automatic)
            .ignoresSafeArea(.container, edges: .top)
            .background(Color(nsColor: .textBackgroundColor)).textSelection(.enabled)
            .controlSize(.regular).toggleStyle(SettingsToggleStyle()).labeledContentStyle(SettingsValueStyle())
            .sheet(isPresented: $longPressHelpState.shown) { longPressHelp }
    }
    private func settingDescription(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary)
            .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
    }
    private func footerNote(_ text: String) -> some View {
        Text(text).font(.footnote).foregroundStyle(.secondary)
            .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
    }
    private func help(_ text: String) -> some View { ExplanationButton(text: text) }
    private func status(_ text: String, good: Bool) -> some View {
        Text(text).foregroundStyle(good ? Color.green : Color.red).font(.callout)
    }
    private var control: some View {
        Group {
            SettingsSection {
                SettingsPicker("处理方式", selection: Binding(get: { app.automaticControl.requested ? 1 : 0 }, set: { value in model.act { app.controlMode.selectedSegment = value; app.controlModeChanged() } })) {
                    Text("macOS 原生处理").tag(0); Text("MiPad2Mac 控制").tag(1)
                }
                HStack(spacing: 12) {
                    Text("状态"); Spacer(minLength: 12)
                    Text(app.controlSummary.stringValue).foregroundStyle(Color(nsColor: app.controlSummary.textColor ?? .secondaryLabelColor))
                    ExplanationButton(text: app.controlStatusHelp, label: "处理方式说明")
                }
                if !app.enabled && app.automaticControl.requested {
                    Text(app.statusLabel.stringValue).font(.callout).foregroundStyle(.secondary)
                }
                HStack { Button("选择笔设备…") { app.choosePenDevice() }; Spacer(); Button("权限检查…") { app.showPermissions() }; Button("重新连接") { model.act { app.reconnect() } } }
                if let profile = app.reader.manualProfile {
                    LabeledContent("本次手动选择") { Text(profile.product).foregroundStyle(.secondary) }
                    if app.reader.canSaveManualDevice {
                        HStack {
                            Text("本次选择尚未保存").font(.callout).foregroundStyle(.secondary)
                            Spacer()
                            Button("保存为自定义笔设备…") { app.saveCustomPenDevice() }
                        }
                    }
                }
            } footer: {
                Text("当前仅支持触控笔输入。")
            }
            SettingsSection {
                SettingsPicker("目标显示器", selection: Binding(get: { app.screenPicker.indexOfSelectedItem }, set: { value in model.act { app.selectTargetDisplay(value) } })) {
                    ForEach(Array(app.screenPicker.itemTitles.enumerated()), id: \.offset) { Text($0.element).tag($0.offset) }
                }
                SettingsPicker("旋转方向", selection: Binding(get: { app.rotationPicker.indexOfSelectedItem }, set: { value in model.act { app.rotationPicker.selectItem(at: value); app.mappingChanged() } })) {
                    ForEach(Array(app.rotationPicker.itemTitles.enumerated()), id: \.offset) { Text($0.element).tag($0.offset) }
                }
                Toggle("水平翻转", isOn: Binding(get: { app.flipX.state == .on }, set: { value in model.act { app.flipX.state = value ? .on : .off; app.mappingChanged() } }))
                Toggle("垂直翻转", isOn: Binding(get: { app.flipY.state == .on }, set: { value in model.act { app.flipY.state = value ? .on : .off; app.mappingChanged() } }))
            } header: { Text("显示器") } footer: { footerNote("“跟随系统”自动适配目标显示器的旋转，也可手动指定角度；旋转方向自动保存。修改映射会结束当前笔画，处理方式保持不变。目标显示器仅用于本次运行，不会自动保存；手动选屏后不会被自动识别覆盖。显示的是逻辑分辨率。") }
            SettingsSection {
                Toggle(isOn: Binding(get: { app.output.tabletEnabled }, set: { value in model.act { app.setTabletOutput(value) } })) {
                    Text("压力与倾斜"); settingDescription("向支持的绘画软件发送笔压与倾斜数据。")
                }.accessibilityLabel("压力与倾斜")
                HStack(spacing: 12) {
                    Toggle("惯性滚动", isOn: Binding(get: { app.output.momentumEnabled }, set: { value in model.act { app.output.momentumEnabled = value } }))
                    ExplanationButton(text: "仅用于浏览模式的滚动，对所有应用生效，默认开启并自动保存。\n\n快速滑动后抬笔，内容沿原方向继续滚动并逐渐停止。延续距离主要取决于速度，笔压仅小幅调整距离，不用于切换模式。\n\n停稳后抬笔不继续滚动；再次落笔、切换应用、目标失效或释放控制时停止。横向与纵向使用同一设置，不影响点击、拖选或绘画。", label: "惯性滚动说明")
                }
                settingDescription("浏览时抬笔继续滚动；停稳不续滚，再次落笔立即停止。")
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 12) {
                        Text("笔尖模糊触控")
                        Spacer()
                        Text(app.output.buttonPreferences.radius == 0 ? "关闭" : "\(Int(app.output.buttonPreferences.radius))点")
                            .monospacedDigit().foregroundStyle(.secondary)
                        ExplanationButton(text: "点按小按钮附近时，尝试点击范围内最近的可用按钮。范围按按钮边缘计算，单位为屏幕逻辑点；默认6点，0关闭。\n\n原生窗口的关闭、最小化和绿色按钮在浏览、指针及绘画模式中均可尝试，包括本软件窗口。只有系统提供可靠按钮位置时生效，不采用固定位置；自绘窗口按钮可能无法识别。\n\n普通内容小按钮仍需完整核对，绘画画布不吸附。文字和已命中的控件不吸附；顶栏拖动、滚动和长按右键保留原始位置。候选相近、查询失败、按钮隐藏或被遮挡时保留原始点按；窗口改变则取消点击。设置自动保存，与长按和双击防抖分别设置；调整后抬笔重新落下。", label: "笔尖模糊触控说明")
                    }
                    SettingsIntegerSlider(value: Binding(get: { app.output.buttonPreferences.radius }, set: { value in
                        model.act { app.output.changeButtonRadius(value) }
                    }), label: "笔尖模糊触控", distanceTicks: true)
                    settingDescription("尝试点中附近的小按钮；0关闭，无法可靠识别时保留原始点击。")
                }
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 12) {
                        Text("双击与三击防抖")
                        Spacer()
                        Text(clickJitterValueLabel).monospacedDigit().foregroundStyle(.secondary)
                        ExplanationButton(text: "用于接续双击、三击，允许落笔位置稍有偏移和点按中轻微移动。0–18表示增加的容差，单位为逻辑点，默认中（4）。\n\n无（0）保留原判定：落笔间距小于5点，点按中移动小于4点。默认允许间距小于9点、移动小于8点；启用额外容差时，连续点击以第一下的位置为基准。\n\n数值越大，邻近点击越容易合并。不改变系统双击时间、鼠标移动、开始滚动的门槛或绘画输出。设置自动保存，与长按防抖分别设置；长按防抖只影响停笔等待右键。", label: "双击与三击防抖说明")
                    }
                    SettingsIntegerSlider(value: Binding(get: { app.output.clickPreferences.jitterTolerance }, set: { value in
                        model.act { app.output.changeClickTolerance(value) }
                    }), label: "双击与三击防抖")
                    settingDescription("容忍连续点按的偏移；过大可能合并邻近点击。")
                }
                LabeledContent("虚拟按键") {
                    Text("暂不支持").foregroundStyle(.secondary)
                    ExplanationButton(text: "小米平板当前固件向Mac提供的笔数据不包含捏、双击或滑动笔杆等手势数据。硬件连接未提供这些数据，MiPad2Mac无法获取并适配为虚拟按键。", label: "虚拟按键暂不支持的原因")
                }
            } header: { Text("笔输入") } footer: { EmptyView() }
            SettingsSection {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("长按右键")
                        HStack(spacing: 12) {
                            Button("遇到问题，无法触发？") { showLongPressHelp(section: 0) }
                            Button("兼容设置…") { showLongPressHelp(section: 1) }
                        }.buttonStyle(.link).font(.callout)
                    }
                    Spacer()
                    Toggle("长按右键", isOn: Binding(get: { app.output.longPress.enabled }, set: { value in model.act { app.output.changeLongPress { $0.enabled = value } } }))
                        .labelsHidden().toggleStyle(.switch).controlSize(.mini).fixedSize().accessibilityLabel("长按右键")
                }
                LabeledContent("长按时间") {
                    HStack {
                        Text(app.output.longPress.delay, format: .number.precision(.fractionLength(1)))
                            .monospacedDigit()
                        Text("秒")
                        Stepper("长按时间", value: Binding(get: { app.output.longPress.delay }, set: { value in model.act { app.output.changeLongPress { $0.delay = value } } }), in: 0.3...2, step: 0.1)
                            .labelsHidden().accessibilityLabel("长按时间，秒")
                    }
                }.disabled(!app.output.longPress.enabled)
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 12) {
                        Text("长按防抖")
                        Spacer()
                        Text(jitterValueLabel).monospacedDigit().foregroundStyle(.secondary)
                        ExplanationButton(text: "用于等待长按右键时容忍笔尖抖动。数值越大，开始拖动前也需移动更远；不改变长按等待时间或双击、三击的位置容差。\n\n可选择0–18的任一整数，单位为逻辑点。\n\n默认中（4），保留原有手感。无（0）不容忍实际位移，但完全静止仍可触发长按右键。\n\n设置自动保存；绘画模式不受影响。", label: "长按防抖说明")
                    }
                    SettingsIntegerSlider(value: Binding(get: { app.output.longPress.jitterFilter.tolerance }, set: { value in
                        model.act { app.output.changeLongPress { $0.jitterFilter = LongPressJitterFilter(tolerance: value) } }
                    })).disabled(!app.output.longPress.enabled)
                    settingDescription("数值越大，越能容忍笔尖抖动；开始拖动也需移动更远。")
                }
            } header: { Text("长按右键") } footer: { EmptyView() }
            SettingsSection("手指输入") {
                Toggle("启用手指输入", isOn: Binding(
                    get: { app.fingerTouchEnabled },
                    set: { value in model.act { app.setFingerTouchEnabled(value) } }
                ))
                Toggle("自然滚动方向", isOn: Binding(
                    get: { app.output.touchPreferences.naturalScrolling },
                    set: { value in model.act { app.output.touchPreferences.naturalScrolling = value } }
                )).disabled(!app.fingerTouchEnabled)
                Toggle("双指捏合缩放", isOn: Binding(
                    get: { app.output.touchPreferences.twoFingerZoomEnabled },
                    set: { value in model.act { app.output.touchPreferences.twoFingerZoomEnabled = value } }
                )).disabled(!app.fingerTouchEnabled)
                Picker("单指长按", selection: Binding(
                    get: { app.output.touchPreferences.longPressAction },
                    set: { value in model.act { app.output.touchPreferences.longPressAction = value } }
                )) {
                    ForEach(FingerLongPressAction.allCases, id: \.self) { action in
                        Text(action.title).tag(action)
                    }
                }.disabled(!app.fingerTouchEnabled)
                Picker("三指手势", selection: Binding(
                    get: { app.output.touchPreferences.threeFingerMode },
                    set: { value in model.act { app.output.touchPreferences.threeFingerMode = value } }
                )) {
                    ForEach(ThreeFingerGestureMode.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }.disabled(!app.fingerTouchEnabled)
                Toggle("四指捏合／张开（启动台／显示桌面）", isOn: Binding(
                    get: { app.output.touchPreferences.fourFingerPinchEnabled },
                    set: { value in model.act { app.output.touchPreferences.fourFingerPinchEnabled = value } }
                )).disabled(!app.fingerTouchEnabled)
                VStack(alignment: .leading, spacing: 6) {
                    Toggle("笔手防误触与边缘过滤", isOn: Binding(
                        get: { app.output.touchPreferences.palmRejectionEnabled },
                        set: { value in model.act { app.output.touchPreferences.palmRejectionEnabled = value } }
                    )).disabled(!app.fingerTouchEnabled)
                    settingDescription("触控笔使用及抬笔后 0.3 秒内屏蔽手指输入，同时过滤屏幕极边缘的静止握持手指。")
                }
                VStack(alignment: .leading, spacing: 6) {
                    Toggle("检测到 Root 时自动注入", isOn: Binding(
                        get: { app.rootTouchHelper.autoInjectEnabled },
                        set: { value in model.act { app.setFingerTouchAutoInject(value) } }
                    ))
                    settingDescription("平板开启 USB 调试并具备 Root 时，在内存临时解锁原生 914 字节多指 + 笔 HID；不修改系统分区，重启平板自动还原。")
                }
                LabeledContent("Root 与触控状态") {
                    HStack(spacing: 8) {
                        Text(app.rootTouchHelper.state.summary)
                            .foregroundStyle(fingerTouchStatusColor)
                            .multilineTextAlignment(.trailing)
                        if app.rootTouchHelper.state == .rootedNotDeployed {
                            Button("立即注入") {
                                model.act { app.checkOrDeployRootTouch(forceDeploy: true) }
                            }
                            .controlSize(.small)
                        } else {
                            Button("重新检测") {
                                model.act { app.checkOrDeployRootTouch(forceDeploy: false) }
                            }
                            .controlSize(.small)
                            .disabled(app.rootTouchHelper.state.isChecking)
                        }
                        ExplanationButton(text: "小米平板固件默认检测到 Mac 的 USB-PD 标识后会隐藏多点触控描述符。\n\n已 Root 并开启 USB 调试的平板，可由 MiPad2Mac 通过内存级 bind-mount 临时解除该屏蔽（仅改 1 字节路径特征，不改动 /odm 分区、不影响快充，重启自动恢复）。未 Root 的平板将保持纯触控笔模式。", label: "手指输入与 Root 自动注入说明")
                    }
                }
            }
        }
    }
    private func showLongPressHelp(section: Int) {
        longPressHelpState.prepare(for: app.window)
        longPressHelpState.section = section
        longPressHelpState.shown = true
    }
    private var fingerTouchStatusColor: Color {
        switch app.rootTouchHelper.state {
        case .activeNativeTouch, .deployedReady: return .green
        case .deployedNeedsReenterDPIn, .rootedNotDeployed: return .orange
        case .failed: return .red
        default: return .secondary
        }
    }
    private var jitterValueLabel: String {
        let level = app.output.longPress.jitterFilter
        let number = String(Int(level.tolerance))
        if level == .medium { return "中 · 4（默认）" }
        return LongPressJitterFilter.landmarks.contains(level) ? "\(level.title) · \(number)" : number
    }
    private var clickJitterValueLabel: String {
        let value = app.output.clickPreferences.jitterTolerance
        let level = LongPressJitterFilter(tolerance: value)
        if value == ClickPreferences.defaultTolerance { return "中 · 4（默认）" }
        return LongPressJitterFilter.landmarks.contains(level) ? "\(level.title) · \(Int(value))" : String(Int(value))
    }
    private var longPressHelp: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Text("长按右键帮助").font(.title2.bold())
                Picker("帮助内容", selection: $longPressHelpState.section) {
                    Text("排查步骤").tag(0)
                    Text("兼容设置").tag(1)
                }.pickerStyle(.segmented).labelsHidden().padding(.top, 8)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(20)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if longPressHelpState.section == 0 { longPressTroubleshooting }
                    else { longPressCompatibility }
                }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
                .background(SettingsScrollTrack())
            }.background(Color(nsColor: .textBackgroundColor))
            Divider()
            HStack {
                if longPressHelpState.section == 1 {
                    Text("设置自动保存").font(.footnote).foregroundStyle(.secondary)
                }
                Spacer()
                Button("完成") { longPressHelpState.shown = false }
                    .keyboardShortcut(.defaultAction)
            }.padding(.horizontal, 20).padding(.vertical, 14)
        }
        .frame(width: longPressHelpState.size.width, height: longPressHelpState.size.height)
        .controlSize(.regular).toggleStyle(SettingsToggleStyle())
        .onExitCommand { longPressHelpState.shown = false }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResizeNotification, object: app.window)) { _ in
            longPressHelpState.fit(to: app.window)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeScreenNotification, object: app.window)) { _ in
            longPressHelpState.fit(to: app.window)
        }
    }
    private var longPressTroubleshooting: some View {
        Group {
            SettingsSection {
                DisclosureGroup {
                    settingDescription("先开启MiPad2Mac控制和长按右键。进入拖动后，本次接触不再触发右键。应用输入模式设为绘画时，不触发长按。窗口顶栏和工具栏保留即时点击与拖动。")
                } label: {
                    Text("1. 确认长按条件").font(.headline)
                }.disclosureGroupStyle(HelpDisclosureStyle(summary: "笔尖停住，等到设定时间；先在桌面试一次。"))
            }
            SettingsSection {
                DisclosureGroup {
                    settingDescription("用鼠标右键或触控板双指点按对照。CrxMouse等扩展可能拦截首次右键；可临时停用扩展验证，或关闭扩展的右键菜单拦截。")
                } label: {
                    Text("2. 仅浏览器不响应？").font(.headline)
                }.disclosureGroupStyle(HelpDisclosureStyle(summary: "检查鼠标手势扩展；需要时使用兼容设置。", compatibilityAction: { longPressHelpState.section = 1 }))
            }
            SettingsSection {
                DisclosureGroup {
                    settingDescription("到测试页临时开启监控与日志，复现一次后查看长按判定记录，排查完关闭监控。事件提交计数不代表目标已显示菜单。")
                } label: {
                    Text("3. 仍无响应？").font(.headline)
                }.disclosureGroupStyle(HelpDisclosureStyle(summary: "部分区域没有菜单，网页也可能自行处理右键。"))
            }
            footerNote("展开各项查看详细说明。")
        }.fixedSize(horizontal: false, vertical: true)
    }
    private var longPressCompatibility: some View {
        Group {
            SettingsSection {
                Toggle("兼容鼠标手势扩展", isOn: Binding(get: { app.output.longPress.compatibilityEnabled }, set: { value in
                    model.act { app.output.changeLongPress { $0.compatibilityEnabled = value } }
                }))
            } footer: {
                footerNote("开启后，在所选应用中长按会连续发送两次右键，适用于需要再次右键才显示菜单的鼠标手势扩展。")
            }
            SettingsSection {
                if app.output.longPress.compatibilityApplications.isEmpty {
                    HStack(spacing: 10) {
                        Image(systemName: "app.dashed").font(.title2).foregroundStyle(.secondary).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("尚未添加应用")
                            settingDescription("添加后，兼容模式才会在该应用中生效。")
                        }
                    }.padding(.vertical, 4)
                }
                ForEach(app.output.longPress.compatibilityApplications.keys.sorted(), id: \.self) { id in
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(app.output.longPress.compatibilityApplications[id] ?? id)
                                .fixedSize(horizontal: false, vertical: true)
                            if app.output.applicationProfiles.mode(for: id) == .drawing {
                                settingDescription("此应用使用绘画模式，不触发长按")
                            }
                        }
                        Spacer(minLength: 8)
                        Button("移除") { model.act { app.output.changeLongPress { settings in
                            var apps = settings.compatibilityApplications; apps.removeValue(forKey: id); settings.compatibilityApplications = apps
                        } } }
                        .accessibilityLabel("移除兼容应用 \(app.output.longPress.compatibilityApplications[id] ?? id)")
                    }
                }
                HStack {
                    Spacer()
                    Button("添加应用…") { model.act { app.output.addCompatibilityApplication() } }
                }
            } header: { Text("所选应用") } footer: {
                footerNote("关闭兼容选项会保留所选应用；绘画模式不使用长按及兼容右键。软件不会自动检测或修改浏览器扩展。")
            }
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange).accessibilityHidden(true)
                Text("注意：此设置也会影响通过本地文件路径打开的静态网页。未拦截右键的页面可能出现菜单关闭、重新弹出等异常；遇到此情况，请关闭兼容选项。")
                    .font(.callout).fontWeight(.semibold)
                    .fixedSize(horizontal: false, vertical: true)
            }.padding(.horizontal, 10)
        }
    }
    private var permissions: some View {
        Group {
            if !app.startupCoordinator.notices.isEmpty { MigrationPermissionNotice(model: model) }
            SettingsSection {
                LabeledContent("控制与事件发送") {
                    status(app.accessibilityAllowed && app.postAllowed ? "已授权" : "未授权", good: app.accessibilityAllowed && app.postAllowed)
                    Button("申请权限…") { model.act { app.requestPermissions() } }.disabled(app.accessibilityAllowed && app.postAllowed)
                }
                LabeledContent("输入监控") {
                    status(app.inputAllowed ? "已授权" : "未授权", good: app.inputAllowed)
                    Button("申请权限…") { model.act { app.requestInputPermission() } }.disabled(app.inputAllowed)
                }
            } header: { Text("所需权限") } footer: { footerNote("选择MiPad2Mac控制后，权限、笔设备和目标屏幕就绪时尝试启用。授权后点“重新检查”；若系统提示需重开应用，请按提示操作。") }
            SettingsSection { HStack { Text("权限检查"); help("macOS 27 的控制权限名为“设备控制和数据访问”，旧系统称“辅助功能”。两种权限分别申请，已授权按钮不可重复申请。"); Spacer(); Button("重新检查") { model.act { app.refreshPermissions() } } } }
            PermissionRecoverySection(expandForMigration: !app.permissionsReady && !app.startupCoordinator.notices.isEmpty)

        }
    }
    private var testing: some View {
        Group {
            SettingsSection {
                Toggle(isOn: Binding(get: { app.monitoring }, set: { value in model.act { app.monitoringToggle.state = value ? .on : .off; app.monitoringChanged() } })) {
                    Text("测试监控与日志"); settingDescription("关闭不影响正常笔控制，已有记录仍可导出。")
                }.accessibilityLabel("测试监控与日志")
                LabeledContent("定位、轻点与拖动") { Button("打开测试页") { app.showTestWindow() } }
            }
            SettingsSection("输入与输出") {
                if app.monitoring {
                    Text(app.countsLabel.stringValue)
                    Text(app.controlLabel.stringValue)
                    Text(app.sampleLabel.stringValue)
                    DisclosureGroup("原始报文") { Text(app.packetLabel.stringValue).font(.system(.caption, design: .monospaced)) }
                } else { Text("监控已暂停").foregroundStyle(.secondary) }
                LabeledContent("输入速率") { Button("测试 15 秒") { model.act { app.startRateTest() } }.disabled(!app.monitoring || app.rateTestActive) }
                if app.monitoring { Text(app.rateTestLabel.stringValue).font(.callout).foregroundStyle(.secondary) }
            }
            SettingsSection {
                SettingsPicker("采集操作", selection: Binding(get: { app.capturePicker.indexOfSelectedItem }, set: { app.capturePicker.selectItem(at: $0); model.generation += 1 })) {
                    ForEach(Array(app.capturePicker.itemTitles.enumerated()), id: \.offset) { Text($0.element).tag($0.offset) }
                }
                LabeledContent("笔报文诊断") { help("仅采集已打开的笔接口。每次最多 30 秒、12000 条、2 MiB；新采集替换旧原始数据，导出包含最近一次采集。请在操作前后静置对照。"); Button("采集 30 秒") { model.act { app.startPenCapture() } }.disabled(!app.monitoring || app.captureActive) }
                Text(app.captureLabel.stringValue).font(.callout).foregroundStyle(.secondary)
            }
            SettingsSection("测试记录") {
                HStack { Button("记录状态") { model.act { app.recordTestState() } }.disabled(!app.monitoring); Spacer(); Button("导出…") { app.exportTestRecord() }; Button("清空") { model.act { app.clearTestRecord() } } }
                Text(app.testRecord.displayText.isEmpty ? "暂无记录" : app.testRecord.displayText)
                    .font(.system(.caption, design: .monospaced)).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
    private var settings: some View {
        Group {
            SettingsSection {
                if app.reader.customPens.devices.isEmpty {
                    Text("尚未保存自定义笔设备").foregroundStyle(.secondary)
                }
                ForEach(app.reader.customPens.devices) { device in
                    LabeledContent(device.product) {
                        Button("删除…") { app.removeCustomPenDevice(device) }
                    }
                }
            } header: { Text("自定义笔设备") } footer: {
                footerNote("手动选择仅用于本次连接。确认使用正常后，在控制页单独保存；下次连接会核对设备身份和完整报文格式。")
            }
            SettingsSection {
                Toggle(isOn: Binding(get: { app.settingsPage.materialToggle.state == .on }, set: { value in model.act { app.settingsPage.materialToggle.state = value ? .on : .off; app.settingsPage.materialChanged() } })) {
                    Text("透明侧栏"); settingDescription("采用系统侧栏材质，遵循降低透明度设置。")
                }.accessibilityLabel("透明侧栏")
                SettingsPicker("关闭窗口时", selection: Binding(get: { app.settingsPage.closePicker.indexOfSelectedItem }, set: { value in model.act { app.settingsPage.closePicker.selectItem(at: value); app.settingsPage.closeChanged() } })) {
                    Text("留在菜单栏").tag(0); Text("保留 Dock 图标").tag(1); Text("退出软件").tag(2)
                }
            } header: { Text("外观与窗口") } footer: { footerNote("留在菜单栏时隐藏 Dock 图标，笔控制继续运行。") }
            SettingsSection {
                Toggle("登录 Mac 时自动启动", isOn: Binding(get: { app.settingsPage.loginToggle.state == .on }, set: { value in model.act { app.settingsPage.loginToggle.state = value ? .on : .off; app.settingsPage.loginChanged() } }))
                if !app.settingsPage.loginStatus.isHidden { Text(app.settingsPage.loginStatus.stringValue).foregroundStyle(.orange) }
                if !app.settingsPage.loginError.stringValue.isEmpty { Text(app.settingsPage.loginError.stringValue).foregroundStyle(.red) }
                LabeledContent("登录项管理") { Button("系统设置…") { app.settingsPage.openLoginSettings() }; Button("重新检查") { model.act { app.settingsPage.refresh() } } }
            } header: { Text("启动") } footer: { footerNote("登录启动留在菜单栏。主动打开时显示主窗口；缺少必要权限时进入权限检查页。登录项待批准时，请在“通用 → 登录项与扩展”允许MiPad2Mac。") }
        }
    }
    private var about: some View {
        Group {
            SettingsSection {
                HStack(spacing: 20) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().scaledToFit().frame(width: 88, height: 88)
                    VStack(alignment: .leading, spacing: 5) {
                        Text("MiPad2Mac \(appVersion)").font(.title2.bold())
                        Text("作者：力利欧 @L245T\nPowered by GPT6-Astra")
                    }
                }.padding(.vertical, 8)
                LabeledContent("开源项目") { Button("打开 GitHub") { app.openProject() } }
            } footer: { footerNote("小米平板 DP-in 笔输入适配工具。基于 macOS 27 开发，macOS 26 暂未测试。") }
            SettingsSection {
                SettingsPicker("更新渠道", selection: Binding(get: { app.updateChecker.channel }, set: { value in model.act { app.updateChecker.selectChannel(value) } })) {
                    ForEach(UpdateChannel.allCases, id: \.rawValue) { Text($0.title).tag($0) }
                }.disabled(app.nativeUpdater.busy)
                LabeledContent("软件更新") {
                    Button(app.updateChecker.scheduler.state.active == nil ? "检查更新…" : "正在检查…") { app.checkUpdates() }
                        .disabled(app.nativeUpdater.busy || app.updateChecker.scheduler.state.active != nil)
                }
                Text(app.updateLabel.stringValue).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                NativeUpdateControls(updater: app.nativeUpdater, app: app)
            } header: { Text("版本更新") } footer: {
                footerNote("稳定版仅检查正式发布；Beta渠道也检查预发布。")
            }
            SettingsSection {
                Toggle("自动检查更新", isOn: Binding(get: { app.autoUpdate.state == .on }, set: { value in model.act { app.autoUpdate.state = value ? .on : .off; app.updatePreferenceChanged() } }))
                    .disabled(app.nativeUpdater.busy)
                SettingsPicker("检查周期", selection: Binding(get: { app.updateChecker.interval }, set: { value in model.act { app.updateChecker.selectInterval(value) } })) {
                    ForEach(UpdateInterval.allCases, id: \.rawValue) { Text($0.title).tag($0) }
                }.disabled(app.autoUpdate.state != .on || app.nativeUpdater.busy)
            } header: { Text("自动检查") } footer: {
                footerNote("后台检查只提示新版本，不自动下载或安装。手动检查不受所选周期限制。")
            }
            SettingsSection("赞助") {
                Text("如果这个工具对你有帮助，欢迎自愿赞助。")
                HStack(alignment: .top, spacing: 24) { sponsor("微信", file: "wechat", ext: "png"); sponsor("支付宝", file: "alipay", ext: "jpg") }.frame(maxWidth: .infinity)
            }
        }
    }
    private func sponsor(_ title: String, file: String, ext: String) -> some View {
        VStack {
            Text(title)
            if let url = Bundle.main.url(forResource: file, withExtension: ext, subdirectory: "Sponsor"), let image = NSImage(contentsOf: url) {
                Image(nsImage: image).resizable().scaledToFit().frame(maxWidth: 180, maxHeight: 240)
                Button("查看原图") { NSWorkspace.shared.open(url) }
            }
        }.frame(maxWidth: .infinity)
    }
}

/// One disclosure layout keeps all three steps on the same text column.
private struct HelpDisclosureStyle: DisclosureGroupStyle {
    let summary: String
    var compatibilityAction: (() -> Void)? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Button {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                        configuration.isExpanded.toggle()
                    }
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .rotationEffect(.degrees(configuration.isExpanded ? 90 : 0))
                            .frame(width: 12).foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        configuration.label
                    }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .accessibilityValue(configuration.isExpanded ? "已展开" : "已收起")
                    .accessibilityHint("显示或隐藏详细说明")
                if let action = compatibilityAction {
                    Button("兼容设置…", action: action).fixedSize()
                }
            }
            Text(summary).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 20)
            if configuration.isExpanded {
                configuration.content
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 20).padding(.top, 4)
                    .transition(.opacity)
            }
        }
    }
}

private final class LongPressHelpState: ObservableObject {
    @Published var shown = false
    @Published var section = 0
    @Published var size = NSSize(width: 560, height: 480)
    func prepare(for parent: NSWindow) {
        section = 0
        fit(to: parent)
    }
    func fit(to parent: NSWindow) {
        let content = parent.contentLayoutRect
        let visible = parent.screen?.visibleFrame ?? parent.frame
        let attachmentTop = parent.convertToScreen(content).maxY
        // Reserve space beneath the sheet and within the parent; never resize the parent.
        let height = max(1, min(520, content.height - 32, attachmentTop - visible.minY - 20))
        let width = max(1, min(560, parent.frame.width - 64, visible.width - 40))
        let next = NSSize(width: width, height: height)
        if size != next { size = next }
    }
}

/// AppKit's standard help button retains native sizing, keyboard access and popover styling.
struct ExplanationButton: NSViewRepresentable {
    let text: String
    var label: String = "查看说明"
    func makeNSView(context: Context) -> HelpButton {
        HelpButton(title: label, explanation: text)
    }
    func updateNSView(_ button: HelpButton, context: Context) {
        button.configure(title: label, explanation: text)
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: HelpButton, context: Context) -> CGSize? {
        nsView.intrinsicContentSize
    }
}
