import AppKit
import ApplicationServices
import Carbon
import SwiftUI

/// Non-activating floating panel so tapping keys never steals focus from the target text input.
private final class NonActivatingKeyboardPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

enum KeyboardShiftMode: Equatable {
    case off
    case once
    case locked
}

enum KeyboardLayoutMode: Equatable {
    case alpha
    case numbersSymbols
    case extraSymbols
}

/// Manages a floating 26-key QWERTY touch keyboard on the tablet display:
/// - Only auto-shows when a finger or pen tap on the tablet focuses an editable text input (physical mouse/trackpad clicks never trigger it).
/// - Anti-flicker debounce keeps the panel steady during IME composition.
/// - Positions above or below the first tap location on the tablet display; stays fixed while typing unless dragged via the top handle bar.
/// - Sends real hardware virtual keyCodes via CGEvent so macOS's active IME handles all matching & candidates.
final class FloatingKeyboardController: ObservableObject {
    static let baseWidth: CGFloat = 684
    static let baseHeight: CGFloat = 272
    static let minScale: Double = 0.70
    static let maxScale: Double = 1.50
    static let defaultScale: Double = 1.00

    private let defaults: UserDefaults
    private let enabledKey = "floatingTouchKeyboardEnabled"
    private let scaleKey = "floatingTouchKeyboardScale"
    private var panel: NonActivatingKeyboardPanel?
    private var pollTimer: Timer?
    private var isMonitoring = false
    private var targetBounds: CGRect = .zero
    private var previewSliderRect: NSRect?
    private var previewScreenFrame: NSRect?
    private var prePreviewFrame: NSRect?
    private var prePreviewHasPositioned = false
    private var isPreviewingSize = false
    private var isResizingCorner = false
    private var resizeAnchorTopLeft: CGPoint = .zero

    // Trigger & anti-flicker state
    private var pendingTriggerDeadline: TimeInterval = 0
    private var triggerPoint: CGPoint?
    private var lastKeyPressAt: TimeInterval = 0
    private var consecutiveNonEditablePolls = 0
    private var userDismissedUntilNextTap = false
    private var lastManualDismissAt: TimeInterval = -Double.infinity
    private var hasPositionedForCurrentSession = false
    private var lastShiftTapAt: TimeInterval = 0

    @Published var shiftMode: KeyboardShiftMode = .off
    @Published var layoutMode: KeyboardLayoutMode = .alpha
    @Published var scale: Double = FloatingKeyboardController.defaultScale

    var onScaleChanged: () -> Void = {}

    var enabled: Bool {
        get { defaults.object(forKey: enabledKey) as? Bool ?? true }
        set {
            defaults.set(newValue, forKey: enabledKey)
            if !newValue {
                isPreviewingSize = false
                pendingTriggerDeadline = 0
                hide()
                stopPolling()
            }
        }
    }

    var panelSize: NSSize {
        NSSize(
            width: (Self.baseWidth * scale).rounded(),
            height: (Self.baseHeight * scale).rounded()
        )
    }

    var panelWindowID: CGWindowID? {
        guard let panel, panel.isVisible else { return nil }
        return CGWindowID(panel.windowNumber)
    }

