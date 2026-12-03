import CoreGraphics
import Foundation
import Testing
@testable import MiPadCore

private func touchHexToData(_ hex: String) -> Data {
    Data(stride(from: 0, to: hex.count, by: 2).map { offset in
        let start = hex.index(hex.startIndex, offsetBy: offset)
        return UInt8(hex[start..<hex.index(start, offsetBy: 2)], radix: 16)!
    })
}

private func makeTouchReport(
    contacts: [(id: UInt8, x: UInt16, y: UInt16, touching: Bool, inRange: Bool)],
    reportedCount: UInt8? = nil
) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: 62)
    bytes[0] = 1
    for (idx, c) in contacts.prefix(10).enumerated() {
        let base = 1 + idx * 6
        bytes[base] = (c.touching ? 1 : 0) | (c.inRange ? 2 : 0)
        bytes[base + 1] = c.id
        bytes[base + 2] = UInt8(c.x & 0xff)
        bytes[base + 3] = UInt8((c.x >> 8) & 0xff)
        bytes[base + 4] = UInt8(c.y & 0xff)
        bytes[base + 5] = UInt8((c.y >> 8) & 0xff)
    }
    bytes[61] = reportedCount ?? UInt8(contacts.filter(\.touching).count)
    return bytes
}

@Test func comboDescriptorMatchesExact914ByteFixture() throws {
    let fixtureURL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("Fixtures/xiaomi-18d1-2d05-touch-pen.hex")
    let fixtureHex = try String(contentsOf: fixtureURL, encoding: .utf8)
        .trimmingCharacters(in: .whitespacesAndNewlines)
    #expect(fixtureHex.count == 914 * 2)
    #expect(XiaomiDigitizer.comboDescriptorHex == fixtureHex)

    let comboData = touchHexToData(fixtureHex)
    #expect(XiaomiDigitizer.supports(comboData))
    #expect(XiaomiDigitizer.supportsTouch(comboData))

    let penOnlyData = touchHexToData(XiaomiDigitizer.descriptorHex)
    #expect(XiaomiDigitizer.supports(penOnlyData))
    #expect(!XiaomiDigitizer.supportsTouch(penOnlyData))
}

@Test func penDeviceIdentityPermitsVerifiedComboTouchDeviceOnly() {
    let comboData = touchHexToData(XiaomiDigitizer.comboDescriptorHex)
    let penOnlyData = touchHexToData(XiaomiDigitizer.descriptorHex)

    #expect(PenDeviceIdentity.permits(
        vendorID: 0x18d1, productID: 0x2d05, usagePage: 0x0d, usage: 0x04,
        manufacturer: "Xiaomi", product: "Xiaomi Pad 9 Pro Max", descriptor: comboData
    ))
    #expect(!PenDeviceIdentity.permits(
        vendorID: 0x18d1, productID: 0x2d05, usagePage: 0x0d, usage: 0x04,
        manufacturer: "Xiaomi", product: "Xiaomi Pad 9 Pro Max", descriptor: penOnlyData
    ))
    #expect(!PenDeviceIdentity.permits(
        vendorID: 0x18d1, productID: 0x2d05, usagePage: 0x0d, usage: 0x04,
        manufacturer: "Other", product: "Other Touch", descriptor: comboData
    ))
}

@Test func xiaomiTouchDecodeMultiContactAndValidation() {
    let report = makeTouchReport(contacts: [
        (id: 0, x: 16384, y: 8192, touching: true, inRange: true),
        (id: 1, x: 32767, y: 32767, touching: true, inRange: true),
        (id: 2, x: 100, y: 200, touching: false, inRange: false)
    ])
    let frame = XiaomiTouch.decode(report, reportID: 1)
    #expect(frame?.reportedCount == 2)
    #expect(frame?.contacts.count == 2)
    #expect(frame?.contacts[0].id == 0)
    #expect(abs((frame?.contacts[1].x ?? -1) - 1.0) < 1e-6)
    #expect(abs((frame?.contacts[1].y ?? -1) - 1.0) < 1e-6)

    #expect(XiaomiTouch.decode(report, reportID: 3) == nil)
    #expect(XiaomiTouch.decode(Array(report.prefix(61)), reportID: 1) == nil)

    var badFlags = report
    badFlags[1] = 0x04
    #expect(XiaomiTouch.decode(badFlags, reportID: 1) == nil)
}

