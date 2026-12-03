import AppKit
import ApplicationServices
import MiPadCore
import UniformTypeIdentifiers

final class PointerOutput {
    // Experimental event-stream identity only; this does not register an OS tablet driver.
    // Keep IDs consistent between proximity and pointer events; never impersonate Wacom.
    let tabletID: Int64 = 0x4d49
    var tabletEnabled = false
    private var inProximity = false
    private var currentSample: Sample?
    var proximityCount = 0
    var didPost: () -> Void = {}
    var longPressDiagnostic: (String) -> Void = { _ in }
    var floatingKeyboardWindowID: () -> CGWindowID? = { nil }
    var testCanvasWindowID: () -> CGWindowID? = { nil }
    var onTabletTap: (CGPoint) -> Void = { _ in }
    private var gesture = LongPressGesture()
    let longPress: LongPressPreferences
    let navigation: PenNavigationPreferences
    let applicationProfiles: PenApplicationPreferences
    let clickPreferences: ClickPreferences
    let buttonPreferences: ButtonTargetTolerancePreferences
    let touchPreferences: TouchPreferences
    private let buttonResolver = ButtonTargetResolver()
    private var buttonTarget: ButtonTargetResolver.Target?
    private struct ButtonIdentity {
        let element: AXUIElement
        let windowID: CGWindowID
        func matches(_ other: Self) -> Bool { windowID == other.windowID && CFEqual(element, other.element) }
    }
    private var contactButtonIdentity: ButtonIdentity?
    private var previousClickButton: ButtonIdentity?
    private var activeClickButton: ButtonIdentity?
    private var lastExternalApplication: NSRunningApplication?
    var selectedProfileID: String?
    private var selectedProfileName: String?
    private var contactMode = PenNavigationMode.pointer
    var scrollEventCount = 0
    var scrollGestureCount = 0
    private var postedScrollAnchor: CGPoint?
    private var fallbackContact = false
    private var fallbackWindow: ScrollWindow?
    private var nextWindowValidation: TimeInterval = 0
    private let diagnosticOwnWindow: Bool
    private let diagnosticHitUnavailable: () -> Bool
    private let diagnosticWindowUnavailable: () -> Bool
    let momentumPreferences: ScrollMomentumPreferences
    private var momentum = PenScrollMomentum()
    private var momentumTimer: Timer?
    private var scrollWindow: ScrollWindow?
    private var momentumWindow: ScrollWindow?
    var momentumActive: Bool { momentum.isCoasting }
    var momentumEnabled: Bool {
        get { momentumPreferences.enabled }
        set { release(); momentumPreferences.enabled = newValue }
    }

    var profileID: String? { (selectedProfileID ?? lastExternalApplication?.bundleIdentifier)?.lowercased() }
    var profileName: String { selectedProfileName ?? lastExternalApplication?.localizedName ?? "请先选择应用" }
    var profileExcluded: Bool { profileMode == .drawing }
    var profileMode: PenApplicationMode { applicationProfiles.mode(for: profileID) }
    var defaultApplicationMode: PenApplicationMode { applicationProfiles.defaultApplicationMode }
    func setDefaultApplicationMode(_ mode: PenApplicationMode) {
        guard mode != defaultApplicationMode else { return }
        release()
        applicationProfiles.defaultApplicationMode = mode
        longPressDiagnostic("默认笔输入模式：\(mode.title)；已结束当前接触，抬笔后生效")
    }
    /// The list includes the visible compatibility family, never the foreground app automatically.
    var configuredProfiles: [PenApplicationProfile] { applicationProfiles.configuredApplications }
    var profileApplications: [String: String] {
        var apps = applicationProfiles.applications
        if let id = profileID { apps[id] = profileName }
        return apps
    }
    func selectProfile(_ id: String) {
        let name = profileApplications[id] ?? id
        selectedProfileID = id
        selectedProfileName = name
    }
    func changeNavigation(_ mode: PenApplicationMode) {
        guard let id = profileID else { return }
        setApplicationProfileMode(mode, for: id, name: profileName)
    }
    @discardableResult func addApplicationProfile(bundleID: String, name: String) -> Bool {
        guard !bundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        release()
        return applicationProfiles.add(for: bundleID, name: name) != nil
    }
    /// A list row passes its own ID; it must not change the current-app/HID-menu selection.
    func setApplicationProfileMode(_ mode: PenApplicationMode, for bundleID: String, name: String) {
        guard !bundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        release()
        applicationProfiles.set(mode, for: bundleID, name: name)
        longPressDiagnostic("应用例外模式：\(name) → \(mode.title)；已结束当前接触")
    }
    func removeApplicationProfile(bundleID: String) {
        let id = bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !id.isEmpty else { return }
        release()
        applicationProfiles.remove(for: id)
        if selectedProfileID?.lowercased() == id {
            selectedProfileID = nil; selectedProfileName = nil
        }
        longPressDiagnostic("已移除应用例外：\(id)；回到默认\(defaultApplicationMode.title)，已结束当前接触")
    }
    func chooseNavigationApplication() {
        release()
        let panel = NSOpenPanel()
        panel.title = "选择应用笔设置"
        panel.allowedContentTypes = [.applicationBundle]
        panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        guard panel.runModal() == .OK, let url = panel.url,
              let bundle = Bundle(url: url), let id = bundle.bundleIdentifier else { return }
        selectedProfileID = id
        selectedProfileName = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? url.deletingPathExtension().lastPathComponent
        addApplicationProfile(bundleID: id, name: profileName)
    }
    private var longPressTimer: Timer?
    private var touchEngine = TouchGestureEngine()
    private var touchPalmGuard = TouchPalmGuard()
    private var touchLiftStabilizer = TouchLiftStabilizer()
    private var touchMomentum = TouchScrollMomentum()
    private var touchMomentumTimer: Timer?
    private var touchLongPressTimer: Timer?
    private var postedTouchScrollAnchor: CGPoint?
    private var postingTouchEvent = false
    private var activeSingleFingerID: UInt8?
    private var lastSingleFingerNorm: (x: Double, y: Double)?
    private var multiFingerTouchActive = false
    private var touchBrakeTapSuppressed = false
    private var touchBrakeOrigin: (id: UInt8, x: Double, y: Double, point: CGPoint)?
    private var fingerRangeSelecting = false
    private var singleFingerMomentumInverted = false
    private var lastTwoFingerAnchor: CGPoint?
    private var momentumAnchorCursor: CGPoint?
    private var contactStartedOnFloatingKeyboard = false
    private let observeApplications: Bool
    var controlActive = false
    private var applicationObserver: NSObjectProtocol?
    private var compatibilityContact = false
    private var candidateTarget: pid_t?
    private var candidateFrontmost: pid_t?
    private var contactSample: Sample?
    private var deferredContact = false
    private var pressLocation = CGPoint.zero
    private var postedLeft = false
    private var postedRight = false
    private var clicks = ClickSequence()
    private var contactStarted: TimeInterval = 0
    private var contactClickTolerance = 0.0
    var rightClickCount = 0
    var rightEventCount = 0