    var isVisible: Bool { panel?.isVisible == true }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let stored = defaults.object(forKey: scaleKey) as? Double, stored.isFinite {
            scale = min(Self.maxScale, max(Self.minScale, stored))
        }
    }

    deinit {
        stop()
    }

    func updateTargetBounds(_ bounds: CGRect) {
        let changed = targetBounds != bounds
        targetBounds = bounds
        if changed && isVisible {
            hasPositionedForCurrentSession = false
            positionPanel(near: triggerPoint)
        }
    }

    func start() {
        isMonitoring = true
        if !enabled {
            stopPolling()
        }
    }

    func stop() {
        isMonitoring = false
        stopPolling()
        pendingTriggerDeadline = 0
        triggerPoint = nil
        hide()
    }

    private func startPollingIfNeeded() {
        guard isMonitoring, enabled, pollTimer == nil else { return }
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            self?.checkFocusState()
        }
        timer.tolerance = 0.06
        pollTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    /// Called ONLY when a finger or pen tap completes on the tablet display outside the keyboard itself.
    func noteTabletInteraction(at point: CGPoint) {
        guard isMonitoring, enabled else { return }
        let now = ProcessInfo.processInfo.systemUptime
        // Ignore stray tap notifications immediately following a manual dismiss click.
        guard now - lastManualDismissAt >= 0.35 else { return }
        pendingTriggerDeadline = now + 0.9
        triggerPoint = point
        userDismissedUntilNextTap = false
        consecutiveNonEditablePolls = 0
        startPollingIfNeeded()

        // Check promptly after the tap so newly focused fields open the keyboard right away.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            self?.checkFocusState(fromTap: true)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { [weak self] in
            self?.checkFocusState(fromTap: true)
        }
    }

    func dismissManually() {
        lastManualDismissAt = ProcessInfo.processInfo.systemUptime
        userDismissedUntilNextTap = true
        pendingTriggerDeadline = 0
        hide()
        stopPolling()
    }

    func hide() {
        shiftMode = .off
        hasPositionedForCurrentSession = false
        consecutiveNonEditablePolls = 0
        panel?.orderOut(nil)
        if ProcessInfo.processInfo.systemUptime > pendingTriggerDeadline {
            stopPolling()
        }
    }

    func show() {
        guard enabled, targetBounds.width > 200, targetBounds.height > 200 else { return }
        // Never reposition/resize an already-visible panel on periodic focus polls.
        if isVisible { return }
        ensurePanel()
        if !hasPositionedForCurrentSession {
            positionPanel(near: triggerPoint)
            hasPositionedForCurrentSession = true
        } else {
            applyPanelSize(anchorTopLeft: false, keepCenteredOnCurrentOrigin: true)
        }
        panel?.orderFrontRegardless()
        if !isPreviewingSize {
            startPollingIfNeeded()
        }
    }

    /// Shows a live size preview directly below or above the settings slider on whichever screen the settings window occupies.
    func beginSizePreview(sliderRect: NSRect, screenFrame: NSRect) {
        guard enabled, screenFrame.width > 200, screenFrame.height > 200 else { return }
        if !isPreviewingSize {
            prePreviewFrame = panel?.frame
            prePreviewHasPositioned = hasPositionedForCurrentSession
        }
        isPreviewingSize = true
        previewSliderRect = sliderRect
        previewScreenFrame = screenFrame
        ensurePanel()
        positionPreviewPanel()
        panel?.orderFrontRegardless()
    }

    /// Dismisses the preview and restores the previous panel coordinates without showing the keyboard.
    func endSizePreview() {
        guard isPreviewingSize else { return }
        isPreviewingSize = false
        previewSliderRect = nil
        previewScreenFrame = nil
        panel?.orderOut(nil)
        hasPositionedForCurrentSession = prePreviewHasPositioned
        if let saved = prePreviewFrame, let panel {
            let size = panelSize
            panel.setFrame(NSRect(origin: saved.origin, size: size), display: false)
        }
        prePreviewFrame = nil
    }

    func setScale(_ newScale: Double, anchorTopLeft: Bool = false) {
        var clamped = min(Self.maxScale, max(Self.minScale, newScale))
        if isPreviewingSize, let screenFrame = previewScreenFrame, screenFrame.width > 200 {
            let maxWidthScale = Double(max(Self.baseWidth * Self.minScale, screenFrame.width - 24) / Self.baseWidth)
            let maxHeightScale = Double(max(Self.baseHeight * Self.minScale, screenFrame.height - 64) / Self.baseHeight)
            clamped = min(clamped, maxWidthScale, maxHeightScale)
        } else if targetBounds.width > 200 {
            let maxWidthScale = Double(max(Self.baseWidth * Self.minScale, targetBounds.width - 32) / Self.baseWidth)
            let maxHeightScale = Double(max(Self.baseHeight * Self.minScale, targetBounds.height - 64) / Self.baseHeight)
            clamped = min(clamped, maxWidthScale, maxHeightScale)
        }
        scale = min(Self.maxScale, max(Self.minScale, clamped))
        defaults.set(scale, forKey: scaleKey)
        if isPreviewingSize {
            positionPreviewPanel()
        } else {
            applyPanelSize(anchorTopLeft: anchorTopLeft, keepCenteredOnCurrentOrigin: !anchorTopLeft)
        }
        onScaleChanged()
    }

    func beginCornerResize() {
        lastKeyPressAt = ProcessInfo.processInfo.systemUptime
        isResizingCorner = true
        if let frame = panel?.frame {
            resizeAnchorTopLeft = CGPoint(x: frame.minX, y: frame.maxY)
        }
    }

    func updateCornerResize(scale nextScale: Double) {
        lastKeyPressAt = ProcessInfo.processInfo.systemUptime
        setScale(nextScale, anchorTopLeft: true)
    }

    func endCornerResize() {
        lastKeyPressAt = ProcessInfo.processInfo.systemUptime
        isResizingCorner = false
        setScale(scale, anchorTopLeft: true)
    }

    private func positionPreviewPanel() {
        guard let panel, let sliderRect = previewSliderRect, let screenFrame = previewScreenFrame else { return }
        let size = panelSize
        let margin: CGFloat = 12
        let gap: CGFloat = 14

        let desiredX = sliderRect.midX - size.width * 0.5
        let x = min(max(screenFrame.minX + margin, desiredX), max(screenFrame.minX + margin, screenFrame.maxX - size.width - margin))

        let belowY = sliderRect.minY - gap - size.height
        let aboveY = sliderRect.maxY + gap
        let y: CGFloat
        if belowY >= screenFrame.minY + margin {
            y = belowY
        } else if aboveY + size.height <= screenFrame.maxY - margin {
            y = aboveY
        } else {
            let spaceBelow = sliderRect.minY - screenFrame.minY
            let spaceAbove = screenFrame.maxY - sliderRect.maxY
            if spaceBelow >= spaceAbove {
                y = screenFrame.minY + margin
            } else {
                y = max(screenFrame.minY + margin, screenFrame.maxY - size.height - margin)
            }
        }
        panel.setFrame(NSRect(origin: NSPoint(x: x.rounded(), y: y.rounded()), size: size), display: true)
    }

    private func applyPanelSize(anchorTopLeft: Bool, keepCenteredOnCurrentOrigin: Bool) {
        guard let panel else { return }
        let newSize = panelSize
        let oldFrame = panel.frame
        let bounds = targetBounds
        let primaryHeight = CGDisplayBounds(CGMainDisplayID()).height
        let cocoaMinY = primaryHeight - bounds.maxY
        let cocoaMaxY = primaryHeight - bounds.minY
        let margin: CGFloat = 8

        var origin = oldFrame.origin
        if anchorTopLeft {
            let topLeft = isResizingCorner ? resizeAnchorTopLeft : CGPoint(x: oldFrame.minX, y: oldFrame.maxY)
            origin.x = topLeft.x
            origin.y = topLeft.y - newSize.height
        } else if keepCenteredOnCurrentOrigin {
            origin.x = oldFrame.midX - newSize.width * 0.5
        }
        if bounds.width > 0 && bounds.height > 0 {
            origin.x = min(max(bounds.minX + margin, origin.x), max(bounds.minX + margin, bounds.maxX - newSize.width - margin))
            origin.y = min(max(cocoaMinY + margin, origin.y), max(cocoaMinY + margin, cocoaMaxY - newSize.height - margin))
        }
        panel.setFrame(NSRect(origin: NSPoint(x: origin.x.rounded(), y: origin.y.rounded()), size: newSize), display: true)
    }

    func movePanel(by delta: CGSize) {
        guard let panel else { return }
        lastKeyPressAt = ProcessInfo.processInfo.systemUptime
        var origin = panel.frame.origin
        origin.x += delta.width
        origin.y -= delta.height
        // Clamp within target display bounds.
        let bounds = targetBounds
        let primaryHeight = CGDisplayBounds(CGMainDisplayID()).height
        let cocoaMinY = primaryHeight - bounds.maxY
        let cocoaMaxY = primaryHeight - bounds.minY
        let size = panel.frame.size
        origin.x = min(max(bounds.minX + 8, origin.x), max(bounds.minX + 8, bounds.maxX - size.width - 8))
        origin.y = min(max(cocoaMinY + 8, origin.y), max(cocoaMinY + 8, cocoaMaxY - size.height - 8))
        panel.setFrameOrigin(origin)
        hasPositionedForCurrentSession = true
    }

    private func ensurePanel() {
        if panel != nil { return }
        let size = panelSize
        let p = NonActivatingKeyboardPanel(
            contentRect: NSRect(x: 0, y: 0, width: size.width, height: size.height),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .floating
        p.isMovableByWindowBackground = false
        p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let hosting = NSHostingView(rootView: FloatingKeyboardView(controller: self))
        hosting.sizingOptions = []
        p.contentView = hosting
        panel = p
    }

    /// Places the panel below the initial tap point (leaving space for IME candidates),
    /// or above it if there isn't enough space below. Never moves again during typing unless dragged via the bar.
    private func positionPanel(near point: CGPoint?) {
        let bounds = targetBounds
        guard let panel, bounds.width > 0, bounds.height > 0 else { return }
        let primaryHeight = CGDisplayBounds(CGMainDisplayID()).height
        let cocoaMinY = primaryHeight - bounds.maxY
        let cocoaMaxY = primaryHeight - bounds.minY
        let size = panelSize
        let margin: CGFloat = 16
        let verticalGap: CGFloat = 46

        let x: CGFloat
        let y: CGFloat
        if let point {
            let desiredX = point.x - size.width * 0.5
            x = min(max(bounds.minX + margin, desiredX), max(bounds.minX + margin, bounds.maxX - size.width - margin))

            let cocoaTapY = primaryHeight - point.y
            let belowY = cocoaTapY - verticalGap - size.height
            let aboveY = cocoaTapY + verticalGap
            if belowY >= cocoaMinY + margin {
                y = belowY
            } else if aboveY + size.height <= cocoaMaxY - margin {
                y = aboveY
            } else {
                y = cocoaMinY + 24
            }
        } else {
            x = bounds.midX - size.width * 0.5
            y = cocoaMinY + 32
        }
        panel.setFrame(NSRect(origin: NSPoint(x: x.rounded(), y: y.rounded()), size: size), display: true)
    }

    private func checkFocusState(fromTap: Bool = false) {
        if isPreviewingSize || isResizingCorner { return }
        guard isMonitoring, enabled, AXIsProcessTrusted(), targetBounds.width > 0 else {
            pendingTriggerDeadline = 0
            hide()
            stopPolling()
            return
        }
        let now = ProcessInfo.processInfo.systemUptime

        // If hidden and there was NO recent finger/pen tap on the tablet, stop polling completely (0 idle wakeups).
        if !isVisible && now > pendingTriggerDeadline {
            stopPolling()
            return
        }

        // During active typing, ignore brief AX focus flickers caused by macOS IME candidate windows.
        if isVisible && !fromTap && (now - lastKeyPressAt) < 1.2 {
            return
        }

        let editable = currentFocusedElementIsEditable()
        if editable {
            consecutiveNonEditablePolls = 0
            if !userDismissedUntilNextTap {
                show()
            }
        } else if isVisible {
            if fromTap {
                // User explicitly tapped a non-editable area on the tablet -> close promptly.
                hide()
            } else {
                // Debounce poll-based hide to prevent IME composition flicker.
                consecutiveNonEditablePolls += 1
                if consecutiveNonEditablePolls >= 3 {
                    hide()
                }
            }
        }
    }

    private func currentFocusedElementIsEditable() -> Bool {
        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, 0.025)
        var focusedRef: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(systemWide, kAXFocusedUIElementAttribute as CFString, &focusedRef)
        guard err == .success, let focusedRef, CFGetTypeID(focusedRef) == AXUIElementGetTypeID() else {
            return false
        }
        let focused = unsafeBitCast(focusedRef, to: AXUIElement.self)
        AXUIElementSetMessagingTimeout(focused, 0.025)
        return isEditableTextElement(focused)
    }

    private func isEditableTextElement(_ element: AXUIElement) -> Bool {
        var roleRef: CFTypeRef?
        let role = (AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &roleRef) == .success)
            ? (roleRef as? String) : nil

        let nonTextRoles: Set<String> = [
            kAXButtonRole, kAXCheckBoxRole, kAXRadioButtonRole, kAXPopUpButtonRole,
            kAXSliderRole, kAXScrollBarRole, kAXMenuItemRole, kAXMenuRole, kAXToolbarRole,
            kAXWindowRole, kAXApplicationRole, kAXImageRole, "AXLink"
        ]
        if let role, nonTextRoles.contains(role) { return false }

        if let role, [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole, "AXSearchField"].contains(role) {
            var enabledRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, kAXEnabledAttribute as CFString, &enabledRef) == .success,
               let isEnabled = enabledRef as? Bool, !isEnabled {
                return false
            }
            return true
        }

        var subroleRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subroleRef) == .success,
           let subrole = subroleRef as? String,
           [kAXSearchFieldSubrole, kAXSecureTextFieldSubrole].contains(subrole) {
            return true
        }

        var editableRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, "AXEditable" as CFString, &editableRef) == .success,
           let editable = editableRef as? Bool, editable {
            return true
        }

        var settable: DarwinBoolean = false
        if AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &settable) == .success, settable.boolValue {
            var rangeRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rangeRef) == .success {
                return true
            }
        }
        return false
    }

    // MARK: - Shift (single tap = once, double tap = Caps Lock) & Key Synthesis

    func tapShift() {
        lastKeyPressAt = ProcessInfo.processInfo.systemUptime
        let now = lastKeyPressAt
        switch shiftMode {
        case .off:
            shiftMode = .once
            lastShiftTapAt = now
        case .once:
            if now - lastShiftTapAt <= 0.38 {
                shiftMode = .locked
            } else {
                shiftMode = .off
            }
            lastShiftTapAt = 0
        case .locked:
            shiftMode = .off
            lastShiftTapAt = 0
        }
    }

    func sendKey(keyCode: CGKeyCode, shifted: Bool = false) {
        lastKeyPressAt = ProcessInfo.processInfo.systemUptime
        consecutiveNonEditablePolls = 0
        let useShift = shifted || (shiftMode != .off && layoutMode == .alpha)
        let flags: CGEventFlags = useShift ? .maskShift : []
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: false) else { return }
        down.flags = flags
        up.flags = flags
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        if shiftMode == .once && !shifted {
            shiftMode = .off
        }
    }

    func switchInputSource() {
        lastKeyPressAt = ProcessInfo.processInfo.systemUptime
        let filter: [CFString: Any] = [
            kTISPropertyInputSourceCategory: kTISCategoryKeyboardInputSource as Any,
            kTISPropertyInputSourceIsSelectCapable: true
        ]
        guard let list = TISCreateInputSourceList(filter as CFDictionary, false)?.takeRetainedValue() as? [TISInputSource],
              list.count >= 2 else {
            guard let down = CGEvent(keyboardEventSource: nil, virtualKey: 49, keyDown: true),
                  let up = CGEvent(keyboardEventSource: nil, virtualKey: 49, keyDown: false) else { return }
            down.flags = .maskControl
            up.flags = .maskControl
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
            return
        }
        let current = TISCopyCurrentKeyboardInputSource().takeRetainedValue()
        let currentID = TISGetInputSourceProperty(current, kTISPropertyInputSourceID)
            .map { Unmanaged<CFString>.fromOpaque($0).takeUnretainedValue() as String }
        let idx = list.firstIndex { source in
            let id = TISGetInputSourceProperty(source, kTISPropertyInputSourceID)
                .map { Unmanaged<CFString>.fromOpaque($0).takeUnretainedValue() as String }
            return id == currentID
        } ?? 0
        let next = list[(idx + 1) % list.count]
        TISSelectInputSource(next)
    }
}