@Test func singleFingerTapDragAndLongPress() {
    let mapping = Mapping(bounds: CGRect(x: 0, y: 0, width: 1001, height: 1001))
    var engine = TouchGestureEngine()

    let down = engine.consume(
        TouchFrame(contacts: [TouchContact(id: 0, x: 0.5, y: 0.5, touching: true, inRange: true)], reportedCount: 1),
        mapping: mapping, now: 1.0
    )
    #expect(down.pointer == [PointerEvent(action: .move, point: CGPoint(x: 500, y: 500))])
    #expect(down.scheduleLongPressAt != nil)

    let up = engine.consume(TouchFrame(contacts: [], reportedCount: 0), mapping: mapping, now: 1.1)
    #expect(up.pointer == [
        PointerEvent(action: .down, point: CGPoint(x: 500, y: 500)),
        PointerEvent(action: .up, point: CGPoint(x: 500, y: 500))
    ])

    _ = engine.consume(
        TouchFrame(contacts: [TouchContact(id: 0, x: 0.2, y: 0.2, touching: true, inRange: true)], reportedCount: 1),
        mapping: mapping, now: 2.0
    )
    let drag = engine.consume(
        TouchFrame(contacts: [TouchContact(id: 0, x: 0.25, y: 0.2, touching: true, inRange: true)], reportedCount: 1),
        mapping: mapping, now: 2.05
    )
    #expect(drag.pointer == [
        PointerEvent(action: .down, point: CGPoint(x: 200, y: 200)),
        PointerEvent(action: .drag, point: CGPoint(x: 250, y: 200))
    ])
    let dragUp = engine.consume(TouchFrame(contacts: [], reportedCount: 0), mapping: mapping, now: 2.1)
    #expect(dragUp.pointer == [PointerEvent(action: .up, point: CGPoint(x: 250, y: 200))])

    _ = engine.consume(
        TouchFrame(contacts: [TouchContact(id: 0, x: 0.3, y: 0.3, touching: true, inRange: true)], reportedCount: 1),
        mapping: mapping, now: 3.0
    )
    let rightClick = engine.fireLongPress(now: 3.5)
    #expect(rightClick.pointer == [
        PointerEvent(action: .rightDown, point: CGPoint(x: 300, y: 300)),
        PointerEvent(action: .rightUp, point: CGPoint(x: 300, y: 300))
    ])
    let afterLift = engine.consume(TouchFrame(contacts: [], reportedCount: 0), mapping: mapping, now: 3.6)
    #expect(afterLift.pointer.isEmpty)
}

@Test func twoFingerScrollAndQuickRightTap() {
    let mapping = Mapping(bounds: CGRect(x: 0, y: 0, width: 1001, height: 1001))
    var engine = TouchGestureEngine()

    _ = engine.consume(
        TouchFrame(contacts: [TouchContact(id: 0, x: 0.4, y: 0.5, touching: true, inRange: true)], reportedCount: 1),
        mapping: mapping, now: 1.0
    )
    _ = engine.consume(
        TouchFrame(contacts: [
            TouchContact(id: 0, x: 0.4, y: 0.5, touching: true, inRange: true),
            TouchContact(id: 1, x: 0.6, y: 0.5, touching: true, inRange: true)
        ], reportedCount: 2),
        mapping: mapping, now: 1.02
    )
    let scrollBegin = engine.consume(
        TouchFrame(contacts: [
            TouchContact(id: 0, x: 0.4, y: 0.48, touching: true, inRange: true),
            TouchContact(id: 1, x: 0.6, y: 0.48, touching: true, inRange: true)
        ], reportedCount: 2),
        mapping: mapping, now: 1.04
    )
    #expect(scrollBegin.scroll.count == 1)
    #expect(scrollBegin.scroll[0].phase == .began)
    #expect(scrollBegin.scroll[0].vertical == -20)
    #expect(scrollBegin.pointer.isEmpty)

    let scrollEnd = engine.consume(TouchFrame(contacts: [], reportedCount: 0), mapping: mapping, now: 1.08)
    #expect(scrollEnd.scroll.count == 1)
    #expect(scrollEnd.scroll[0].phase == .ended)

    _ = engine.consume(
        TouchFrame(contacts: [
            TouchContact(id: 0, x: 0.4, y: 0.5, touching: true, inRange: true),
            TouchContact(id: 1, x: 0.6, y: 0.5, touching: true, inRange: true)
        ], reportedCount: 2),
        mapping: mapping, now: 2.0
    )
    let twoTap = engine.consume(TouchFrame(contacts: [], reportedCount: 0), mapping: mapping, now: 2.1)
    #expect(twoTap.pointer == [
        PointerEvent(action: .rightDown, point: CGPoint(x: 500, y: 500)),
        PointerEvent(action: .rightUp, point: CGPoint(x: 500, y: 500))
    ])
}

