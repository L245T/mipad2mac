import CoreGraphics
import Foundation

public struct TouchContact: Equatable {
    public let id: UInt8
    public let x: Double
    public let y: Double
    public let touching: Bool
    public let inRange: Bool

    public init(id: UInt8, x: Double, y: Double, touching: Bool, inRange: Bool) {
        self.id = id
        self.x = x
        self.y = y
        self.touching = touching
        self.inRange = inRange
    }
}

public struct TouchFrame: Equatable {
    public let contacts: [TouchContact]
    public let reportedCount: Int

    public init(contacts: [TouchContact], reportedCount: Int) {
        self.contacts = contacts
        self.reportedCount = reportedCount
    }
}

/// Decodes the 62-byte Report ID 1 multi-touch frame from Xiaomi's 914-byte Touch+Pen HID descriptor.
public enum XiaomiTouch {
    public static let reportID: UInt32 = 1
    public static let reportLength = 62
    public static let maxContacts = 10

    public static func decode(_ bytes: [UInt8], reportID: UInt32) -> TouchFrame? {
        guard reportID == Self.reportID, bytes.count == reportLength, bytes[0] == 1 else { return nil }
        let reportedCount = Int(bytes[61])
        guard reportedCount <= maxContacts else { return nil }

        var contacts: [TouchContact] = []
        contacts.reserveCapacity(reportedCount)
        var seenIDs = Set<UInt8>()

        for slot in 0..<maxContacts {
            let base = 1 + slot * 6
            let flags = bytes[base]
            guard flags & 0xfc == 0 else { return nil }
            let contactID = bytes[base + 1]
            let rawX = Int(bytes[base + 2]) | (Int(bytes[base + 3]) << 8)
            let rawY = Int(bytes[base + 4]) | (Int(bytes[base + 5]) << 8)
            guard contactID < maxContacts, rawX <= 32767, rawY <= 32767 else { return nil }
            let touching = (flags & 1) != 0
            let inRange = (flags & 2) != 0
            if touching && seenIDs.insert(contactID).inserted {
                contacts.append(TouchContact(
                    id: contactID,
                    x: Double(rawX) / 32767.0,
                    y: Double(rawY) / 32767.0,
                    touching: touching,
                    inRange: inRange
                ))
            }
        }
        return TouchFrame(contacts: contacts, reportedCount: reportedCount)
    }
}

public enum TouchAction: Equatable {
    case zoomIn
    case zoomOut
    case missionControl
    case appExpose
    case spaceLeft
    case spaceRight
    case fourFingerPinchIn
    case fourFingerSpreadOut
}

public enum FingerLongPressAction: String, CaseIterable, Equatable {
    case rangeSelect
    case rightClick

    public var title: String {
        switch self {
        case .rangeSelect: return "范围选中与拖选（推荐）"
        case .rightClick: return "右键菜单"
        }
    }
}

public enum ThreeFingerGestureMode: String, CaseIterable, Equatable {
    case systemGestures
    case threeFingerDrag
    case off

    public var title: String {
        switch self {
        case .systemGestures: return "系统手势（调度中心与切换桌面）"
        case .threeFingerDrag: return "三指拖移（移动窗口与框选）"
        case .off: return "关闭"
        }
    }
}

public final class TouchPreferences {
    private let defaults: UserDefaults
    private let naturalScrollKey = "fingerTouchNaturalScrolling"
    private let pinchZoomKey = "fingerTouchPinchZoomEnabled"
    private let threeFingerKey = "fingerTouchThreeFingerMode"
    private let fourFingerPinchKey = "fingerTouchFourFingerPinchEnabled"
    private let palmRejectionKey = "fingerTouchPalmRejectionEnabled"
    private let penCooldownMsKey = "fingerTouchPenCooldownMs"
    private let longPressActionKey = "fingerTouchLongPressAction"

    public static let defaultPenCooldownMs: Double = 300
    public static let maxPenCooldownMs: Double = 1500

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var naturalScrolling: Bool {
        get { defaults.object(forKey: naturalScrollKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: naturalScrollKey) }
    }

    public var twoFingerZoomEnabled: Bool {
        get { defaults.object(forKey: pinchZoomKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: pinchZoomKey) }
    }