// MARK: - Keyboard Layout & SwiftUI View

private struct KeySpec: Identifiable {
    let id: String
    let label: String
    let keyCode: CGKeyCode
    let shifted: Bool

    init(_ label: String, code: CGKeyCode, shifted: Bool = false) {
        self.id = "\(label)-\(code)-\(shifted)"
        self.label = label
        self.keyCode = code
        self.shifted = shifted
    }
}

private struct FloatingKeyboardView: View {
    @ObservedObject var controller: FloatingKeyboardController

    private static let numberRow: [KeySpec] = [
        KeySpec("1", code: 18), KeySpec("2", code: 19), KeySpec("3", code: 20),
        KeySpec("4", code: 21), KeySpec("5", code: 23), KeySpec("6", code: 22),
        KeySpec("7", code: 26), KeySpec("8", code: 28), KeySpec("9", code: 25),
        KeySpec("0", code: 29)
    ]

    private static let alphaRow1: [KeySpec] = [
        KeySpec("q", code: 12), KeySpec("w", code: 13), KeySpec("e", code: 14),
        KeySpec("r", code: 15), KeySpec("t", code: 17), KeySpec("y", code: 16),
        KeySpec("u", code: 32), KeySpec("i", code: 34), KeySpec("o", code: 31),
        KeySpec("p", code: 35)
    ]
    private static let alphaRow2: [KeySpec] = [
        KeySpec("a", code: 0), KeySpec("s", code: 1), KeySpec("d", code: 2),
        KeySpec("f", code: 3), KeySpec("g", code: 5), KeySpec("h", code: 4),
        KeySpec("j", code: 38), KeySpec("k", code: 40), KeySpec("l", code: 37)
    ]
    private static let alphaRow3: [KeySpec] = [
        KeySpec("z", code: 6), KeySpec("x", code: 7), KeySpec("c", code: 8),
        KeySpec("v", code: 9), KeySpec("b", code: 11), KeySpec("n", code: 45),
        KeySpec("m", code: 46)
    ]