    init(defaults: UserDefaults = .standard, observeApplications: Bool = true,
         diagnosticOwnWindow: Bool = false,
         diagnosticHitUnavailable: @escaping () -> Bool = { false },
         diagnosticWindowUnavailable: @escaping () -> Bool = { false }) {
        self.observeApplications = observeApplications
        // Only the explicit, isolated local-event diagnostic can scroll its own receiver window.
        self.diagnosticOwnWindow = diagnosticOwnWindow && !observeApplications
        self.diagnosticHitUnavailable = diagnosticOwnWindow && !observeApplications ? diagnosticHitUnavailable : { false }
        self.diagnosticWindowUnavailable = diagnosticOwnWindow && !observeApplications ? diagnosticWindowUnavailable : { false }
        momentumPreferences = ScrollMomentumPreferences(defaults: defaults)
        longPress = LongPressPreferences(defaults: defaults)
        navigation = PenNavigationPreferences(defaults: defaults)
        applicationProfiles = PenApplicationPreferences(defaults: defaults)
        clickPreferences = ClickPreferences(defaults: defaults)
        buttonPreferences = ButtonTargetTolerancePreferences(defaults: defaults)
        touchPreferences = TouchPreferences(defaults: defaults)
        guard observeApplications else { return }
        if let app = NSWorkspace.shared.frontmostApplication, app.bundleIdentifier != Bundle.main.bundleIdentifier {
            lastExternalApplication = app
        }
        applicationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            guard let self, let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            if app.bundleIdentifier != Bundle.main.bundleIdentifier {
                self.lastExternalApplication = app
                self.selectedProfileID = nil; self.selectedProfileName = nil
            }
            guard self.controlActive else { return }
            // An immediate click may activate its own target. Other activation cancels the contact.
            if app.processIdentifier == self.candidateTarget {
                self.candidateFrontmost = app.processIdentifier
                if self.gesture.isIdle { self.clicks.reset() }
            } else {
                self.longPressDiagnostic("输入结束：前台应用切换")
                self.release()
            }
        }
    }
    deinit {
        longPressTimer?.invalidate(); touchLongPressTimer?.invalidate(); touchMomentumTimer?.invalidate(); momentumTimer?.invalidate()
        if let applicationObserver { NSWorkspace.shared.notificationCenter.removeObserver(applicationObserver) }
    }
    // AX hit testing identifies the application under the pen, including inactive windows.
    // Browse profiles use a guarded window fallback when region metadata is unavailable.
    private struct PenTarget {
        let app: NSRunningApplication?
        let region: PenHitRegion
        let nodes: [PenHitNode]
        let endReason: String
        let panels: [PenPanelMetadata]
        let windowElement: AXUIElement?
        let buttonElement: AXUIElement?
    }
    /// AppKit mouse-down hit testing skips transparent/ignoresMouseEvents overlays.
    private struct ScrollWindow {
        let id: CGWindowID
        let app: NSRunningApplication
        let bounds: CGRect
        let layer: Int
    }
    private func window(at point: CGPoint) -> ScrollWindow? {
        if diagnosticWindowUnavailable() { return nil }
        guard let top = NSScreen.screens.first?.frame.maxY else { return nil }
        let number = NSWindow.windowNumber(at: NSPoint(x: point.x, y: top - point.y), belowWindowWithWindowNumber: 0)
        guard number > 0, let id = CGWindowID(exactly: number),
              let windows = CGWindowListCopyWindowInfo([.optionIncludingWindow, .excludeDesktopElements], id) as? [[String: Any]],
              let item = windows.first(where: { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == id }),
              let data = item[kCGWindowBounds as String] as? NSDictionary,
              let bounds = CGRect(dictionaryRepresentation: data), bounds.contains(point),
              let pid = (item[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
              let app = NSRunningApplication(processIdentifier: pid), app.bundleIdentifier != nil else { return nil }
        return ScrollWindow(id: id, app: app, bounds: bounds,
                            layer: (item[kCGWindowLayer as String] as? NSNumber)?.intValue ?? -1)
    }
    private func target(at point: CGPoint, deadline suppliedDeadline: TimeInterval? = nil) -> PenTarget? {
        if diagnosticHitUnavailable() { return nil }
        let deadline = suppliedDeadline ?? ProcessInfo.processInfo.systemUptime + 0.1
        var element: AXUIElement?
        let system = AXUIElementCreateSystemWide()
        guard deadline > ProcessInfo.processInfo.systemUptime else { return nil }
        AXUIElementSetMessagingTimeout(system, Float(min(0.05, deadline - ProcessInfo.processInfo.systemUptime)))
        let result = AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &element)
        guard result == .success, let element else {
            longPressDiagnostic("长按目标识别失败：AX \(result.rawValue)")
            return nil
        }
        var pid: pid_t = 0
        let pidResult = AXUIElementGetPid(element, &pid)
        guard pidResult == .success else {
            longPressDiagnostic("长按目标进程识别失败：AX \(pidResult.rawValue)")
            return nil
        }
        let app = NSRunningApplication(processIdentifier: pid)
        if app?.bundleIdentifier == nil { longPressDiagnostic("长按目标没有应用标识：PID \(pid)") }
        var nodes: [PenHitNode] = []
        var panels: [PenPanelMetadata] = []
        var ancestor = element
        var windowElement: AXUIElement?
        var buttonElement: AXUIElement?
        var endReason = "层数上限"
        for _ in 0..<64 {
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else { endReason = "查询超时"; break }
            AXUIElementSetMessagingTimeout(ancestor, Float(min(0.03, remaining)))
            var value: CFTypeRef?
            let roleResult = AXUIElementCopyAttributeValue(ancestor, kAXRoleAttribute as CFString, &value)
            guard roleResult == .success, let role = value as? String else {
                endReason = "角色查询失败(\(roleResult.rawValue))"; break
            }
            var editable: Bool?
            if role == kAXTextAreaRole || role == kAXTextFieldRole {
                let remaining = deadline - ProcessInfo.processInfo.systemUptime
                if remaining > 0 {
                    AXUIElementSetMessagingTimeout(ancestor, Float(min(0.03, remaining)))
                    var settable: DarwinBoolean = false
                    if AXUIElementIsAttributeSettable(ancestor, kAXValueAttribute as CFString, &settable) == .success {
                        editable = settable.boolValue
                    }
                }
            }
            nodes.append(PenHitNode(role: role, valueEditable: editable))
            if role == kAXButtonRole, buttonElement == nil { buttonElement = ancestor }
            if role == kAXWindowRole || role == kAXSheetRole {
                func metadata(_ key: String) -> CFTypeRef? {
                    let left = deadline - ProcessInfo.processInfo.systemUptime
                    guard left > 0 else { return nil }
                    AXUIElementSetMessagingTimeout(ancestor, Float(min(0.03, left)))
                    var value: CFTypeRef?
                    return AXUIElementCopyAttributeValue(ancestor, key as CFString, &value) == .success ? value : nil
                }
                let identifier = metadata(kAXIdentifierAttribute) as? String
                // Query additional metadata only for the two independently observed native panel identifiers.
                if identifier == "open-panel" || identifier == "save-panel" {
                    var owner: pid_t = 0
                    if AXUIElementGetPid(ancestor, &owner) == .success {
                        let subrole = metadata(kAXSubroleAttribute) as? String
                        let modal = metadata(kAXModalAttribute) as? Bool
                        var bounds: CGRect?
                        if let position = metadata(kAXPositionAttribute), let size = metadata(kAXSizeAttribute),
                           CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() {
                            var point = CGPoint.zero, dimensions = CGSize.zero
                            if AXValueGetValue(unsafeBitCast(position, to: AXValue.self), .cgPoint, &point),
                               AXValueGetValue(unsafeBitCast(size, to: AXValue.self), .cgSize, &dimensions) {
                                bounds = CGRect(origin: point, size: dimensions)
                            }
                        }
                        panels.append(PenPanelMetadata(role: role, subrole: subrole, identifier: identifier,
                                                       isModal: modal, bounds: bounds, processID: owner))
                    }
                }
            }
            if role == kAXWindowRole { windowElement = ancestor; endReason = "到达窗口"; break }
            let parentRemaining = deadline - ProcessInfo.processInfo.systemUptime
            guard parentRemaining > 0 else { endReason = "查询超时"; break }
            AXUIElementSetMessagingTimeout(ancestor, Float(min(0.03, parentRemaining)))
            let parentResult = AXUIElementCopyAttributeValue(ancestor, kAXParentAttribute as CFString, &value)
            guard parentResult == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() else {
                endReason = "父级查询结束(\(parentResult.rawValue))"; break
            }
            ancestor = unsafeBitCast(value, to: AXUIElement.self)
        }
        return PenTarget(app: app, region: PenHitRegion.classify(nodes: nodes), nodes: nodes, endReason: endReason,
                         panels: panels, windowElement: windowElement, buttonElement: buttonElement)
    }

    func changeLongPress(_ edit: (LongPressPreferences) -> Void) {
        release(); edit(longPress)
    }
    func changeTouch(_ edit: (TouchPreferences) -> Void) {
        cancelTouch(); edit(touchPreferences)
    }
    func changeClickTolerance(_ value: Double) {
        release(); clickPreferences.jitterTolerance = value
    }
    func changeButtonRadius(_ value: Double) {
        release(); buttonPreferences.radius = value
    }
    func addCompatibilityApplication() {
        release()
        let panel = NSOpenPanel()
        panel.title = "选择使用右键兼容模式的应用"
        panel.allowedContentTypes = [.applicationBundle]
        panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        guard panel.runModal() == .OK, let url = panel.url,
              let bundle = Bundle(url: url), let id = bundle.bundleIdentifier else { return }
        changeLongPress { settings in
            var apps = settings.compatibilityApplications
            apps[id] = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
                ?? url.deletingPathExtension().lastPathComponent
            settings.compatibilityApplications = apps
        }
    }
    func resetConnection() { release(); gesture.reset() }
    private func scheduleLongPress() {
        guard longPressTimer == nil, let deadline = gesture.deadline else { return }
        let timer = Timer(timeInterval: max(0.001, deadline - ProcessInfo.processInfo.systemUptime), repeats: false) { [weak self] _ in
            guard let self else { return }
            self.longPressTimer = nil
            guard self.gesture.hasScheduledClick else { return }
            if self.activeSingleFingerID != nil && self.touchPreferences.longPressAction == .rangeSelect {
                _ = self.gesture.cancelNavigation()
                self.fingerRangeSelecting = true
                self.buttonTarget = nil; self.contactButtonIdentity = nil
                self.postingTouchEvent = true
                defer { self.postingTouchEvent = false }
                self.emit([PointerEvent(action: .down, point: self.pressLocation)])
                self.longPressDiagnostic("单指长按进入范围选中／拖选")
                return
            }
            guard let candidateTarget = self.candidateTarget,
                  (self.fallbackContact
                    ? self.validFallbackWindow(at: self.pressLocation)
                    : self.target(at: self.pressLocation)?.app?.processIdentifier == candidateTarget),
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == self.candidateFrontmost else {
                self.longPressDiagnostic("长按取消：到时目标应用或前台应用已变化/无法识别")
                self.release(); return
            }
            self.emit(self.gesture.fire(now: ProcessInfo.processInfo.systemUptime, compatibility: self.compatibilityContact))
            if self.gesture.hasScheduledClick { self.scheduleLongPress() }
        }
        longPressTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }
    private func emit(_ events: [PointerEvent]) {
        for planned in events {
            if planned.action == .down {
                // Hit assistance changes output coordinates only, never physical click grouping.
                clickCount = clicks.begin(at: pressLocation, now: contactStarted, interval: NSEvent.doubleClickInterval,
                                          extraTolerance: contactClickTolerance)
                activeClickButton = contactButtonIdentity
            }
            if planned.action == .drag { clicks.drag(to: planned.point); activeClickButton = nil }
            if planned.action == .rightDown {
                clicks.reset(); buttonTarget = nil; contactButtonIdentity = nil
                activeClickButton = nil; previousClickButton = nil
            }
            if !send(planned.action, at: planned.point) {
                clicks.reset()
                buttonTarget = nil; contactButtonIdentity = nil; activeClickButton = nil; previousClickButton = nil
                // Release only buttons we actually submitted and suppress this contact after a failed post setup.
                let cancelled = gesture.cancelNavigation()
                emitScroll(cancelled.scroll)
                if postedLeft { _ = send(.up, at: lastPoint) }
                if postedRight { _ = send(.rightUp, at: lastPoint) }
                break
            }
        }
    }
    var lastPoint = CGPoint.zero
    private var lastTabletPoint = CGPoint.zero
    var mapping = Mapping(bounds: .zero)
    var clickCount: Int64 = 1
    var downCount = 0
    var upCount = 0
    var moveCount = 0
    var dragCount = 0
    var lastWarpError: CGError = .success
    let source = CGEventSource(stateID: .privateState)
    func receive(_ sample: Sample, isFinger: Bool = false) {
        let now = ProcessInfo.processInfo.systemUptime
        currentSample = sample
        let contact = sample.touching && sample.inRange && !sample.eraser
        if !isFinger && (contact || sample.inRange) {
            if touchPreferences.palmRejectionEnabled && touchPreferences.penCooldownMilliseconds > 0 {
                touchPalmGuard.cooldownDuration = touchPreferences.penCooldownDuration
                touchPalmGuard.recordPenActivity(now: now)
                if multiFingerTouchActive || activeSingleFingerID != nil || touchMomentum.isCoasting { cancelTouch() }
            }
        }
        if contact && momentum.isCoasting { stopMomentum() }
        if gesture.isIdle && contact && sample.positionValid {
            stopMomentum()
            contactStarted = now
            pressLocation = mapping.point(x: sample.x, y: sample.y)
            buttonTarget = nil; contactButtonIdentity = nil
            let frontmost = NSWorkspace.shared.frontmostApplication
            // Default browse needs region/window lookup even with an empty saved-app list or long press off.
            let targetDeadline = now + 0.1
            let hit = target(at: pressLocation, deadline: targetDeadline)
            let topWindow = window(at: pressLocation)
            let onFloatingKeyboard = topWindow != nil && topWindow?.id == floatingKeyboardWindowID()
            contactStartedOnFloatingKeyboard = onFloatingKeyboard
            let matchingHit = topWindow == nil || hit?.app?.processIdentifier == topWindow?.app.processIdentifier ? hit : nil
            let resolvedApp = topWindow?.app ?? matchingHit?.app
            let targetApp = matchingHit?.app
            let ownWindow = topWindow?.app.processIdentifier == ProcessInfo.processInfo.processIdentifier
            let isTestCanvasWindow = ownWindow && testCanvasWindowID() != nil && topWindow?.id == testCanvasWindowID()
            let allowOwnScroll = diagnosticOwnWindow || (isFinger && !onFloatingKeyboard && !isTestCanvasWindow)
            let ordinaryWindow = topWindow?.layer == 0 && (!ownWindow || allowOwnScroll)
            let filePanel = ordinaryWindow && (hit?.panels.contains {
                PenSystemFilePanel.matches($0, point: pressLocation, windowBounds: topWindow?.bounds,
                                           windowProcessID: topWindow?.app.processIdentifier, windowLayer: topWindow?.layer)
            } ?? false)
            var context = PenApplicationTargetContext.unresolved
            if ordinaryWindow, let id = topWindow?.app.bundleIdentifier {
                context = filePanel ? .systemFilePanel : .ordinaryApplication(bundleID: id)
            }
            let appMode = applicationProfiles.mode(for: context)
            let buttonDeadline = min(targetDeadline, ProcessInfo.processInfo.systemUptime + 0.02)
            // Native window controls apply across app modes, including our own chrome.
            // Keep body controls and drawing canvases on their existing paths.
            if !onFloatingKeyboard, buttonPreferences.radius > 0, topWindow?.layer == 0,
               let matchingHit, let topWindow, let axWindow = matchingHit.windowElement,
               matchingHit.app?.processIdentifier == topWindow.app.processIdentifier,
               matchingHit.buttonElement == nil,
               ButtonTargetGeometry.permitsWindowButtonMiss(roles: matchingHit.nodes.map { $0.role }) {
                buttonTarget = buttonResolver.resolveWindowButton(point: pressLocation, radius: buttonPreferences.radius,
                    window: axWindow, windowID: topWindow.id, processID: topWindow.app.processIdentifier,
                    windowBounds: topWindow.bounds, deadline: buttonDeadline)
                if let buttonTarget {
                    contactButtonIdentity = ButtonIdentity(element: buttonTarget.element, windowID: topWindow.id)
                    longPressDiagnostic("笔尖模糊触控：已找到原生窗口按钮，等待短点按完成后核对")
                }
            }
            if !onFloatingKeyboard, appMode != .drawing, ordinaryWindow, buttonPreferences.radius > 0,
               let matchingHit, let topWindow, let axWindow = matchingHit.windowElement,
               matchingHit.app?.processIdentifier == topWindow.app.processIdentifier {
                if let button = matchingHit.buttonElement {
                    contactButtonIdentity = ButtonIdentity(element: button, windowID: topWindow.id)
                } else if buttonTarget == nil && ButtonTargetGeometry.permitsMiss(roles: matchingHit.nodes.map { $0.role }) {
                    buttonTarget = buttonResolver.resolve(point: pressLocation, radius: buttonPreferences.radius,
                        window: axWindow, windowID: topWindow.id, processID: topWindow.app.processIdentifier,
                        windowBounds: topWindow.bounds, deadline: buttonDeadline)
                    if let buttonTarget {
                        contactButtonIdentity = ButtonIdentity(element: buttonTarget.element, windowID: topWindow.id)
                        longPressDiagnostic("笔尖模糊触控：已找到近按钮，等待短点按完成后核对")
                    }
                }
            }
            // Adjacent controls cannot become a double click just because snapped coordinates are close.
            if previousClickButton != nil || contactButtonIdentity != nil {
                if !(previousClickButton.flatMap { previous in contactButtonIdentity.map { previous.matches($0) } } ?? false) {
                    clicks.reset(); previousClickButton = nil
                }
            }
            if filePanel { longPressDiagnostic("系统文件窗格采用默认\(appMode.title)；应用绘画例外不作用于此窗格") }
            let effectiveRegion: PenHitRegion = {
                guard let matchingHit else { return .unknown }
                return isFinger ? PenHitRegion.classifyForFinger(nodes: matchingHit.nodes) : matchingHit.region
            }()
            let unknown = matchingHit == nil || effectiveRegion == .unknown
            contactMode = PenBrowseRouting.mode(applicationMode: appMode, region: effectiveRegion,
                point: pressLocation, windowBounds: topWindow?.bounds, windowLayer: topWindow?.layer,
                ownWindow: ownWindow, allowOwnWindow: allowOwnScroll)
            if buttonTarget?.windowButtonAttribute != nil { contactMode = .pointer }
            fallbackContact = contactMode == .browse && unknown
            fallbackWindow = fallbackContact ? topWindow : nil
            nextWindowValidation = 0
            if fallbackContact { longPressDiagnostic("未知区域持续浏览：\(resolvedApp?.bundleIdentifier ?? "未知")；窗口顶部保留拖动") }
            contactClickTolerance = appMode == .drawing ? 0 : clickPreferences.jitterTolerance
            candidateTarget = fallbackContact ? topWindow?.app.processIdentifier : targetApp?.processIdentifier
            candidateFrontmost = frontmost?.processIdentifier
            // Second/third held taps retain selection, including unknown custom content.
            let multiTapSelection = contactMode == .browse && buttonTarget == nil
                && clicks.nextCount(at: pressLocation, now: contactStarted, interval: NSEvent.doubleClickInterval,
                                   extraTolerance: contactClickTolerance) > 1
            if multiTapSelection { contactMode = .pointer }
            scrollWindow = contactMode == .browse ? topWindow : nil
            if appMode == .browse {
                let path = hit?.nodes.map { node in
                    node.role + (node.valueEditable.map { $0 ? "[可编辑]" : "[只读]" } ?? "")
                }.joined(separator: " → ") ?? "无区域信息"
                longPressDiagnostic("浏览区域判定：\(targetApp?.bundleIdentifier ?? "未知")；\(path)；\(hit?.endReason ?? "目标查询失败")；区域\(String(describing: effectiveRegion)) → \(contactMode.title)")
            }
            let allowLongPress = longPress.enabled || (isFinger && touchPreferences.longPressAction == .rangeSelect)
            deferredContact = !onFloatingKeyboard && allowLongPress && appMode != .drawing && effectiveRegion != .chrome && (!unknown || fallbackContact) && (targetApp != nil || fallbackContact) && !multiTapSelection
            if onFloatingKeyboard { contactMode = .pointer }
            if buttonTarget?.windowButtonAttribute != nil { deferredContact = false }
            if multiTapSelection { longPressDiagnostic("连续点按：本次接触保持文字选择，不滚动、不触发长按右键") }
            compatibilityContact = deferredContact && longPress.compatibilityEnabled
                && (resolvedApp?.bundleIdentifier.map { id in
                    longPress.compatibilityApplications.keys.contains { $0.caseInsensitiveCompare(id) == .orderedSame }
                } ?? false)
            if longPress.enabled {
                longPressDiagnostic("长按判定：目标 \(targetApp?.bundleIdentifier ?? "未知")，前台 \(frontmost?.bundleIdentifier ?? "未知")，\(deferredContact ? "开始计时" : "即时左键（排除或目标未识别）")")
            }
        }
        if !contact && gesture.isIdle {
            let id = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
            contactMode = applicationProfiles.mode(for: id) == .browse ? .browse : .pointer
        }
        if contactMode == .browse && inProximity { sendProximity(false, at: lastPoint) }
        if !isFinger && tabletEnabled && contactMode == .pointer && sample.inRange && sample.positionValid && !sample.eraser && !inProximity {
            sendProximity(true, at: mapping.point(x: sample.x, y: sample.y))
        }
        if contact { contactSample = sample }
        // A deferred tap is emitted on lift; retain the last actual contact's tablet fields.
        if !contact && gesture.isPending { currentSample = contactSample }
        let wasPending = gesture.isPending
        let result = gesture.consumeNavigation(sample, mapping: mapping, now: now,
                                     enabled: deferredContact, delay: longPress.delay, drawing: !isFinger && tabletEnabled,
                                     jitterFilter: longPress.jitterFilter, navigation: contactMode,
                                     deferButtonTap: buttonTarget != nil)
        var events = result.pointer
        if result.completedTap, let button = buttonTarget {
            if validButtonWindow(button, at: pressLocation) {
                let shortTap = now >= contactStarted && now - contactStarted < NSEvent.doubleClickInterval
                let sameWindow = validButtonWindow(button, at: button.point)
                let clickPoint = shortTap && sameWindow ? buttonResolver.validatedPoint(button, deadline: ProcessInfo.processInfo.systemUptime + 0.02) : nil
                if let clickPoint, validButtonWindow(button, at: clickPoint) {
                    events = events.map { PointerEvent(action: $0.action, point: clickPoint) }
                    longPressDiagnostic("笔尖模糊触控：按钮核对通过，本次点按采用近按钮位置")
                } else {
                    // Preserve the ordinary tap, but do not carry a rejected assisted target into another click.
                    clicks.reset(); contactButtonIdentity = nil; previousClickButton = nil
                    longPressDiagnostic("笔尖模糊触控：保留原始点按；\(!shortTap ? "长接触" : (!sameWindow ? "辅助位置窗口不同" : buttonResolver.validationFailure))")
                }
            } else {
                events = []; clicks.reset(); contactButtonIdentity = nil; previousClickButton = nil
                longPressDiagnostic("笔尖模糊触控：目标窗口改变，取消点击")
            }
            buttonTarget = nil
        } else if !result.scroll.isEmpty || events.contains(where: { $0.action == .drag || $0.action == .rightDown }) {
            if buttonTarget != nil { clicks.reset(); contactButtonIdentity = nil; previousClickButton = nil }
            buttonTarget = nil
        }
        if wasPending && !gesture.isPending {
            longPressDiagnostic(events.contains { $0.action == .drag }
                ? "长按取消：移动超出抖动过滤范围（\(longPress.jitterFilter.title)，\(longPress.jitterFilter.tolerance) 逻辑点），进入拖动"
                : (!result.scroll.isEmpty ? "长按取消：已进入浏览滚动" : (events.contains { $0.action == .down } ? "长按结束：提前抬笔，转单击" : "长按取消：输入失效或离开范围")))
        }
        if let begin = result.scroll.first(where: { $0.phase == .began }) {
            momentum.start(anchor: begin.anchor, axis: begin.horizontal != 0 ? .horizontal : .vertical, now: contactStarted)
        }
        if contact && gesture.isScrolling && sample.positionValid {
            momentum.record(mapping.point(x: sample.x, y: sample.y), pressure: Double(sample.pressure) / 8191, now: now)
        }
        // Direct scrolling ends before the separate native momentum phase begins.
        let invertFingerScroll = isFinger && !touchPreferences.naturalScrolling
        let scrollEvents = invertFingerScroll
            ? result.scroll.map { PenScrollEvent(anchor: $0.anchor, phase: $0.phase, horizontal: -$0.horizontal, vertical: -$0.vertical) }
            : result.scroll
        emitScroll(scrollEvents)
        emit(events)
        if result.scroll.contains(where: { $0.phase == .ended }), sample.inRange, !sample.eraser {
            singleFingerMomentumInverted = invertFingerScroll
            beginMomentum(now: now)
        }
        if result.scroll.contains(where: { $0.phase == .cancelled }) { stopMomentum() }
        if gesture.hasScheduledClick { scheduleLongPress() }
        else { longPressTimer?.invalidate(); longPressTimer = nil }
        if !contact { contactSample = nil; fallbackContact = false; fallbackWindow = nil; buttonTarget = nil; contactButtonIdentity = nil; contactStartedOnFloatingKeyboard = false }
        if !isFinger && tabletEnabled && (!sample.inRange || !sample.positionValid || sample.eraser) && inProximity {
            sendProximity(false, at: lastPoint)
        }
    }
    func receiveTouch(_ frame: TouchFrame) {
        let now = ProcessInfo.processInfo.systemUptime
        touchPalmGuard.cooldownDuration = touchPreferences.penCooldownDuration
        let active = touchPalmGuard.filter(frame.contacts, now: now, enabled: touchPreferences.palmRejectionEnabled)

        // All fingers lifted (or suppressed by pen cooldown).
        if active.isEmpty {
            if touchBrakeTapSuppressed {
                touchBrakeTapSuppressed = false
                touchBrakeOrigin = nil
                return
            }
            if multiFingerTouchActive {
                let result = touchEngine.consume(TouchFrame(contacts: [], reportedCount: 0), mapping: mapping, now: now, longPressEnabled: longPress.enabled)
                applyTouchResult(result, now: now)
                if result.scroll.contains(where: { $0.phase == .ended }) {
                    beginTouchMomentum(now: now)
                }
                multiFingerTouchActive = false
            } else if activeSingleFingerID != nil {
                let liftCoord = touchLiftStabilizer.stabilizedLift(now: now) ?? lastSingleFingerNorm
                activeSingleFingerID = nil
                lastSingleFingerNorm = nil
                touchLiftStabilizer.reset()
                if fingerRangeSelecting {
                    fingerRangeSelecting = false
                    let endPoint = liftCoord.map { mapping.point(x: $0.x, y: $0.y) } ?? lastPoint
                    postingTouchEvent = true
                    defer { postingTouchEvent = false }
                    emit([PointerEvent(action: .up, point: endPoint)])
                } else if let last = liftCoord {
                    let liftSample = Sample(x: last.x, y: last.y, touching: false, inRange: true,
                                            pressure: 0, tiltX: 0, tiltY: 0, positionValid: true)
                    postingTouchEvent = true
                    receive(liftSample, isFinger: true)
                    postingTouchEvent = false
                }
            }
            return
        }

        // Two or more fingers -> dedicated multi-finger engine (2-finger scroll + inertia, pinch-to-zoom, 2-finger right-click, 3-finger gestures).
        if active.count >= 2 || multiFingerTouchActive {
            touchBrakeTapSuppressed = false
            touchBrakeOrigin = nil
            if activeSingleFingerID != nil {
                activeSingleFingerID = nil
                lastSingleFingerNorm = nil
                touchLiftStabilizer.reset()
                releaseSingleFingerNavigation()
            }
            multiFingerTouchActive = true
            if momentum.isCoasting { stopMomentum() }
            if touchMomentum.isCoasting { stopTouchMomentum() }
            touchEngine.longPressDelay = longPress.delay
            touchEngine.naturalScrolling = touchPreferences.naturalScrolling
            touchEngine.twoFingerZoomEnabled = touchPreferences.twoFingerZoomEnabled
            touchEngine.threeFingerMode = touchPreferences.threeFingerMode
            touchEngine.fourFingerPinchEnabled = touchPreferences.fourFingerPinchEnabled
            if active.count >= 2 {
                var sx = 0.0, sy = 0.0
                for c in active {
                    let p = mapping.point(x: c.x, y: c.y)
                    sx += p.x; sy += p.y
                }
                lastTwoFingerAnchor = CGPoint(x: sx / Double(active.count), y: sy / Double(active.count))
            }

            let filteredFrame = TouchFrame(contacts: active, reportedCount: active.count)
            let result = touchEngine.consume(filteredFrame, mapping: mapping, now: now, longPressEnabled: longPress.enabled)
            if let begin = result.scroll.first(where: { $0.phase == .began }) {
                touchMomentum.start(anchor: begin.anchor, point: touchEngine.activeTwoFingerMidpoint ?? begin.anchor, now: now)
            } else if touchEngine.isTwoFingerScrolling, let mid = touchEngine.activeTwoFingerMidpoint {
                touchMomentum.record(point: mid, now: now, naturalScrolling: touchPreferences.naturalScrolling)
            }
            applyTouchResult(result, now: now)
            if result.scroll.contains(where: { $0.phase == .ended }) {
                beginTouchMomentum(now: now)
            }
            return
        }

        // One-touch brake: touching while coasting stops inertia immediately.
        // Lifting without moving swallows the stray tap; moving >= 4pt seamlessly starts a new scroll just like iOS!
        let contact = active[0]
        if activeSingleFingerID == nil && !touchBrakeTapSuppressed && (momentum.isCoasting || touchMomentum.isCoasting) {
            stopMomentum()
            stopTouchMomentum()
            touchBrakeTapSuppressed = true
            let pt = mapping.point(x: contact.x, y: contact.y)
            touchBrakeOrigin = (contact.id, contact.x, contact.y, pt)
            return
        }
        if touchBrakeTapSuppressed {
            if let origin = touchBrakeOrigin, origin.id == contact.id {
                let pt = mapping.point(x: contact.x, y: contact.y)
                if hypot(pt.x - origin.point.x, pt.y - origin.point.y) >= 4.0 {
                    touchBrakeTapSuppressed = false
                    touchBrakeOrigin = nil
                    // Seed the browse gesture from the brake touch-down point so scrolling starts immediately with zero jump.
                    activeSingleFingerID = origin.id
                    lastSingleFingerNorm = (origin.x, origin.y)
                    touchLiftStabilizer.reset()
                    touchLiftStabilizer.record(x: origin.x, y: origin.y, now: now)
                    let seedSample = Sample(x: origin.x, y: origin.y, touching: true, inRange: true,
                                            pressure: 0, tiltX: 0, tiltY: 0, positionValid: true)
                    postingTouchEvent = true
                    receive(seedSample, isFinger: true)
                    postingTouchEvent = false
                } else {
                    return
                }
            } else {
                return
            }
        }

        // Single finger -> range-selecting drag OR full Browse/Pointer/Fuzzy-Button/Inertia engine.
        if fingerRangeSelecting {
            if let existingID = activeSingleFingerID, existingID == contact.id {
                lastSingleFingerNorm = (contact.x, contact.y)
                touchLiftStabilizer.record(x: contact.x, y: contact.y, now: now)
                let dragPoint = mapping.point(x: contact.x, y: contact.y)
                postingTouchEvent = true
                defer { postingTouchEvent = false }
                emit([PointerEvent(action: .drag, point: dragPoint)])
                return
            } else {
                fingerRangeSelecting = false
                postingTouchEvent = true
                emit([PointerEvent(action: .up, point: lastPoint)])
                postingTouchEvent = false
                touchLiftStabilizer.reset()
            }
        }
        if let existingID = activeSingleFingerID, existingID != contact.id,
           let last = touchLiftStabilizer.stabilizedLift(now: now) ?? lastSingleFingerNorm {
            let liftSample = Sample(x: last.x, y: last.y, touching: false, inRange: true,
                                    pressure: 0, tiltX: 0, tiltY: 0, positionValid: true)
            postingTouchEvent = true
            receive(liftSample, isFinger: true)
            postingTouchEvent = false
            touchLiftStabilizer.reset()
        }
        activeSingleFingerID = contact.id
        lastSingleFingerNorm = (contact.x, contact.y)
        touchLiftStabilizer.record(x: contact.x, y: contact.y, now: now)
        let fingerSample = Sample(x: contact.x, y: contact.y, touching: true, inRange: true,
                                  pressure: 0, tiltX: 0, tiltY: 0, positionValid: true)
        postingTouchEvent = true
        defer { postingTouchEvent = false }
        receive(fingerSample, isFinger: true)
    }

    private func releaseSingleFingerNavigation() {
        longPressTimer?.invalidate(); longPressTimer = nil
        fingerRangeSelecting = false
        let cancelled = gesture.cancelNavigation()
        postingTouchEvent = true
        defer { postingTouchEvent = false }
        emit(cancelled.pointer); emitScroll(cancelled.scroll)
        if let anchor = postedScrollAnchor { _ = sendScroll(PenScrollEvent(anchor: anchor, phase: .cancelled)) }
        if postedLeft { _ = send(.up, at: lastPoint) }
        if postedRight { _ = send(.rightUp, at: lastPoint) }
        contactSample = nil; buttonTarget = nil; contactButtonIdentity = nil
        fallbackContact = false; fallbackWindow = nil; scrollWindow = nil
    }

    func cancelTouch() {
        touchLongPressTimer?.invalidate(); touchLongPressTimer = nil
        stopTouchMomentum()
        let cancelled = touchEngine.cancel()
        applyTouchResult(cancelled, now: ProcessInfo.processInfo.systemUptime)
        if let anchor = postedTouchScrollAnchor {
            _ = sendTouchScroll(PenScrollEvent(anchor: anchor, phase: .cancelled))
        }
        if activeSingleFingerID != nil {
            activeSingleFingerID = nil
            lastSingleFingerNorm = nil
            touchLiftStabilizer.reset()
            releaseSingleFingerNavigation()
        }
        multiFingerTouchActive = false
        touchBrakeTapSuppressed = false
        touchBrakeOrigin = nil
        lastTwoFingerAnchor = nil
        touchPalmGuard.reset()
    }

    private func applyTouchResult(_ result: TouchGestureResult, now: Double) {
        if let fireAt = result.scheduleLongPressAt {
            let interval = max(0.01, fireAt - now)
            if touchLongPressTimer == nil {
                let timer = Timer(timeInterval: interval, repeats: false) { [weak self] _ in
                    guard let self else { return }
                    self.touchLongPressTimer = nil
                    let fired = self.touchEngine.fireLongPress(now: ProcessInfo.processInfo.systemUptime)
                    self.applyTouchResult(fired, now: ProcessInfo.processInfo.systemUptime)
                }
                touchLongPressTimer = timer
                RunLoop.main.add(timer, forMode: .common)
            }
        } else {
            touchLongPressTimer?.invalidate(); touchLongPressTimer = nil
        }

        for event in result.scroll {
            clicks.reset()
            _ = sendTouchScroll(event)
        }

        for action in result.actions {
            clicks.reset()
            performTouchAction(action)
        }

        if !result.pointer.isEmpty {
            postingTouchEvent = true
            defer { postingTouchEvent = false }
            emit(result.pointer)
        }
    }

    private func beginTouchMomentum(now: Double) {
        guard touchMomentum.lift(now: now, enabled: momentumEnabled) else {
            _ = touchMomentum.cancel()
            return
        }
        momentumAnchorCursor = nil
        let timer = Timer(timeInterval: 1.0 / 120.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            if let event = self.touchMomentum.tick(now: ProcessInfo.processInfo.systemUptime) {
                if !self.sendMomentum(event) { self.stopTouchMomentum(notifyTarget: false); return }
            }
            if !self.touchMomentum.isCoasting {
                self.touchMomentumTimer?.invalidate()
                self.touchMomentumTimer = nil
                self.momentumAnchorCursor = nil
            }
        }
        touchMomentumTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func stopTouchMomentum(notifyTarget: Bool = true) {
        touchMomentumTimer?.invalidate(); touchMomentumTimer = nil
        if let end = touchMomentum.cancel(), notifyTarget {
            _ = sendMomentum(end)
        }
        momentumAnchorCursor = nil
    }

    private func performTouchAction(_ action: TouchAction) {
        longPressDiagnostic("手指手势触发：\(action)")
        switch action {
        case .zoomIn:
            focusTabletWindow(activateWindow: true) { [weak self] in
                self?.postKeyShortcut(keyCode: 24, flags: .maskCommand) // Cmd + =
            }
        case .zoomOut:
            focusTabletWindow(activateWindow: true) { [weak self] in
                self?.postKeyShortcut(keyCode: 27, flags: .maskCommand) // Cmd + -
            }
        case .missionControl:
            focusTabletWindow(activateWindow: false) { [weak self] in
                let url = URL(fileURLWithPath: "/System/Applications/Mission Control.app")
                if FileManager.default.fileExists(atPath: url.path) {
                    NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
                } else {
                    self?.postKeyShortcut(keyCode: 126, flags: [.maskControl, .maskSecondaryFn])
                }
            }
        case .appExpose:
            focusTabletWindow(activateWindow: true) { [weak self] in
                self?.postKeyShortcut(keyCode: 125, flags: [.maskControl, .maskNumericPad, .maskSecondaryFn]) // Ctrl + Down
            }
        case .spaceLeft:
            focusTabletWindow(activateWindow: true) { [weak self] in
                self?.postKeyShortcut(keyCode: 123, flags: [.maskControl, .maskNumericPad, .maskSecondaryFn]) // Ctrl + Left
            }
        case .spaceRight:
            focusTabletWindow(activateWindow: true) { [weak self] in
                self?.postKeyShortcut(keyCode: 124, flags: [.maskControl, .maskNumericPad, .maskSecondaryFn]) // Ctrl + Right
            }
        case .fourFingerPinchIn:
            focusTabletWindow(activateWindow: false) {
                // Prefer running LaunchOS if installed and active; otherwise fall back to macOS Apps/Launchpad.
                if let launchOS = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == "app.remixdesign.LaunchOS" }),
                   let url = launchOS.bundleURL {
                    let config = NSWorkspace.OpenConfiguration()
                    config.activates = true
                    NSWorkspace.shared.openApplication(at: url, configuration: config)
                    return
                }
                for path in ["/System/Applications/Apps.app", "/System/Applications/Launchpad.app"] {
                    if FileManager.default.fileExists(atPath: path) {
                        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: NSWorkspace.OpenConfiguration())
                        return
                    }
                }
            }
        case .fourFingerSpreadOut:
            focusTabletWindow(activateWindow: false) { [weak self] in
                self?.postKeyShortcut(keyCode: 103, flags: []) // F11 Show Desktop
            }
        }
    }

    private func focusTabletWindow(activateWindow: Bool, completion: @escaping () -> Void) {
        guard let anchor = lastTwoFingerAnchor else {
            completion()
            return
        }
        _ = CGWarpMouseCursorPosition(anchor)
        guard activateWindow else {
            completion()
            return
        }
        var switchedFocus = false
        if let topWindow = window(at: anchor), topWindow.layer == 0 {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier != topWindow.app.processIdentifier {
                topWindow.app.activate(options: [])
                switchedFocus = true
            }
            if let hit = target(at: anchor, deadline: ProcessInfo.processInfo.systemUptime + 0.05),
               let axWindow = hit.windowElement {
                var isMain: CFTypeRef?
                let alreadyMain = AXUIElementCopyAttributeValue(axWindow, kAXMainAttribute as CFString, &isMain) == .success
                    && (isMain as? Bool) == true
                if !alreadyMain {
                    AXUIElementPerformAction(axWindow, kAXRaiseAction as CFString)
                    AXUIElementSetAttributeValue(axWindow, kAXMainAttribute as CFString, kCFBooleanTrue)
                    switchedFocus = true
                }
            }
        }
        if switchedFocus {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
                completion()
            }
        } else {
            completion()
        }
    }

    private func postKeyShortcut(keyCode: CGKeyCode, flags: CGEventFlags) {
        let isSystemControlArrow = flags.contains(.maskControl) && (123...126).contains(keyCode)
        let shortcutSource: CGEventSource? = isSystemControlArrow ? nil : (CGEventSource(stateID: .combinedSessionState) ?? source)
        guard let down = CGEvent(keyboardEventSource: shortcutSource, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: shortcutSource, virtualKey: keyCode, keyDown: false) else { return }
        if flags.contains(.maskControl), let modDown = CGEvent(keyboardEventSource: shortcutSource, virtualKey: 59, keyDown: true) {
            modDown.type = .flagsChanged
            modDown.flags = .maskControl
            modDown.setIntegerValueField(.eventSourceUserData, value: bridgeEventTag)
            modDown.post(tap: .cghidEventTap)
        }
        down.flags = flags
        up.flags = flags
        down.setIntegerValueField(.eventSourceUserData, value: bridgeEventTag)
        up.setIntegerValueField(.eventSourceUserData, value: bridgeEventTag)
        down.post(tap: .cghidEventTap)
        if isSystemControlArrow {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.015) {
                up.post(tap: .cghidEventTap)
                if let modUp = CGEvent(keyboardEventSource: nil, virtualKey: 59, keyDown: false) {
                    modUp.type = .flagsChanged
                    modUp.flags = []
                    modUp.setIntegerValueField(.eventSourceUserData, value: bridgeEventTag)
                    modUp.post(tap: .cghidEventTap)
                }
            }
        } else {
            up.post(tap: .cghidEventTap)
            if flags.contains(.maskControl), let modUp = CGEvent(keyboardEventSource: shortcutSource, virtualKey: 59, keyDown: false) {
                modUp.type = .flagsChanged
                modUp.flags = []
                modUp.setIntegerValueField(.eventSourceUserData, value: bridgeEventTag)
                modUp.post(tap: .cghidEventTap)
            }
        }
        didPost()
    }

    @discardableResult private func sendTouchScroll(_ planned: PenScrollEvent) -> Bool {
        if planned.phase == .began {
            _ = CGWarpMouseCursorPosition(planned.anchor)
        }
        guard let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2,
                                  wheel1: planned.vertical, wheel2: planned.horizontal, wheel3: 0) else { return false }
        event.location = planned.anchor
        let ending = planned.phase == .ended || planned.phase == .cancelled
        event.setIntegerValueField(.eventSourceUserData, value: bridgeEventTag)
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        let phase: CGScrollPhase
        switch planned.phase {
        case .began: phase = .began
        case .changed: phase = .changed
        case .ended: phase = .ended
        case .cancelled: phase = .cancelled
        }
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase.rawValue))
        event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: 0)
        event.post(tap: .cghidEventTap); didPost()
        postedTouchScrollAnchor = ending ? nil : planned.anchor
        scrollEventCount += 1
        if planned.phase == .began { scrollGestureCount += 1 }
        return true
    }

    func release() {
        cancelTouch()
        stopMomentum()
        longPressTimer?.invalidate(); longPressTimer = nil
        let cancelled = gesture.cancelNavigation()
        emit(cancelled.pointer); emitScroll(cancelled.scroll)
        if let anchor = postedScrollAnchor { _ = sendScroll(PenScrollEvent(anchor: anchor, phase: .cancelled)) }
        if postedLeft { _ = send(.up, at: lastPoint) }
        if postedRight { _ = send(.rightUp, at: lastPoint) }
        if inProximity { sendProximity(false, at: lastPoint) }
        currentSample = nil; contactSample = nil
        clicks.reset()
        buttonTarget = nil; contactButtonIdentity = nil; previousClickButton = nil; activeClickButton = nil
        fallbackContact = false; fallbackWindow = nil; scrollWindow = nil; contactStartedOnFloatingKeyboard = false
    }
    private func emitScroll(_ events: [PenScrollEvent]) {
        for event in events {
            // A scroll sequence is never part of a later multiple-click sequence.
            clicks.reset()
            buttonTarget = nil; contactButtonIdentity = nil; previousClickButton = nil; activeClickButton = nil
            guard sendScroll(event) else {
                let cancelled = gesture.cancelNavigation()
                for end in cancelled.scroll { _ = sendScroll(end) }
                return
            }
        }
    }
    private func validFallbackWindow(at point: CGPoint) -> Bool {
        guard let expected = fallbackWindow, let current = window(at: point) else { return false }
        return current.id == expected.id && current.app.processIdentifier == expected.app.processIdentifier
            && current.layer == 0 && current.bounds == expected.bounds
    }
    private func validButtonWindow(_ expected: ButtonTargetResolver.Target, at point: CGPoint) -> Bool {
        guard let current = window(at: point) else { return false }
        return current.id == expected.windowID && current.app.processIdentifier == expected.processID
            && current.layer == 0 && current.bounds == expected.windowBounds
    }
    @discardableResult private func sendScroll(_ planned: PenScrollEvent) -> Bool {
        // Identified content and unknown content must both stay in the original real window.
        let now = ProcessInfo.processInfo.systemUptime
        if planned.phase != .changed || now >= nextWindowValidation {
            let expected = scrollWindow, current = window(at: planned.anchor)
            guard let expected, let current,
                  current.id == expected.id, current.app.processIdentifier == expected.app.processIdentifier,
                  current.layer == 0, current.bounds == expected.bounds else {
                postedScrollAnchor = nil
                longPressDiagnostic("浏览滚动已取消：目标窗口改变或被遮挡")
                longPressDiagnostic("窗口核对：原ID \(expected?.id.description ?? "无")／\(String(describing: expected?.bounds))；现ID \(current?.id.description ?? "无")／\(String(describing: current?.bounds))")
                return false
            }
            nextWindowValidation = now + 0.05
        }
        if planned.phase == .began {
            _ = CGWarpMouseCursorPosition(planned.anchor)
        }
        guard let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2,
                                 wheel1: planned.vertical, wheel2: planned.horizontal, wheel3: 0) else { return false }
        event.location = planned.anchor
        let ending = planned.phase == .ended || planned.phase == .cancelled
        event.setIntegerValueField(.eventSourceUserData, value: bridgeEventTag)
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        let phase: CGScrollPhase
        switch planned.phase {
        case .began: phase = .began
        case .changed: phase = .changed
        case .ended: phase = .ended
        case .cancelled: phase = .cancelled
        }
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase.rawValue))
        event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: 0)
        event.post(tap: .cghidEventTap); didPost()
        postedScrollAnchor = ending ? nil : planned.anchor
        scrollEventCount += 1
        if planned.phase == .began {
            scrollGestureCount += 1
            longPressDiagnostic("浏览滚动开始：固定内容目标，光标跟随笔尖，纵向优先")
        }
        if ending { longPressDiagnostic("浏览滚动结束：\(planned.phase == .cancelled ? "已取消" : "抬笔")；未补发单击") }
        return true
    }
    private func beginMomentum(now: Double) {
        guard let target = scrollWindow, target.layer == 0,
              momentum.lift(now: now, enabled: momentumEnabled) else { _ = momentum.cancel(); return }
        momentumWindow = target
        momentumAnchorCursor = nil
        guard validMomentumWindow() else { stopMomentum(notifyTarget: false); return }
        longPressDiagnostic("惯性滚动开始：按速度与有限笔压调整，沿原内容位置减速")
        let timer = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] _ in
            guard let self else { return }
            guard self.validMomentumWindow() else {
                self.longPressDiagnostic("惯性滚动停止：目标窗口改变或被遮挡")
                self.stopMomentum(notifyTarget: false); return
            }
            if let event = self.momentum.tick(now: ProcessInfo.processInfo.systemUptime) {
                if !self.sendMomentum(event) { self.stopMomentum(notifyTarget: false); return }
            }
            if !self.momentum.isCoasting {
                self.momentumTimer?.invalidate(); self.momentumTimer = nil; self.momentumWindow = nil
                self.momentumAnchorCursor = nil
            }
        }
        momentumTimer = timer; RunLoop.main.add(timer, forMode: .common)
    }
    private func validMomentumWindow() -> Bool {
        guard let expected = momentumWindow, let current = window(at: pressLocation) else { return false }
        return current.id == expected.id && current.app.processIdentifier == expected.app.processIdentifier
            && current.layer == 0 && current.bounds == expected.bounds
    }
    private func stopMomentum(notifyTarget: Bool = true) {
        momentumTimer?.invalidate(); momentumTimer = nil
        if let end = momentum.cancel(), notifyTarget && validMomentumWindow() { _ = sendMomentum(end) }
        momentumWindow = nil
        momentumAnchorCursor = nil
        singleFingerMomentumInverted = false
    }
    @discardableResult private func sendMomentum(_ planned: PenMomentumEvent, invert: Bool = false) -> Bool {
        // Distinguish real physical mouse/trackpad movement from our own stylus hover (lastPoint)
        // and from WindowServer snapping the cursor to planned.anchor:
        // only abort momentum when the cursor moves away from previous observed, planned.anchor, AND lastPoint.
        if planned.phase == .began {
            momentumAnchorCursor = nil
        } else if planned.phase == .changed, let liveCursor = CGEvent(source: nil)?.location {
            if let lastObserved = momentumAnchorCursor {
                let movedFromPrevious = hypot(liveCursor.x - lastObserved.x, liveCursor.y - lastObserved.y) > 4.0
                let movedFromAnchor = hypot(liveCursor.x - planned.anchor.x, liveCursor.y - planned.anchor.y) > 4.0
                let movedFromOwnPointer = hypot(liveCursor.x - lastPoint.x, liveCursor.y - lastPoint.y) > 4.0
                if movedFromPrevious && movedFromAnchor && movedFromOwnPointer {
                    if let endEvent = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: 0, wheel3: 0) {
                        endEvent.location = planned.anchor
                        endEvent.setIntegerValueField(.eventSourceUserData, value: bridgeEventTag)
                        endEvent.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
                        endEvent.setIntegerValueField(.scrollWheelEventScrollPhase, value: 0)
                        endEvent.setIntegerValueField(.scrollWheelEventMomentumPhase, value: Int64(CGMomentumScrollPhase.end.rawValue))
                        endEvent.post(tap: .cghidEventTap)
                    }
                    return false
                }
            }
            momentumAnchorCursor = liveCursor
        }
        let sign: Int32 = (invert || (momentum.isCoasting && singleFingerMomentumInverted)) ? -1 : 1
        guard let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2,
                                  wheel1: planned.vertical * sign, wheel2: planned.horizontal * sign, wheel3: 0) else { return false }
        event.location = planned.anchor
        let phase: CGMomentumScrollPhase
        switch planned.phase { case .began: phase = .begin; case .changed: phase = .continuous; case .ended: phase = .end }
        event.setIntegerValueField(.eventSourceUserData, value: bridgeEventTag)
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: 0)
        event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: Int64(phase.rawValue))
        event.post(tap: .cghidEventTap); didPost(); scrollEventCount += 1
        // Do NOT call CGWarpMouseCursorPosition at 120Hz during coasting; warping at high frequency
        // suppresses relative trackpad/mouse movement until momentum completes.
        return true
    }
    private func sendProximity(_ entering: Bool, at point: CGPoint) {
        guard let event = CGEvent(source: source) else { return }
        event.type = .tabletProximity; event.location = point
        event.setIntegerValueField(.eventSourceUserData, value: bridgeEventTag)
        event.setIntegerValueField(.tabletProximityEventVendorID, value: 0x2717)
        event.setIntegerValueField(.tabletProximityEventTabletID, value: 0x2d05)
        event.setIntegerValueField(.tabletProximityEventPointerID, value: 1)
        event.setIntegerValueField(.tabletProximityEventDeviceID, value: tabletID)
        event.setIntegerValueField(.tabletProximityEventSystemTabletID, value: tabletID)
        event.setIntegerValueField(.tabletProximityEventPointerType, value: 1)
        // Public IOLLEvent.h masks: deviceID, absXY, tip button, tiltXY, pressure.
        event.setIntegerValueField(.tabletProximityEventCapabilityMask, value: 0x5c7)
        event.setIntegerValueField(.tabletProximityEventEnterProximity, value: entering ? 1 : 0)
        event.post(tap: .cghidEventTap)
        inProximity = entering; proximityCount += 1
    }
    @discardableResult private func send(_ action: PointerAction, at point: CGPoint) -> Bool {
        let type: CGEventType
        switch action {
        case .move: type = .mouseMoved
        case .down: type = .leftMouseDown
        case .drag: type = .leftMouseDragged
        case .up: type = .leftMouseUp
        case .rightDown: type = .rightMouseDown
        case .rightUp: type = .rightMouseUp
        }
        let right = action == .rightDown || action == .rightUp
        guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: right ? .right : .left) else { return false }
        // Position in the global desktop first, including when the cursor starts on another display.
        // Warping does not itself generate a mouse event; the event below supplies that event.
        lastWarpError = CGWarpMouseCursorPosition(point)
        guard lastWarpError == .success || action == .up || action == .rightUp else { return false }
        event.setIntegerValueField(.eventSourceUserData, value: bridgeEventTag)
        if action != .move { event.setIntegerValueField(.mouseEventClickState, value: right ? 1 : clickCount) }
        if tabletEnabled && !postingTouchEvent && contactMode == .pointer && !right {
            event.setIntegerValueField(.mouseEventSubtype, value: Int64(CGEventMouseSubtype.tabletPoint.rawValue))
            event.setIntegerValueField(.tabletEventDeviceID, value: tabletID)
            let contact = action == .down || action == .drag
            let pressure = contact ? Double(contactSample?.pressure ?? currentSample?.pressure ?? 0) / 8191 : 0
            let tilt = mapping.tilt(x: currentSample?.tiltX ?? 0, y: currentSample?.tiltY ?? 0)
            event.setDoubleValueField(.mouseEventPressure, value: pressure)
            event.setDoubleValueField(.tabletEventPointPressure, value: pressure)
            event.setDoubleValueField(.tabletEventTiltX, value: tilt.x)
            event.setDoubleValueField(.tabletEventTiltY, value: tilt.y)
            // Coordinates here are tablet-space units, separate from the desktop cursor position.
            let normalized = Mapping(bounds: CGRect(x: 0, y: 0, width: 32768, height: 32768),
                                     rotation: mapping.rotation, flipX: mapping.flipX, flipY: mapping.flipY)
            let raw = currentSample.map { normalized.point(x: $0.x, y: $0.y) } ?? .zero
            if action != .up {
                lastTabletPoint = raw
            }
            event.setIntegerValueField(.tabletEventPointX, value: Int64(lastTabletPoint.x))
            event.setIntegerValueField(.tabletEventPointY, value: Int64(lastTabletPoint.y))
            // Virtual pen controls remain diagnostic-only, including barrel/eraser bits.
            event.setIntegerValueField(.tabletEventPointButtons, value: contact ? 1 : 0)
        }
        event.post(tap: .cghidEventTap)
        didPost()
        if action == .down { downCount += 1; postedLeft = true }
        if action == .up { upCount += 1; postedLeft = false }
        if right { rightEventCount += 1 }
        if action == .rightDown { postedRight = true }
        if action == .rightUp {
            postedRight = false; rightClickCount += 1; clicks.reset()
            longPressDiagnostic("长按右键已提交：\(candidateTarget.flatMap { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier } ?? "未知")；目标软件响应待验证")
        }
        if action == .move { moveCount += 1 }
        if action == .drag { dragCount += 1 }
        lastPoint = point
        if action == .up {
            let now = ProcessInfo.processInfo.systemUptime
            clicks.end(now: now, interval: NSEvent.doubleClickInterval)
            previousClickButton = now - contactStarted < NSEvent.doubleClickInterval ? activeClickButton : nil
            activeClickButton = nil
            let hitFloatingKeyboard = contactStartedOnFloatingKeyboard
                || (floatingKeyboardWindowID() != nil && window(at: point)?.id == floatingKeyboardWindowID())
            if !hitFloatingKeyboard {
                onTabletTap(point)
            }
        }
        return true
    }
}