    public var threeFingerMode: ThreeFingerGestureMode {
        get {
            guard let raw = defaults.string(forKey: threeFingerKey),
                  let mode = ThreeFingerGestureMode(rawValue: raw) else { return .systemGestures }
            return mode
        }
        set { defaults.set(newValue.rawValue, forKey: threeFingerKey) }
    }

    public var palmRejectionEnabled: Bool {
        get { defaults.object(forKey: palmRejectionKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: palmRejectionKey) }
    }

    public var penCooldownMilliseconds: Double {
        get {
            guard let stored = defaults.object(forKey: penCooldownMsKey) as? Double, stored.isFinite else {
                return Self.defaultPenCooldownMs
            }
            return min(Self.maxPenCooldownMs, max(0, (stored / 100).rounded() * 100))
        }
        set {
            let clamped = min(Self.maxPenCooldownMs, max(0, (newValue / 100).rounded() * 100))
            defaults.set(clamped, forKey: penCooldownMsKey)
        }
    }

    public var penCooldownDuration: Double {
        penCooldownMilliseconds / 1000.0
    }

    public var fourFingerPinchEnabled: Bool {
        get { defaults.object(forKey: fourFingerPinchKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: fourFingerPinchKey) }
    }

    public var longPressAction: FingerLongPressAction {
        get {
            guard let raw = defaults.string(forKey: longPressActionKey),
                  let action = FingerLongPressAction(rawValue: raw) else { return .rangeSelect }
            return action
        }
        set { defaults.set(newValue.rawValue, forKey: longPressActionKey) }
    }
}

/// Filters out palm touches during & shortly after pen usage, and rejects stationary side-bezel grip fingers
/// when another finger is actively touching the screen. Never blocks top menu bar or bottom Dock taps.
public struct TouchPalmGuard {
    public var cooldownDuration: Double = 0.30
    public var sideEdgeMargin: Double = 0.018
    public var inwardReleaseThreshold: Double = 0.035

    private var lastPenActivityAt: Double = -Double.infinity
    private var ignoredEdgeContacts: [UInt8: (x: Double, y: Double)] = [:]

    public init() {}

    public mutating func recordPenActivity(now: Double) {
        lastPenActivityAt = max(lastPenActivityAt, now)
    }

    public func isPenCoolingDown(now: Double, enabled: Bool) -> Bool {
        guard enabled else { return false }
        return now >= lastPenActivityAt && (now - lastPenActivityAt) < cooldownDuration
    }

    public mutating func filter(_ contacts: [TouchContact], now: Double, enabled: Bool) -> [TouchContact] {
        guard enabled else {
            ignoredEdgeContacts.removeAll()
            return contacts
        }
        if isPenCoolingDown(now: now, enabled: true) {
            ignoredEdgeContacts.removeAll()
            return []
        }

        let activeIDs = Set(contacts.map(\.id))
        ignoredEdgeContacts = ignoredEdgeContacts.filter { activeIDs.contains($0.key) }

        // Only reject stationary left/right bezel grip when another finger is also on the screen,
        // so intentional single-finger taps near any edge (menu bar, Dock, scrollbars) always work.
        guard contacts.count >= 2 else {
            ignoredEdgeContacts.removeAll()
            return contacts
        }

        var accepted: [TouchContact] = []
        accepted.reserveCapacity(contacts.count)
        for c in contacts {
            if let origin = ignoredEdgeContacts[c.id] {
                let movedInward = !isOnSideEdge(x: c.x)
                    && hypot(c.x - origin.x, c.y - origin.y) >= inwardReleaseThreshold
                if movedInward {
                    ignoredEdgeContacts.removeValue(forKey: c.id)
                    accepted.append(c)
                }
            } else if isOnSideEdge(x: c.x) {
                ignoredEdgeContacts[c.id] = (c.x, c.y)
            } else {
                accepted.append(c)
            }
        }
        return accepted
    }

    public mutating func reset() {
        ignoredEdgeContacts.removeAll()
    }

    private func isOnSideEdge(x: Double) -> Bool {
        x < sideEdgeMargin || x > (1.0 - sideEdgeMargin)
    }
}