    // Symbol Page 1: common punctuation & brackets
    private static let sym1Row1: [KeySpec] = [
        KeySpec("-", code: 27), KeySpec("/", code: 44), KeySpec(":", code: 41, shifted: true),
        KeySpec(";", code: 41), KeySpec("(", code: 25, shifted: true), KeySpec(")", code: 29, shifted: true),
        KeySpec("$", code: 21, shifted: true), KeySpec("&", code: 26, shifted: true),
        KeySpec("@", code: 19, shifted: true), KeySpec("\"", code: 39, shifted: true)
    ]
    private static let sym1Row2: [KeySpec] = [
        KeySpec("[", code: 33), KeySpec("]", code: 30), KeySpec("{", code: 33, shifted: true),
        KeySpec("}", code: 30, shifted: true), KeySpec("#", code: 20, shifted: true),
        KeySpec("%", code: 23, shifted: true), KeySpec("+", code: 24, shifted: true),
        KeySpec("=", code: 24), KeySpec("_", code: 27, shifted: true)
    ]
    private static let sym1Row3: [KeySpec] = [
        KeySpec("?", code: 44, shifted: true), KeySpec("!", code: 18, shifted: true),
        KeySpec("'", code: 39), KeySpec("、", code: 42), KeySpec("<", code: 43, shifted: true),
        KeySpec(">", code: 47, shifted: true), KeySpec("~", code: 50, shifted: true)
    ]