@Test func palmGuardRejectsPenCooldownAndStationaryEdgeGrip() {
    var guardState = TouchPalmGuard()
    let center = TouchContact(id: 0, x: 0.5, y: 0.5, touching: true, inRange: true)
    let edge = TouchContact(id: 1, x: 0.01, y: 0.5, touching: true, inRange: true)

    // Pen activity blocks all touches for 300ms.
    guardState.recordPenActivity(now: 10.0)
    #expect(guardState.filter([center], now: 10.1, enabled: true).isEmpty)
    #expect(guardState.filter([center], now: 10.29, enabled: true).isEmpty)
    #expect(guardState.filter([center], now: 10.31, enabled: true).count == 1)

    // Top menu bar & bottom Dock taps are never blocked!
    let menuBar = TouchContact(id: 2, x: 0.5, y: 0.008, touching: true, inRange: true)
    let dock = TouchContact(id: 3, x: 0.5, y: 0.992, touching: true, inRange: true)
    #expect(guardState.filter([menuBar], now: 10.5, enabled: true).map(\.id) == [2])
    #expect(guardState.filter([dock], now: 10.6, enabled: true).map(\.id) == [3])
    #expect(guardState.filter([edge], now: 10.7, enabled: true).map(\.id) == [1])

    // Stationary side-bezel grip finger is ignored when another finger is active.
    let mixed = guardState.filter([center, edge], now: 11.0, enabled: true)
    #expect(mixed.map(\.id) == [0])

    // Deliberate inward swipe releases the edge finger.
    let edgeSwipedInward = TouchContact(id: 1, x: 0.08, y: 0.5, touching: true, inRange: true)
    let released = guardState.filter([center, edgeSwipedInward], now: 11.05, enabled: true)
    #expect(released.map(\.id) == [0, 1])
}

@Test func liftStabilizerBacktracksPadRollJitter() {
    var stabilizer = TouchLiftStabilizer()
    stabilizer.record(x: 0.500, y: 0.500, now: 1.000)
    stabilizer.record(x: 0.501, y: 0.500, now: 1.015)
    stabilizer.record(x: 0.515, y: 0.520, now: 1.035) // sudden roll on lift
    let stabilized = stabilizer.stabilizedLift(now: 1.040)
    #expect(stabilized != nil)
    #expect(abs((stabilized?.x ?? 0) - 0.501) < 1e-6)
    #expect(abs((stabilized?.y ?? 0) - 0.500) < 1e-6)
}

@Test func twoFingerPinchZoomAndNaturalScrollToggle() {
    let mapping = Mapping(bounds: CGRect(x: 0, y: 0, width: 1001, height: 1001))
    var engine = TouchGestureEngine()

    // Pinch out -> zoomIn (no scroll)
    _ = engine.consume(
        TouchFrame(contacts: [
            TouchContact(id: 0, x: 0.45, y: 0.5, touching: true, inRange: true),
            TouchContact(id: 1, x: 0.55, y: 0.5, touching: true, inRange: true)
        ], reportedCount: 2),
        mapping: mapping, now: 1.0
    )
    let zoomIn = engine.consume(
        TouchFrame(contacts: [
            TouchContact(id: 0, x: 0.40, y: 0.5, touching: true, inRange: true),
            TouchContact(id: 1, x: 0.60, y: 0.5, touching: true, inRange: true)
        ], reportedCount: 2),
        mapping: mapping, now: 1.05
    )
    #expect(zoomIn.actions == [.zoomIn])
    #expect(zoomIn.scroll.isEmpty)
    _ = engine.consume(TouchFrame(contacts: [], reportedCount: 0), mapping: mapping, now: 1.1)

    // Non-natural scroll reverses sign
    engine.naturalScrolling = false
    _ = engine.consume(
        TouchFrame(contacts: [
            TouchContact(id: 0, x: 0.4, y: 0.5, touching: true, inRange: true),
            TouchContact(id: 1, x: 0.6, y: 0.5, touching: true, inRange: true)
        ], reportedCount: 2),
        mapping: mapping, now: 2.0
    )
    let revScroll = engine.consume(
        TouchFrame(contacts: [
            TouchContact(id: 0, x: 0.4, y: 0.48, touching: true, inRange: true),
            TouchContact(id: 1, x: 0.6, y: 0.48, touching: true, inRange: true)
        ], reportedCount: 2),
        mapping: mapping, now: 2.05
    )
    #expect(revScroll.scroll.first?.vertical == 20)
}