/// Stabilizes single-finger lift coordinates by backtracking ~25ms before lift to eliminate pad-roll jitter.
public struct TouchLiftStabilizer {
    private var history: [(time: Double, x: Double, y: Double)] = []
    public var lookback: Double = 0.025
    public var maxWindow: Double = 0.080

    public init() {}

    public mutating func record(x: Double, y: Double, now: Double) {
        history.append((now, x, y))
        let cutoff = now - maxWindow
        while history.count > 2, let first = history.first, first.time < cutoff {
            history.removeFirst()
        }
    }

    public func stabilizedLift(now: Double) -> (x: Double, y: Double)? {
        guard let latest = history.last else { return nil }
        let targetTime = now - lookback
        // Pick the newest sample at or before targetTime; fall back to oldest sample in window.
        if let candidate = history.last(where: { $0.time <= targetTime }) {
            return (candidate.x, candidate.y)
        }
        return (latest.x, latest.y)
    }

    public mutating func reset() {
        history.removeAll()
    }
}

/// Smooth 2D inertial coasting for two-finger touch scrolling.
public struct TouchScrollMomentum {
    public private(set) var isCoasting = false
    private var anchor = CGPoint.zero
    private var lastSamplePoint = CGPoint.zero
    private var lastSampleTime: Double = 0
    private var velocityX: Double = 0
    private var velocityY: Double = 0
    private var lastTickTime: Double = 0
    private var remX: Double = 0
    private var remY: Double = 0
    private var sentBegin = false

    public var minLaunchSpeed: Double = 140.0
    public var maxLaunchSpeed: Double = 3200.0
    public var stopSpeed: Double = 28.0
    public var frictionPerSecond: Double = 4.2

    public init() {}

    public mutating func start(anchor: CGPoint, point: CGPoint, now: Double) {
        isCoasting = false
        self.anchor = anchor
        lastSamplePoint = point
        lastSampleTime = now
        velocityX = 0; velocityY = 0
        remX = 0; remY = 0
        sentBegin = false
    }

    public mutating func record(point: CGPoint, now: Double, naturalScrolling: Bool) {
        let dt = now - lastSampleTime
        guard dt > 0.001, dt < 0.15 else {
            lastSamplePoint = point
            lastSampleTime = now
            return
        }
        let sign = naturalScrolling ? 1.0 : -1.0
        let vx = (point.x - lastSamplePoint.x) * sign / dt
        let vy = (point.y - lastSamplePoint.y) * sign / dt
        let alpha = 0.35
        velocityX = velocityX * (1 - alpha) + vx * alpha
        velocityY = velocityY * (1 - alpha) + vy * alpha
        lastSamplePoint = point
        lastSampleTime = now
    }

    public mutating func lift(now: Double, enabled: Bool) -> Bool {
        guard enabled, now - lastSampleTime < 0.09 else {
            isCoasting = false
            return false
        }
        let speed = hypot(velocityX, velocityY)
        guard speed >= minLaunchSpeed else {
            isCoasting = false
            return false
        }
        if speed > maxLaunchSpeed {
            let scale = maxLaunchSpeed / speed
            velocityX *= scale
            velocityY *= scale
        }
        isCoasting = true
        lastTickTime = now
        remX = 0; remY = 0
        sentBegin = false
        return true
    }

    public mutating func tick(now: Double) -> PenMomentumEvent? {
        guard isCoasting else { return nil }
        let dt = min(0.05, max(0.001, now - lastTickTime))
        lastTickTime = now
        let decay = exp(-frictionPerSecond * dt)
        let avgX = velocityX * (1 + decay) * 0.5
        let avgY = velocityY * (1 + decay) * 0.5
        velocityX *= decay
        velocityY *= decay

        let totalX = avgX * dt + remX
        let totalY = avgY * dt + remY
        let h = Int32(totalX.rounded(.towardZero))
        let v = Int32(totalY.rounded(.towardZero))
        remX = totalX - Double(h)
        remY = totalY - Double(v)

        if hypot(velocityX, velocityY) < stopSpeed {
            isCoasting = false
            return PenMomentumEvent(anchor: anchor, phase: .ended, horizontal: h, vertical: v)
        }
        if !sentBegin {
            sentBegin = true
            return PenMomentumEvent(anchor: anchor, phase: .began, horizontal: h, vertical: v)
        }
        guard h != 0 || v != 0 else { return nil }
        return PenMomentumEvent(anchor: anchor, phase: .changed, horizontal: h, vertical: v)
    }