    // Symbol Page 2: extra math / code / punctuation symbols
    private static let sym2Row1: [KeySpec] = [
        KeySpec("^", code: 22, shifted: true), KeySpec("*", code: 28, shifted: true),
        KeySpec("\\", code: 42), KeySpec("|", code: 42, shifted: true),
        KeySpec("`", code: 50), KeySpec("!", code: 18, shifted: true),
        KeySpec("@", code: 19, shifted: true), KeySpec("#", code: 20, shifted: true),
        KeySpec("$", code: 21, shifted: true), KeySpec("%", code: 23, shifted: true)
    ]
    private static let sym2Row2: [KeySpec] = [
        KeySpec("(", code: 25, shifted: true), KeySpec(")", code: 29, shifted: true),
        KeySpec("<", code: 43, shifted: true), KeySpec(">", code: 47, shifted: true),
        KeySpec("-", code: 27), KeySpec("_", code: 27, shifted: true),
        KeySpec("=", code: 24), KeySpec("+", code: 24, shifted: true), KeySpec("/", code: 44)
    ]
    private static let sym2Row3: [KeySpec] = [
        KeySpec(",", code: 43), KeySpec(".", code: 47), KeySpec(":", code: 41, shifted: true),
        KeySpec(";", code: 41), KeySpec("?", code: 44, shifted: true),
        KeySpec("'", code: 39), KeySpec("\"", code: 39, shifted: true)
    ]

