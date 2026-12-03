import AppKit
import SwiftUI
import MiPadCore

enum SettingsDestination: Int, CaseIterable {
    case overview, penInput, touchInput, utilities, applicationModes, permissions, testing, settings, about
    var title: String {
        switch self {
        case .overview: return "设备与显示"
        case .penInput: return "笔输入"
        case .touchInput: return "手指输入"
        case .utilities: return "实用工具"
        case .applicationModes: return "应用输入模式"
        case .permissions: return "权限检查"
        case .testing: return "测试"
        case .settings: return "设置"
        case .about: return "关于"
        }
    }
    var symbol: String {
        switch self {
        case .overview: return "macbook.and.ipad"
        case .penInput: return "pencil"
        case .touchInput: return "hand.tap"
        case .utilities: return "wrench.and.screwdriver"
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
    @Published var selection = SettingsDestination.overview
    @Published var contentTopInset: CGFloat = 0
    let keyboardSliderAnchor = ScreenRectReporter.Box()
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
            String(app.fingerTouchEnabled), String(app.canEnableFingerTouch), String(app.rootTouchHelper.autoInjectEnabled), app.rootTouchHelper.state.summary, String(app.reader.touchSupported),
            String(app.output.touchPreferences.naturalScrolling), String(app.output.touchPreferences.twoFingerZoomEnabled), app.output.touchPreferences.threeFingerMode.rawValue, app.output.touchPreferences.longPressAction.rawValue, String(app.output.touchPreferences.fourFingerPinchEnabled), String(app.output.touchPreferences.palmRejectionEnabled), String(app.output.touchPreferences.penCooldownMilliseconds), String(app.floatingKeyboard.enabled), String(Int((app.floatingKeyboard.scale * 100).rounded())),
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
        select(.overview)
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
                case .overview: overview
                case .penInput: penInput
                case .touchInput: touchInput
                case .utilities: utilities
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
    private var overview: some View {
        Group {
            SettingsSection {
                SettingsPicker("处理方式", selection: Binding(get: { app.automaticControl.requested ? 1 : 0 }, set: { value in model.act { app.controlMode.selectedSegment = value; app.controlModeChanged() } })) {
                    Text("macOS原生处理").tag(0); Text("MiPad2Mac控制").tag(1)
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
                Text("支持小米平板DP-in模式下的触控笔输入，已获取Root权限的设备可额外启用原生多指触控。")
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
            } header: { Text("显示器") } footer: { footerNote("旋转方向默认跟随系统显示设置，手动指定后会持久保存；目标显示器选择仅在本次运行期间生效。分辨率以逻辑像素计。") }
        }
    }

    private var penInput: some View {
        Group {
            SettingsSection {
                Toggle(isOn: Binding(get: { app.output.tabletEnabled }, set: { value in model.act { app.setTabletOutput(value) } })) {
                    Text("压力与倾斜"); settingDescription("向绘画与批注应用输出笔压与倾斜角度。")
                }.accessibilityLabel("压力与倾斜")
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 12) {
                        Text("笔尖模糊触控")
                        Spacer()
                        Text(app.output.buttonPreferences.radius == 0 ? "关闭" : "\(Int(app.output.buttonPreferences.radius))点")
                            .monospacedDigit().foregroundStyle(.secondary)
                        ExplanationButton(text: "点按位于小型按钮或窗口左上角红黄绿控制按钮附近时，自动吸附至设定半径内最近的有效控件（默认6逻辑点，设为0关闭）。\n\n不作用于文本选区、标题栏拖动及绘画画布；控件无法识别或窗口状态变化时维持原始落点。", label: "笔尖模糊触控说明")
                    }
                    SettingsIntegerSlider(value: Binding(get: { app.output.buttonPreferences.radius }, set: { value in
                        model.act { app.output.changeButtonRadius(value) }
                    }), label: "笔尖模糊触控", distanceTicks: true)
                    settingDescription("自动吸附邻近小型按钮与窗口控制按钮，设为0关闭。")
                }
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 12) {
                        Text("双击与三击防抖")
                        Spacer()
                        Text(clickJitterValueLabel).monospacedDigit().foregroundStyle(.secondary)
                        ExplanationButton(text: "放宽连续双击、三击时的落点偏移容差（0–18逻辑点，默认4），提升双击打开与三击选段的识别稳定性。\n\n容差过大可能将相邻的两次单击合并判定为双击。", label: "双击与三击防抖说明")
                    }
                    SettingsIntegerSlider(value: Binding(get: { app.output.clickPreferences.jitterTolerance }, set: { value in
                        model.act { app.output.changeClickTolerance(value) }
                    }), label: "双击与三击防抖")
                    settingDescription("放宽连续点击的位置偏移容差，过大可能合并相邻单击。")
                }
                LabeledContent("虚拟按键") {
                    Text("暂不支持").foregroundStyle(.secondary)
                    ExplanationButton(text: "当前平板固件未通过USB HID向Mac上报捏合、双击或滑动笔杆事件，暂无法映射为快捷键。", label: "虚拟按键说明")
                }
            } header: { Text("触控笔") } footer: { EmptyView() }
            SettingsSection {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("长按右键")
                        HStack(spacing: 12) {
                            Button("排查步骤…") { showLongPressHelp(section: 0) }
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
                        ExplanationButton(text: "长按判定期间允许的笔尖微小位移容差（0–18逻辑点，默认4）。容差越大越不易因轻微抖动中断长按，但进入拖动所需的起始位移也相应增大。", label: "长按防抖说明")
                    }
                    SettingsIntegerSlider(value: Binding(get: { app.output.longPress.jitterFilter.tolerance }, set: { value in
                        model.act { app.output.changeLongPress { $0.jitterFilter = LongPressJitterFilter(tolerance: value) } }
                    })).disabled(!app.output.longPress.enabled)
                    settingDescription("容差越大越不易中断长按，但触发拖动所需的起始位移也相应增大。")
                }
            } header: { Text("长按右键") } footer: { EmptyView() }
        }
    }

    private var touchInput: some View {
        let fingerAvailable = app.canEnableFingerTouch
        let fingerActive = fingerAvailable && app.fingerTouchEnabled
        return Group {
            SettingsSection {
                LabeledContent("通道与Root状态") {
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
                        ExplanationButton(text: "小米平板在DP-in模式下连接Mac时，默认仅开放触控笔通道并隐藏触摸屏描述符。\n\n对已获取Root权限并开启USB调试的设备，可在内存tmpfs中临时放开原生10指+触控笔组合HID，不修改系统分区、不影响PD快充，平板重启后自动还原。未Root设备可继续正常使用触控笔。", label: "Root解锁多指说明")
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Toggle("检测到Root时自动注入", isOn: Binding(
                        get: { app.rootTouchHelper.autoInjectEnabled },
                        set: { value in model.act { app.setFingerTouchAutoInject(value) } }
                    ))
                    settingDescription("设备开启USB调试且具备Root权限时，在内存中自动解锁原生多指HID通道；不写入系统分区，重启自动还原。")
                }
            } header: { Text("Root解锁多指") } footer: {
                footerNote("仅当设备已具备Root权限或已开放原生多指HID通道时，下方「启用手指输入」方可使用。")
            }
            SettingsSection("多指触控") {
                Toggle("启用手指输入", isOn: Binding(
                    get: { fingerActive },
                    set: { value in model.act { app.setFingerTouchEnabled(value) } }
                )).disabled(!fingerAvailable)
                Toggle("自然滚动方向", isOn: Binding(
                    get: { app.output.touchPreferences.naturalScrolling },
                    set: { value in model.act { app.output.changeTouch { $0.naturalScrolling = value } } }
                )).disabled(!fingerActive)
                Toggle("双指捏合缩放", isOn: Binding(
                    get: { app.output.touchPreferences.twoFingerZoomEnabled },
                    set: { value in model.act { app.output.changeTouch { $0.twoFingerZoomEnabled = value } } }
                )).disabled(!fingerActive)
                SettingsPicker("单指长按", selection: Binding(
                    get: { app.output.touchPreferences.longPressAction },
                    set: { value in model.act { app.output.changeTouch { $0.longPressAction = value } } }
                )) {
                    ForEach(FingerLongPressAction.allCases, id: \.self) { action in
                        Text(action.title).tag(action)
                    }
                }.disabled(!fingerActive)
                SettingsPicker("三指手势", selection: Binding(
                    get: { app.output.touchPreferences.threeFingerMode },
                    set: { value in model.act { app.output.changeTouch { $0.threeFingerMode = value } } }
                )) {
                    ForEach(ThreeFingerGestureMode.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }.disabled(!fingerActive)
                Toggle("四指／五指捏合（启动台与显示桌面）", isOn: Binding(
                    get: { app.output.touchPreferences.fourFingerPinchEnabled },
                    set: { value in model.act { app.output.changeTouch { $0.fourFingerPinchEnabled = value } } }
                )).disabled(!fingerActive)
            }
            SettingsSection("笔手防误触") {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle("笔手防误触与边缘过滤", isOn: Binding(
                        get: { app.output.touchPreferences.palmRejectionEnabled },
                        set: { value in model.act { app.output.changeTouch { $0.palmRejectionEnabled = value } } }
                    )).disabled(!fingerActive)
                    settingDescription("触控笔书写或绘画期间自动屏蔽手掌与手指输入，避免中断笔迹；多指操作时自动忽略左右边缘握持触点。")
                }
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 12) {
                        Text("防误触保护时延")
                        Spacer()
                        Text(penCooldownValueLabel).monospacedDigit().foregroundStyle(.secondary)
                        ExplanationButton(text: "触控笔悬停、书写、绘画期间及离屏后的设定时延内（0ms–1.5秒，默认300ms），自动忽略手掌与手指触控，避免笔手冲突。\n\n需要快速切换为手指操作时可调小该值；书写绘画时手掌贴屏较久可适当调大；设为0ms关闭笔手屏蔽。", label: "防误触保护时延说明")
                    }
                    SettingsIntegerSlider(
                        value: Binding(
                            get: { app.output.touchPreferences.penCooldownMilliseconds / 100 },
                            set: { value in model.act { app.output.changeTouch { $0.penCooldownMilliseconds = value * 100 } } }
                        ),
                        label: "防误触保护时延",
                        range: 0...15,
                        customTickLabels: [0: "关闭", 3: "300ms", 6: "600ms", 10: "1.0秒", 15: "1.5秒"],
                        accessibilityFormatter: { index in
                            if index == 0 { return "关闭" }
                            return index < 10 ? "\(index * 100)毫秒" : String(format: "%.1f秒", Double(index) / 10)
                        }
                    ).disabled(!fingerActive || !app.output.touchPreferences.palmRejectionEnabled)
                    settingDescription("触控笔离屏后继续抑制手指输入的保护时长。")
                }
            }
        }
    }

    private var utilities: some View {
        Group {
            SettingsSection {
                HStack(spacing: 12) {
                    Toggle("惯性滚动", isOn: Binding(get: { app.output.momentumEnabled }, set: { value in model.act { app.output.momentumEnabled = value } }))
                    ExplanationButton(text: "在触控笔浏览模式、手指单指浏览及双指滚屏下，快速滑动并离屏后按初速度继续惯性滑行，再次触碰或移动物理鼠标即刻停止。\n\n该设置不影响常规点击、拖拽与绘画输入。", label: "惯性滚动说明")
                }
                settingDescription("适用于触控笔与手指滚动：快速滑动离屏后维持惯性滑行，轻触即停。")
            } header: { Text("滚动体验") } footer: { EmptyView() }
            SettingsSection {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle("输入时自动弹出悬浮触控键盘", isOn: Binding(
                        get: { app.floatingKeyboard.enabled },
                        set: { value in model.act { app.setFloatingKeyboardEnabled(value) } }
                    ))
                    settingDescription("仅在手指或触控笔点击激活文本输入框时显示26键悬浮键盘（物理鼠标点击不触发），支持双击Shift锁定大写、符号页切换、顶部拖动条定位与右下角缩放。")
                }
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 12) {
                        Text("键盘缩放比例")
                        Spacer()
                        Text(keyboardSizeValueLabel).monospacedDigit().foregroundStyle(.secondary)
                        ExplanationButton(text: "调节悬浮触控键盘的界面缩放比例（70%–150%，默认100%）。\n\n拖动滑块时实时显示尺寸预览，释放后自动收起；亦可通过键盘右下角缩放把手直接调整并持久保存。", label: "键盘缩放比例说明")
                    }
                    SettingsContinuousSlider(
                        value: Binding(
                            get: { app.floatingKeyboard.scale },
                            set: { nextScale in
                                model.act {
                                    app.floatingKeyboard.setScale(nextScale, anchorTopLeft: false)
                                }
                            }
                        ),
                        label: "键盘缩放比例",
                        range: FloatingKeyboardController.minScale...FloatingKeyboardController.maxScale,
                        defaultValue: FloatingKeyboardController.defaultScale,
                        minLabel: "70%",
                        defaultLabel: "推荐 100%",
                        maxLabel: "150%",
                        accessibilityFormatter: { scale in "\(Int((scale * 100).rounded()))%" },
                        onEditingChanged: { editing in
                            if editing {
                                if let anchor = model.keyboardSliderAnchor.currentAnchor() {
                                    app.floatingKeyboard.beginSizePreview(sliderRect: anchor.rect, screenFrame: anchor.screenFrame)
                                }
                            } else {
                                app.floatingKeyboard.endSizePreview()
                            }
                        }
                    )
                    .background(ScreenRectReporter(box: model.keyboardSliderAnchor))
                    .disabled(!app.floatingKeyboard.enabled)
                    settingDescription("无极拖动滑块并在上方或下方实时预览尺寸，释放后自动收起；亦可直接拖拽键盘右下角缩放把手调节。")
                }
            } header: { Text("悬浮触控键盘") } footer: {
                footerNote("仅在启用控制且平板产生点击后按需检测输入焦点，面板隐藏时不占用后台定时轮询。")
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
    private var penCooldownValueLabel: String {
        let ms = Int(app.output.touchPreferences.penCooldownMilliseconds.rounded())
        if ms == 0 { return "关闭" }
        if ms == Int(TouchPreferences.defaultPenCooldownMs) { return "300ms（默认）" }
        return ms < 1000 ? "\(ms)ms" : String(format: "%.1f秒", Double(ms) / 1000.0)
    }
    private var keyboardSizeValueLabel: String {
        let percent = Int((app.floatingKeyboard.scale * 100).rounded())
        return percent == 100 ? "100%（推荐）" : "\(percent)%"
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
                    Button("去授权…") { model.act { app.requestPermissions() } }.disabled(app.accessibilityAllowed && app.postAllowed)
                }
                LabeledContent("输入监控") {
                    status(app.inputAllowed ? "已授权" : "未授权", good: app.inputAllowed)
                    Button("去授权…") { model.act { app.requestInputPermission() } }.disabled(app.inputAllowed)
                }
            } header: { Text("所需权限") } footer: { footerNote("两项权限齐全且设备就绪后将自动接管输入。完成授权后请点击「重新检查」；如系统提示重启应用，按提示操作即可。") }
            SettingsSection { HStack { Text("权限状态"); help("在macOS 27中对应「设备控制和数据访问」，早期系统对应「辅助功能」。请在系统设置中分别启用。"); Spacer(); Button("重新检查") { model.act { app.refreshPermissions() } } } }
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
                LabeledContent("输入速率") { Button("测试15秒") { model.act { app.startRateTest() } }.disabled(!app.monitoring || app.rateTestActive) }
                if app.monitoring { Text(app.rateTestLabel.stringValue).font(.callout).foregroundStyle(.secondary) }
            }
            SettingsSection {
                SettingsPicker("采集操作", selection: Binding(get: { app.capturePicker.indexOfSelectedItem }, set: { app.capturePicker.selectItem(at: $0); model.generation += 1 })) {
                    ForEach(Array(app.capturePicker.itemTitles.enumerated()), id: \.offset) { Text($0.element).tag($0.offset) }
                }
                LabeledContent("笔报文诊断") { help("仅采集已打开的笔接口。每次最多30秒、12000条、2MiB；新采集会替换旧数据，导出包含最近一次采集。操作前后建议静置对照。"); Button("采集30秒") { model.act { app.startPenCapture() } }.disabled(!app.monitoring || app.captureActive) }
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
                footerNote("手动选择的设备仅在本次连接生效；确认工作正常后可在「设备与显示」页保存，后续连接自动识别。")
            }
            SettingsSection {
                Toggle(isOn: Binding(get: { app.settingsPage.materialToggle.state == .on }, set: { value in model.act { app.settingsPage.materialToggle.state = value ? .on : .off; app.settingsPage.materialChanged() } })) {
                    Text("透明侧栏"); settingDescription("启用macOS原生侧栏半透明材质。")
                }.accessibilityLabel("透明侧栏")
                SettingsPicker("关闭窗口时", selection: Binding(get: { app.settingsPage.closePicker.indexOfSelectedItem }, set: { value in model.act { app.settingsPage.closePicker.selectItem(at: value); app.settingsPage.closeChanged() } })) {
                    Text("驻留菜单栏").tag(0); Text("保留Dock图标").tag(1); Text("退出应用").tag(2)
                }
            } header: { Text("外观与窗口") } footer: { footerNote("驻留菜单栏时将隐藏Dock图标，输入控制继续在后台运行。") }
            SettingsSection {
                Toggle("登录Mac时自动启动", isOn: Binding(get: { app.settingsPage.loginToggle.state == .on }, set: { value in model.act { app.settingsPage.loginToggle.state = value ? .on : .off; app.settingsPage.loginChanged() } }))
                if !app.settingsPage.loginStatus.isHidden { Text(app.settingsPage.loginStatus.stringValue).foregroundStyle(.orange) }
                if !app.settingsPage.loginError.stringValue.isEmpty { Text(app.settingsPage.loginError.stringValue).foregroundStyle(.red) }
                LabeledContent("登录项管理") { Button("打开系统设置…") { app.settingsPage.openLoginSettings() }; Button("重新检查") { model.act { app.settingsPage.refresh() } } }
            } header: { Text("启动") } footer: { footerNote("登录自启默认静默驻留菜单栏，不主动弹出主窗口。若状态显示待批准，请在「通用 → 登录项与扩展」中允许MiPad2Mac。") }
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
                        Text("Coding致谢：ChatGPT、Gemini")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }.padding(.vertical, 8)
                LabeledContent("开源项目") { Button("打开GitHub") { app.openProject() } }
            } footer: { footerNote("小米平板DP-in触控笔与多指触控适配工具。基于macOS 27开发，macOS 26暂未测试。") }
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
                Text("如本工具对你有所帮助，欢迎自愿赞助支持。")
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