    public mutating func cancel() -> PenMomentumEvent? {
        guard isCoasting else { return nil }
        isCoasting = false
        guard sentBegin else { return nil }
        sentBegin = false
        return PenMomentumEvent(anchor: anchor, phase: .ended, horizontal: 0, vertical: 0)
    }
}

public struct TouchGestureResult: Equatable {
    public let pointer: [PointerEvent]
    public let scroll: [PenScrollEvent]
    public let actions: [TouchAction]
    public let scheduleLongPressAt: Double?

    public init(
        pointer: [PointerEvent] = [],
        scroll: [PenScrollEvent] = [],
        actions: [TouchAction] = [],
        scheduleLongPressAt: Double? = nil
    ) {
        self.pointer = pointer
        self.scroll = scroll
        self.actions = actions
        self.scheduleLongPressAt = scheduleLongPressAt
    }
}

/// Dedicated multi-touch gesture engine:
/// - 1 finger: tap, drag, stationary long-press right-click (used directly or bridged with Browse engine)
/// - 2 fingers: smooth 2D continuous scroll (with natural scroll option), pinch-to-zoom, quick-tap right-click
/// - 3 fingers: Mission Control (up), App Exposé (down), Space switch (left/right), or optional 3-finger drag
public struct TouchGestureEngine {
    private enum Phase {
        case idle
        case singlePending(id: UInt8, press: CGPoint, last: CGPoint, startedAt: Double)
        case singleDragging(id: UInt8, last: CGPoint)
        case singleRightDone
        case twoFingerPending(anchor: CGPoint, p1Start: CGPoint, p2Start: CGPoint, initialDist: Double, lastMid: CGPoint, startedAt: Double)
        case twoFingerScrolling(anchor: CGPoint, lastMid: CGPoint, remainderX: Double, remainderY: Double, startedAt: Double)
        case twoFingerZooming(lastTriggerDist: Double)
        case threeFingerPending(anchor: CGPoint, lastCentroid: CGPoint)
        case threeFingerDragging(lastCentroid: CGPoint)
        case fourFingerPending(initialRadius: Double)
        case waitAllUp
    }

    private var phase: Phase = .idle
    public var dragThreshold: Double = 6.0
    public var scrollThreshold: Double = 8.0
    public var pinchThreshold: Double = 10.0
    public var pinchStep: Double = 22.0
    public var threeFingerSwipeVerticalThreshold: Double = 32.0
    public var threeFingerSwipeHorizontalThreshold: Double = 36.0
    public var fourFingerPinchThreshold: Double = 26.0
    public var longPressDelay: Double = 0.45
    public var twoFingerTapMaxDuration: Double = 0.30
    public var scrollScale: Double = 1.0
    public var naturalScrolling: Bool = true
    public var twoFingerZoomEnabled: Bool = true
    public var threeFingerMode: ThreeFingerGestureMode = .systemGestures
    public var fourFingerPinchEnabled: Bool = true

    public var isIdle: Bool {
        if case .idle = phase { return true }
        return false
    }

    public var isTwoFingerScrolling: Bool {
        if case .twoFingerScrolling = phase { return true }
        return false
    }

    public var activeTwoFingerScrollAnchor: CGPoint? {
        if case let .twoFingerScrolling(anchor, _, _, _, _) = phase { return anchor }
        return nil
    }

    public var activeTwoFingerMidpoint: CGPoint? {
        if case let .twoFingerScrolling(_, lastMid, _, _, _) = phase { return lastMid }
        return nil
    }

    public init() {}