    private var row1Keys: [KeySpec] {
        switch controller.layoutMode {
        case .alpha: return Self.alphaRow1
        case .numbersSymbols: return Self.sym1Row1
        case .extraSymbols: return Self.sym2Row1
        }
    }
    private var row2Keys: [KeySpec] {
        switch controller.layoutMode {
        case .alpha: return Self.alphaRow2
        case .numbersSymbols: return Self.sym1Row2
        case .extraSymbols: return Self.sym2Row2
        }
    }
    private var row3Keys: [KeySpec] {
        switch controller.layoutMode {
        case .alpha: return Self.alphaRow3
        case .numbersSymbols: return Self.sym1Row3
        case .extraSymbols: return Self.sym2Row3
        }
    }

    var body: some View {
        let s = CGFloat(controller.scale)
        VStack(spacing: 6 * s) {
            // Dedicated top drag handle bar (only dragging this bar moves the keyboard)
            HStack(spacing: 8 * s) {
                Spacer()
                Capsule()
                    .fill(Color.secondary.opacity(0.45))
                    .frame(width: 48 * s, height: 5 * s)
                Spacer()
                InstantKeyButton(label: "⌄", width: 34 * s, height: 22 * s, scale: s, isSecondary: true) {
                    controller.dismissManually()
                }
            }
            .frame(height: 22 * s)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { value in
                        controller.movePanel(by: value.translation)
                    }
            )

            // Candidate / number row
            HStack(spacing: 5 * s) {
                ForEach(Self.numberRow) { key in
                    InstantKeyButton(label: key.label, height: 30 * s, scale: s, isSecondary: true) {
                        controller.sendKey(keyCode: key.keyCode)
                    }
                }
            }

            // Row 1
            HStack(spacing: 5 * s) {
                ForEach(row1Keys) { key in
                    let title = (controller.layoutMode == .alpha && controller.shiftMode != .off) ? key.label.uppercased() : key.label
                    InstantKeyButton(label: title, height: 40 * s, scale: s) {
                        controller.sendKey(keyCode: key.keyCode, shifted: key.shifted)
                    }
                }
            }

            // Row 2
            HStack(spacing: 5 * s) {
                Spacer(minLength: 12 * s)
                ForEach(row2Keys) { key in
                    let title = (controller.layoutMode == .alpha && controller.shiftMode != .off) ? key.label.uppercased() : key.label
                    InstantKeyButton(label: title, height: 40 * s, scale: s) {
                        controller.sendKey(keyCode: key.keyCode, shifted: key.shifted)
                    }
                }
                Spacer(minLength: 12 * s)
            }

            // Row 3
            HStack(spacing: 5 * s) {
                if controller.layoutMode == .alpha {
                    InstantKeyButton(
                        label: controller.shiftMode == .locked ? "⇪" : "⇧",
                        width: 68 * s,
                        height: 40 * s,
                        scale: s,
                        isSecondary: controller.shiftMode == .off,
                        isAccent: controller.shiftMode != .off
                    ) {
                        controller.tapShift()
                    }
                } else {
                    InstantKeyButton(
                        label: controller.layoutMode == .numbersSymbols ? "#+=" : "123",
                        width: 68 * s,
                        height: 40 * s,
                        scale: s,
                        isSecondary: true
                    ) {
                        controller.layoutMode = (controller.layoutMode == .numbersSymbols) ? .extraSymbols : .numbersSymbols
                    }
                }
                ForEach(row3Keys) { key in
                    let title = (controller.layoutMode == .alpha && controller.shiftMode != .off) ? key.label.uppercased() : key.label
                    InstantKeyButton(label: title, height: 40 * s, scale: s) {
                        controller.sendKey(keyCode: key.keyCode, shifted: key.shifted)
                    }
                }
                InstantKeyButton(label: "⌫", width: 68 * s, height: 40 * s, scale: s, isSecondary: true, repeatOnHold: true) {
                    controller.sendKey(keyCode: 51) // Delete
                }
            }

            // Row 4 (leave clean breathing room at bottom-right for the corner resize handle)
            HStack(spacing: 5 * s) {
                InstantKeyButton(
                    label: controller.layoutMode == .alpha ? "符号" : "ABC",
                    width: 62 * s,
                    height: 40 * s,
                    scale: s,
                    isSecondary: true
                ) {
                    controller.layoutMode = (controller.layoutMode == .alpha) ? .numbersSymbols : .alpha
                    controller.shiftMode = .off
                }
                InstantKeyButton(label: "中/英", width: 60 * s, height: 40 * s, scale: s, isSecondary: true) {
                    controller.switchInputSource()
                }
                InstantKeyButton(label: "空格", height: 40 * s, scale: s) {
                    controller.sendKey(keyCode: 49) // Space
                }
                InstantKeyButton(label: ",", width: 40 * s, height: 40 * s, scale: s, isSecondary: true) {
                    controller.sendKey(keyCode: 43)
                }
                InstantKeyButton(label: ".", width: 40 * s, height: 40 * s, scale: s, isSecondary: true) {
                    controller.sendKey(keyCode: 47)
                }
                InstantKeyButton(label: "?", width: 40 * s, height: 40 * s, scale: s, isSecondary: true) {
                    controller.sendKey(keyCode: 44, shifted: true)
                }
                InstantKeyButton(label: "回车", width: 70 * s, height: 40 * s, scale: s, isAccent: true) {
                    controller.sendKey(keyCode: 36) // Return
                }
                Spacer(minLength: 10 * s)
            }
        }
        .padding(.horizontal, 10 * s)
        .padding(.top, 7 * s)
        .padding(.bottom, 12 * s)
        .frame(width: controller.panelSize.width, height: controller.panelSize.height)
        .background(
            VisualEffectBackdrop()
                .clipShape(RoundedRectangle(cornerRadius: 16 * s, style: .continuous))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16 * s, style: .continuous)
                .stroke(Color.primary.opacity(0.14), lineWidth: 0.75)
        )
        .overlay(alignment: .bottomTrailing) {
            KeyboardCornerResizeHandle(controller: controller, cornerRadius: 16 * s, scale: s)
        }
    }
}