@Test func threeFingerSystemGesturesAndThreeFingerDrag() {
    let mapping = Mapping(bounds: CGRect(x: 0, y: 0, width: 1001, height: 1001))
    var engine = TouchGestureEngine()
    engine.threeFingerMode = .systemGestures

    let base3 = [
        TouchContact(id: 0, x: 0.4, y: 0.5, touching: true, inRange: true),
        TouchContact(id: 1, x: 0.5, y: 0.5, touching: true, inRange: true),
        TouchContact(id: 2, x: 0.6, y: 0.5, touching: true, inRange: true)
    ]

    // Swipe up -> Mission Control
    _ = engine.consume(TouchFrame(contacts: base3, reportedCount: 3), mapping: mapping, now: 1.0)
    let up = engine.consume(
        TouchFrame(contacts: base3.map { TouchContact(id: $0.id, x: $0.x, y: $0.y - 0.06, touching: true, inRange: true) }, reportedCount: 3),
        mapping: mapping, now: 1.05
    )
    #expect(up.actions == [.missionControl])
    _ = engine.consume(TouchFrame(contacts: [], reportedCount: 0), mapping: mapping, now: 1.1)

    // Swipe left -> Space Right
    _ = engine.consume(TouchFrame(contacts: base3, reportedCount: 3), mapping: mapping, now: 2.0)
    let left = engine.consume(
        TouchFrame(contacts: base3.map { TouchContact(id: $0.id, x: $0.x - 0.07, y: $0.y, touching: true, inRange: true) }, reportedCount: 3),
        mapping: mapping, now: 2.05
    )
    #expect(left.actions == [.spaceRight])
    _ = engine.consume(TouchFrame(contacts: [], reportedCount: 0), mapping: mapping, now: 2.1)

    // Three-finger drag mode
    engine.threeFingerMode = .threeFingerDrag
    _ = engine.consume(TouchFrame(contacts: base3, reportedCount: 3), mapping: mapping, now: 3.0)
    let drag = engine.consume(
        TouchFrame(contacts: base3.map { TouchContact(id: $0.id, x: $0.x + 0.03, y: $0.y, touching: true, inRange: true) }, reportedCount: 3),
        mapping: mapping, now: 3.05
    )
    #expect(drag.pointer == [
        PointerEvent(action: .down, point: CGPoint(x: 500, y: 500)),
        PointerEvent(action: .drag, point: CGPoint(x: 530, y: 500))
    ])
    let lift = engine.consume(TouchFrame(contacts: [], reportedCount: 0), mapping: mapping, now: 3.1)
    #expect(lift.pointer == [PointerEvent(action: .up, point: CGPoint(x: 530, y: 500))])
}

@Test func twoFingerScrollMomentumLaunchesAndDecays() {
    var momentum = TouchScrollMomentum()
    momentum.start(anchor: CGPoint(x: 400, y: 400), point: CGPoint(x: 400, y: 400), now: 1.0)
    momentum.record(point: CGPoint(x: 400, y: 380), now: 1.01, naturalScrolling: true)
    momentum.record(point: CGPoint(x: 400, y: 350), now: 1.02, naturalScrolling: true)
    let launched = momentum.lift(now: 1.025, enabled: true)
    #expect(launched)
    #expect(momentum.isCoasting)

    let first = momentum.tick(now: 1.033)
    #expect(first?.phase == .began)
    #expect((first?.vertical ?? 0) < 0)

    var ended = false
    var t = 1.033
    for _ in 0..<240 {
        t += 1.0 / 60.0
        if let ev = momentum.tick(now: t), ev.phase == .ended {
            ended = true
            break
        }
    }
    #expect(ended)
    #expect(!momentum.isCoasting)
}