    public mutating func consume(_ frame: TouchFrame, mapping: Mapping, now: Double, longPressEnabled: Bool = true) -> TouchGestureResult {
        let active = frame.contacts
        if active.isEmpty {
            return handleAllUp(now: now)
        }

        switch phase {
        case .idle:
            if active.count == 1 {
                let pt = mapping.point(x: active[0].x, y: active[0].y)
                phase = .singlePending(id: active[0].id, press: pt, last: pt, startedAt: now)
                return TouchGestureResult(
                    pointer: [PointerEvent(action: .move, point: pt)],
                    scheduleLongPressAt: longPressEnabled ? now + longPressDelay : nil
                )
            } else if active.count == 2 {
                let p1 = mapping.point(x: active[0].x, y: active[0].y)
                let p2 = mapping.point(x: active[1].x, y: active[1].y)
                let mid = CGPoint(x: (p1.x + p2.x) * 0.5, y: (p1.y + p2.y) * 0.5)
                let dist = hypot(p1.x - p2.x, p1.y - p2.y)
                phase = .twoFingerPending(anchor: mid, p1Start: p1, p2Start: p2, initialDist: dist, lastMid: mid, startedAt: now)
                return TouchGestureResult(pointer: [PointerEvent(action: .move, point: mid)])
            } else if active.count == 3 {
                return enterThreeFinger(active, mapping: mapping)
            } else {
                return enterFourFinger(active, mapping: mapping)
            }

        case let .singlePending(id, press, last, startedAt):
            if active.count >= 4 {
                return enterFourFinger(active, mapping: mapping)
            }
            if active.count == 3 {
                return enterThreeFinger(active, mapping: mapping)
            }
            if active.count == 2 {
                let p1 = mapping.point(x: active[0].x, y: active[0].y)
                let p2 = mapping.point(x: active[1].x, y: active[1].y)
                let mid = CGPoint(x: (p1.x + p2.x) * 0.5, y: (p1.y + p2.y) * 0.5)
                let dist = hypot(p1.x - p2.x, p1.y - p2.y)
                phase = .twoFingerPending(anchor: mid, p1Start: p1, p2Start: p2, initialDist: dist, lastMid: mid, startedAt: startedAt)
                return TouchGestureResult(pointer: [PointerEvent(action: .move, point: mid)])
            }
            let c = active[0]
            let pt = mapping.point(x: c.x, y: c.y)
            if c.id != id {
                phase = .singlePending(id: c.id, press: pt, last: pt, startedAt: now)
                return TouchGestureResult(
                    pointer: [PointerEvent(action: .move, point: pt)],
                    scheduleLongPressAt: longPressEnabled ? now + longPressDelay : nil
                )
            }
            if hypot(pt.x - press.x, pt.y - press.y) >= dragThreshold {
                phase = .singleDragging(id: id, last: pt)
                return TouchGestureResult(pointer: [
                    PointerEvent(action: .down, point: press),
                    PointerEvent(action: .drag, point: pt)
                ])
            }
            if longPressEnabled && now - startedAt >= longPressDelay {
                phase = .singleRightDone
                return TouchGestureResult(pointer: [
                    PointerEvent(action: .rightDown, point: press),
                    PointerEvent(action: .rightUp, point: press)
                ])
            }
            phase = .singlePending(id: id, press: press, last: last, startedAt: startedAt)
            return TouchGestureResult(scheduleLongPressAt: longPressEnabled ? startedAt + longPressDelay : nil)

        case let .singleDragging(id, last):
            if let primary = active.first(where: { $0.id == id }) {
                let pt = mapping.point(x: primary.x, y: primary.y)
                phase = .singleDragging(id: id, last: pt)
                return TouchGestureResult(pointer: [PointerEvent(action: .drag, point: pt)])
            }
            phase = .waitAllUp
            return TouchGestureResult(pointer: [PointerEvent(action: .up, point: last)])

        case .singleRightDone, .waitAllUp:
            return TouchGestureResult()

        case let .twoFingerPending(anchor, p1Start, p2Start, initialDist, lastMid, startedAt):
            if active.count >= 4 {
                return enterFourFinger(active, mapping: mapping)
            }
            if active.count == 3 {
                return enterThreeFinger(active, mapping: mapping)
            }
            guard active.count == 2 else {
                return TouchGestureResult()
            }
            let p1 = mapping.point(x: active[0].x, y: active[0].y)
            let p2 = mapping.point(x: active[1].x, y: active[1].y)
            let mid = CGPoint(x: (p1.x + p2.x) * 0.5, y: (p1.y + p2.y) * 0.5)
            let dist = hypot(p1.x - p2.x, p1.y - p2.y)
            let dx = mid.x - anchor.x
            let dy = mid.y - anchor.y
            let translation = hypot(dx, dy)
            let deltaDist = dist - initialDist

            let d1x = p1.x - p1Start.x, d1y = p1.y - p1Start.y
            let d2x = p2.x - p2Start.x, d2y = p2.y - p2Start.y
            let dotProduct = d1x * d2x + d1y * d2y
            let oppositeMotion = dotProduct < 0

            // Pinch-to-zoom takes priority when fingers move apart/together or distance change dominates.
            if twoFingerZoomEnabled && abs(deltaDist) >= pinchThreshold
                && (oppositeMotion || abs(deltaDist) >= translation * 0.8) {
                phase = .twoFingerZooming(lastTriggerDist: dist)
                return TouchGestureResult(actions: [deltaDist > 0 ? .zoomIn : .zoomOut])
            }

            if !oppositeMotion && translation >= scrollThreshold
                && (!twoFingerZoomEnabled || translation > abs(deltaDist) * 1.25) {
                let sign = naturalScrolling ? 1.0 : -1.0
                let sx = dx * scrollScale * sign
                let sy = dy * scrollScale * sign
                let h = Int32(sx.rounded(.towardZero))
                let v = Int32(sy.rounded(.towardZero))
                phase = .twoFingerScrolling(
                    anchor: anchor,
                    lastMid: mid,
                    remainderX: sx - Double(h),
                    remainderY: sy - Double(v),
                    startedAt: now
                )
                return TouchGestureResult(scroll: [
                    PenScrollEvent(anchor: anchor, phase: .began, horizontal: h, vertical: v)
                ])
            }
            phase = .twoFingerPending(anchor: anchor, p1Start: p1Start, p2Start: p2Start, initialDist: initialDist, lastMid: lastMid, startedAt: startedAt)
            return TouchGestureResult()

        case let .twoFingerScrolling(anchor, lastMid, remX, remY, startedAt):
            if active.count >= 4 && (now - startedAt) < 0.25 {
                let promoted = enterFourFinger(active, mapping: mapping)
                return TouchGestureResult(
                    pointer: promoted.pointer,
                    scroll: [PenScrollEvent(anchor: anchor, phase: .cancelled, horizontal: 0, vertical: 0)],
                    actions: promoted.actions
                )
            }
            if active.count == 3 && (now - startedAt) < 0.20 {
                // Third finger landed slightly after the first two; seamlessly promote to 3-finger gesture.
                let promoted = enterThreeFinger(active, mapping: mapping)
                return TouchGestureResult(
                    pointer: promoted.pointer,
                    scroll: [PenScrollEvent(anchor: anchor, phase: .cancelled, horizontal: 0, vertical: 0)],
                    actions: promoted.actions
                )
            }
            guard active.count == 2 else {
                phase = .waitAllUp
                return TouchGestureResult(scroll: [
                    PenScrollEvent(anchor: anchor, phase: .ended, horizontal: 0, vertical: 0)
                ])
            }
            let mid = midpoint(active[0], active[1], mapping: mapping)
            let sign = naturalScrolling ? 1.0 : -1.0
            let totalX = (mid.x - lastMid.x) * scrollScale * sign + remX
            let totalY = (mid.y - lastMid.y) * scrollScale * sign + remY
            let h = Int32(totalX.rounded(.towardZero))
            let v = Int32(totalY.rounded(.towardZero))
            phase = .twoFingerScrolling(
                anchor: anchor,
                lastMid: mid,
                remainderX: totalX - Double(h),
                remainderY: totalY - Double(v),
                startedAt: startedAt
            )
            if h == 0 && v == 0 { return TouchGestureResult() }
            return TouchGestureResult(scroll: [
                PenScrollEvent(anchor: anchor, phase: .changed, horizontal: h, vertical: v)
            ])

        case let .twoFingerZooming(lastTriggerDist):
            guard active.count == 2 else {
                phase = .waitAllUp
                return TouchGestureResult()
            }
            let dist = distance(active[0], active[1], mapping: mapping)
            let delta = dist - lastTriggerDist
            if abs(delta) >= pinchStep {
                phase = .twoFingerZooming(lastTriggerDist: dist)
                return TouchGestureResult(actions: [delta > 0 ? .zoomIn : .zoomOut])
            }
            return TouchGestureResult()

        case let .threeFingerPending(anchor, lastCentroid):
            if active.count >= 4 {
                return enterFourFinger(active, mapping: mapping)
            }
            guard active.count == 3 else {
                phase = .waitAllUp
                if threeFingerMode == .systemGestures {
                    let dx = lastCentroid.x - anchor.x
                    let dy = lastCentroid.y - anchor.y
                    if abs(dy) >= 26.0 && abs(dy) >= abs(dx) * 1.2 {
                        return TouchGestureResult(actions: [dy < 0 ? .missionControl : .appExpose])
                    }
                    if abs(dx) >= 28.0 && abs(dx) >= abs(dy) * 1.2 {
                        return TouchGestureResult(actions: [dx < 0 ? .spaceRight : .spaceLeft])
                    }
                }
                return TouchGestureResult()
            }
            let center = centroid(active.prefix(3), mapping: mapping)
            let dx = center.x - anchor.x
            let dy = center.y - anchor.y

            switch threeFingerMode {
            case .off:
                phase = .waitAllUp
                return TouchGestureResult()
            case .threeFingerDrag:
                if hypot(dx, dy) >= dragThreshold {
                    phase = .threeFingerDragging(lastCentroid: center)
                    return TouchGestureResult(pointer: [
                        PointerEvent(action: .down, point: anchor),
                        PointerEvent(action: .drag, point: center)
                    ])
                }
                phase = .threeFingerPending(anchor: anchor, lastCentroid: center)
                return TouchGestureResult()
            case .systemGestures:
                if abs(dy) >= threeFingerSwipeVerticalThreshold && abs(dy) >= abs(dx) * 1.2 {
                    phase = .waitAllUp
                    return TouchGestureResult(actions: [dy < 0 ? .missionControl : .appExpose])
                }
                if abs(dx) >= threeFingerSwipeHorizontalThreshold && abs(dx) >= abs(dy) * 1.2 {
                    phase = .waitAllUp
                    // Natural horizontal swipe: swiping fingers left reveals the Space on the right.
                    return TouchGestureResult(actions: [dx < 0 ? .spaceRight : .spaceLeft])
                }
                phase = .threeFingerPending(anchor: anchor, lastCentroid: center)
                return TouchGestureResult()
            }

        case let .threeFingerDragging(lastCentroid):
            guard active.count >= 3 else {
                phase = .waitAllUp
                return TouchGestureResult(pointer: [PointerEvent(action: .up, point: lastCentroid)])
            }
            let center = centroid(active.prefix(3), mapping: mapping)
            phase = .threeFingerDragging(lastCentroid: center)
            return TouchGestureResult(pointer: [PointerEvent(action: .drag, point: center)])

        case let .fourFingerPending(initialRadius):
            guard active.count >= 4 else {
                phase = .waitAllUp
                return TouchGestureResult()
            }
            let radius = meanRadius(active.prefix(5), mapping: mapping)
            let delta = radius - initialRadius
            if delta <= -fourFingerPinchThreshold {
                phase = .waitAllUp
                return TouchGestureResult(actions: [.fourFingerPinchIn])
            }
            if delta >= fourFingerPinchThreshold {
                phase = .waitAllUp
                return TouchGestureResult(actions: [.fourFingerSpreadOut])
            }
            return TouchGestureResult()
        }
    }