private final class CornerResizeState: ObservableObject {
    @Published var dragging = false
    var startMouseLocation: CGPoint?
    var startScale: Double = 1.0
}

/// Curved corner grip in the bottom-right rounded corner for intuitive drag-to-resize.
private struct KeyboardCornerResizeHandle: View {
    @ObservedObject var controller: FloatingKeyboardController
    let cornerRadius: CGFloat
    let scale: CGFloat
    @StateObject private var state = CornerResizeState()

    var body: some View {
        let hitSize = max(24, 28 * scale)
        ZStack(alignment: .bottomTrailing) {
            Color.clear
            CornerGripArc(inset: 5.5 * scale, radius: max(8, cornerRadius - 5.5 * scale))
                .stroke(
                    state.dragging ? Color.accentColor : Color.secondary.opacity(0.65),
                    style: StrokeStyle(lineWidth: max(2.2, 2.8 * scale), lineCap: .round)
                )
        }
        .frame(width: hitSize, height: hitSize)
        .contentShape(Rectangle())
        .accessibilityLabel("调整悬浮键盘大小")
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { _ in
                    let current = NSEvent.mouseLocation
                    if state.startMouseLocation == nil {
                        state.startMouseLocation = current
                        state.startScale = controller.scale
                        state.dragging = true
                        controller.beginCornerResize()
                    }
                    guard let start = state.startMouseLocation else { return }
                    let dx = current.x - start.x
                    let dy = start.y - current.y
                    let deltaScaleX = Double(dx / FloatingKeyboardController.baseWidth)
                    let deltaScaleY = Double(dy / FloatingKeyboardController.baseHeight)
                    let deltaScale = abs(deltaScaleX) >= abs(deltaScaleY) ? deltaScaleX : deltaScaleY
                    controller.updateCornerResize(scale: state.startScale + deltaScale)
                }
                .onEnded { _ in
                    state.startMouseLocation = nil
                    state.dragging = false
                    controller.endCornerResize()
                }
        )
    }
}