@Test func asymmetricPinchAndStaggeredThreeFingerPromotion() {
    let mapping = Mapping(bounds: CGRect(x: 0, y: 0, width: 1001, height: 1001))
    var engine = TouchGestureEngine()

    // Asymmetric pinch: finger 0 stays still, finger 1 moves outward 16pt (midpoint shifts 8pt, dist grows 16pt) -> must zoom, NOT scroll!
    _ = engine.consume(
        TouchFrame(contacts: [
            TouchContact(id: 0, x: 0.40, y: 0.50, touching: true, inRange: true),
            TouchContact(id: 1, x: 0.50, y: 0.50, touching: true, inRange: true)
        ], reportedCount: 2),
        mapping: mapping, now: 1.0
    )
    let asymZoom = engine.consume(
        TouchFrame(contacts: [
            TouchContact(id: 0, x: 0.40, y: 0.50, touching: true, inRange: true),
            TouchContact(id: 1, x: 0.516, y: 0.50, touching: true, inRange: true)
        ], reportedCount: 2),
        mapping: mapping, now: 1.02
    )
    #expect(asymZoom.actions == [.zoomIn])
    #expect(asymZoom.scroll.isEmpty)
    _ = engine.consume(TouchFrame(contacts: [], reportedCount: 0), mapping: mapping, now: 1.05)

    // Staggered 3-finger landing: 2 fingers start scrolling briefly, then 3rd finger lands within 200ms -> promotes cleanly to 3-finger swipe!
    _ = engine.consume(
        TouchFrame(contacts: [
            TouchContact(id: 0, x: 0.40, y: 0.50, touching: true, inRange: true),
            TouchContact(id: 1, x: 0.50, y: 0.50, touching: true, inRange: true)
        ], reportedCount: 2),
        mapping: mapping, now: 2.00
    )
    let briefScroll = engine.consume(
        TouchFrame(contacts: [
            TouchContact(id: 0, x: 0.40, y: 0.49, touching: true, inRange: true),
            TouchContact(id: 1, x: 0.50, y: 0.49, touching: true, inRange: true)
        ], reportedCount: 2),
        mapping: mapping, now: 2.01
    )
    #expect(briefScroll.scroll.first?.phase == .began)
    let promoted = engine.consume(
        TouchFrame(contacts: [
            TouchContact(id: 0, x: 0.40, y: 0.49, touching: true, inRange: true),
            TouchContact(id: 1, x: 0.50, y: 0.49, touching: true, inRange: true),
            TouchContact(id: 2, x: 0.60, y: 0.49, touching: true, inRange: true)
        ], reportedCount: 3),
        mapping: mapping, now: 2.03
    )
    #expect(promoted.scroll.first?.phase == .cancelled)
    let swipeUp = engine.consume(
        TouchFrame(contacts: [
            TouchContact(id: 0, x: 0.40, y: 0.44, touching: true, inRange: true),
            TouchContact(id: 1, x: 0.50, y: 0.44, touching: true, inRange: true),
            TouchContact(id: 2, x: 0.60, y: 0.44, touching: true, inRange: true)
        ], reportedCount: 3),
        mapping: mapping, now: 2.06
    )
    #expect(swipeUp.actions == [.missionControl])
}

@Test func fourFingerPinchInAndSpreadOut() {
    let mapping = Mapping(bounds: CGRect(x: 0, y: 0, width: 1001, height: 1001))
    var engine = TouchGestureEngine()

    let wide = [
        TouchContact(id: 0, x: 0.35, y: 0.35, touching: true, inRange: true),
        TouchContact(id: 1, x: 0.65, y: 0.35, touching: true, inRange: true),
        TouchContact(id: 2, x: 0.35, y: 0.65, touching: true, inRange: true),
        TouchContact(id: 3, x: 0.65, y: 0.65, touching: true, inRange: true)
    ]
    let pinched = [
        TouchContact(id: 0, x: 0.45, y: 0.45, touching: true, inRange: true),
        TouchContact(id: 1, x: 0.55, y: 0.45, touching: true, inRange: true),
        TouchContact(id: 2, x: 0.45, y: 0.55, touching: true, inRange: true),
        TouchContact(id: 3, x: 0.55, y: 0.55, touching: true, inRange: true)
    ]

    // Pinch IN -> Launchpad / Apps
    _ = engine.consume(TouchFrame(contacts: wide, reportedCount: 4), mapping: mapping, now: 1.0)
    let pinchIn = engine.consume(TouchFrame(contacts: pinched, reportedCount: 4), mapping: mapping, now: 1.05)
    #expect(pinchIn.actions == [.fourFingerPinchIn])
    _ = engine.consume(TouchFrame(contacts: [], reportedCount: 0), mapping: mapping, now: 1.1)

    // Spread OUT -> Show Desktop
    _ = engine.consume(TouchFrame(contacts: pinched, reportedCount: 4), mapping: mapping, now: 2.0)
    let spreadOut = engine.consume(TouchFrame(contacts: wide, reportedCount: 4), mapping: mapping, now: 2.05)
    #expect(spreadOut.actions == [.fourFingerSpreadOut])
}