    public mutating func fireLongPress(now: Double) -> TouchGestureResult {
        guard case let .singlePending(_, press, _, startedAt) = phase,
              now - startedAt >= longPressDelay - 0.005 else {
            return TouchGestureResult()
        }
        phase = .singleRightDone
        return TouchGestureResult(pointer: [
            PointerEvent(action: .rightDown, point: press),
            PointerEvent(action: .rightUp, point: press)
        ])
    }

    public mutating func cancel() -> TouchGestureResult {
        let current = phase
        phase = .idle
        switch current {
        case let .singleDragging(_, last):
            return TouchGestureResult(pointer: [PointerEvent(action: .up, point: last)])
        case let .threeFingerDragging(lastCentroid):
            return TouchGestureResult(pointer: [PointerEvent(action: .up, point: lastCentroid)])
        case let .twoFingerScrolling(anchor, _, _, _, _):
            return TouchGestureResult(scroll: [PenScrollEvent(anchor: anchor, phase: .cancelled)])
        default:
            return TouchGestureResult()
        }
    }

    private mutating func enterThreeFinger(_ active: [TouchContact], mapping: Mapping) -> TouchGestureResult {
        guard threeFingerMode != .off else {
            phase = .waitAllUp
            return TouchGestureResult()
        }
        let center = centroid(active.prefix(3), mapping: mapping)
        phase = .threeFingerPending(anchor: center, lastCentroid: center)
        if threeFingerMode == .threeFingerDrag {
            return TouchGestureResult(pointer: [PointerEvent(action: .move, point: center)])
        }
        return TouchGestureResult()
    }