private struct CornerGripArc: Shape {
    let inset: CGFloat
    let radius: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let r = min(radius, min(rect.width, rect.height) - inset - 2)
        let center = CGPoint(x: rect.maxX - inset - r, y: rect.maxY - inset - r)
        path.addArc(
            center: center,
            radius: r,
            startAngle: .degrees(8),
            endAngle: .degrees(82),
            clockwise: false
        )
        return path
    }
}

private struct VisualEffectBackdrop: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

private final class KeyPressState: ObservableObject {
    @Published var pressed = false
    var repeatTimer: Timer?
    deinit { repeatTimer?.invalidate() }
}

/// Triggers immediately on touch-down (mouseDown) for crisp iPad-like typing latency, with optional hold-to-repeat.
private struct InstantKeyButton: View {
    let label: String
    var width: CGFloat? = nil
    var height: CGFloat = 40
    var scale: CGFloat = 1.0
    var isSecondary: Bool = false
    var isAccent: Bool = false
    var repeatOnHold: Bool = false
    let action: () -> Void

    @StateObject private var state = KeyPressState()

    var body: some View {
        let fontSize = (label.count > 1 ? 13 : 17) * scale
        let cornerRadius = 8 * scale
        Text(label)
            .font(.system(size: fontSize, weight: .medium))
            .foregroundStyle(isAccent ? Color.white : Color.primary)
            .frame(maxWidth: width == nil ? .infinity : width, minHeight: height, maxHeight: height)
            .background(backgroundColor)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
            )
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        if !state.pressed {
                            state.pressed = true
                            action()
                            if repeatOnHold {
                                startRepeat()
                            }
                        }
                    }
                    .onEnded { _ in
                        state.pressed = false
                        stopRepeat()
                    }
            )
    }

    private var backgroundColor: Color {
        if state.pressed { return Color.accentColor.opacity(0.65) }
        if isAccent { return Color.accentColor }
        if isSecondary { return Color(nsColor: .controlBackgroundColor).opacity(0.55) }
        return Color(nsColor: .controlBackgroundColor).opacity(0.92)
    }

    private func startRepeat() {
        stopRepeat()
        let initial = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: false) { _ in
            guard state.pressed else { return }
            state.repeatTimer = Timer.scheduledTimer(withTimeInterval: 0.075, repeats: true) { _ in
                if state.pressed { action() } else { stopRepeat() }
            }
        }
        state.repeatTimer = initial
    }

    private func stopRepeat() {
        state.repeatTimer?.invalidate()
        state.repeatTimer = nil
    }
}