    private mutating func enterFourFinger(_ active: [TouchContact], mapping: Mapping) -> TouchGestureResult {
        guard fourFingerPinchEnabled else {
            phase = .waitAllUp
            return TouchGestureResult()
        }
        let radius = meanRadius(active.prefix(5), mapping: mapping)
        phase = .fourFingerPending(initialRadius: radius)
        return TouchGestureResult()
    }

    private mutating func handleAllUp(now: Double) -> TouchGestureResult {
        let current = phase
        phase = .idle
        switch current {
        case let .singlePending(_, press, _, _):
            return TouchGestureResult(pointer: [
                PointerEvent(action: .down, point: press),
                PointerEvent(action: .up, point: press)
            ])
        case let .singleDragging(_, last):
            return TouchGestureResult(pointer: [PointerEvent(action: .up, point: last)])
        case let .threeFingerDragging(lastCentroid):
            return TouchGestureResult(pointer: [PointerEvent(action: .up, point: lastCentroid)])
        case let .twoFingerPending(anchor, _, _, _, _, startedAt):
            if now - startedAt <= twoFingerTapMaxDuration {
                return TouchGestureResult(pointer: [
                    PointerEvent(action: .rightDown, point: anchor),
                    PointerEvent(action: .rightUp, point: anchor)
                ])
            }
            return TouchGestureResult()
        case let .twoFingerScrolling(anchor, _, _, _, _):
            return TouchGestureResult(scroll: [PenScrollEvent(anchor: anchor, phase: .ended)])
        case .idle, .singleRightDone, .twoFingerZooming, .threeFingerPending, .fourFingerPending, .waitAllUp:
            return TouchGestureResult()
        }
    }

    private func meanRadius<S: Sequence>(_ contacts: S, mapping: Mapping) -> Double where S.Element == TouchContact {
        let pts = contacts.map { mapping.point(x: $0.x, y: $0.y) }
        guard !pts.isEmpty else { return 0 }
        let cx = pts.reduce(0.0) { $0 + $1.x } / Double(pts.count)
        let cy = pts.reduce(0.0) { $0 + $1.y } / Double(pts.count)
        let sum = pts.reduce(0.0) { $0 + hypot($1.x - cx, $1.y - cy) }
        return sum / Double(pts.count)
    }

    private func midpoint(_ a: TouchContact, _ b: TouchContact, mapping: Mapping) -> CGPoint {
        let pa = mapping.point(x: a.x, y: a.y)
        let pb = mapping.point(x: b.x, y: b.y)
        return CGPoint(x: (pa.x + pb.x) * 0.5, y: (pa.y + pb.y) * 0.5)
    }

    private func distance(_ a: TouchContact, _ b: TouchContact, mapping: Mapping) -> Double {
        let pa = mapping.point(x: a.x, y: a.y)
        let pb = mapping.point(x: b.x, y: b.y)
        return hypot(pa.x - pb.x, pa.y - pb.y)
    }

    private func centroid<S: Sequence>(_ contacts: S, mapping: Mapping) -> CGPoint where S.Element == TouchContact {
        var sumX = 0.0, sumY = 0.0, count = 0.0
        for c in contacts {
            let p = mapping.point(x: c.x, y: c.y)
            sumX += p.x; sumY += p.y; count += 1
        }
        guard count > 0 else { return .zero }
        return CGPoint(x: sumX / count, y: sumY / count)
    }
}
