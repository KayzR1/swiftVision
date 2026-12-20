import SwiftUI
import AVFoundation
import Combine
import Vision
import AppKit

// Type on your desk with the iPhone's Desk View camera (Continuity Camera).
//
// The iPhone looks down at your desk. You rest both hands on the home row once to
// calibrate: that pins an invisible QWERTY layout to the desk, with F under your left
// index finger and J under your right. After that, a quick down-and-up tap of one finger
// types the key under it, and a thumb tap types a space. An on-screen keyboard lights up
// each key as you press it, so anyone watching your screen can follow along.
//
// The camera sees no depth, so a tap is spotted from the fingertip moving relative to its
// knuckle and then coming back. It's rougher than a real keyboard: type with clear,
// deliberate taps.

// MARK: - Layout

struct DeskKey: Identifiable {
    let label: String       // what's drawn on the key
    let output: Output
    let rect: CGRect        // in key units; (0, 0) is the center of F, +y is toward you
    var id: String { label }

    enum Output { case text(String), backspace, enter, shift, space }
}

enum DeskLayout {
    // Each row: its top edge in key units, where its first key's left edge sits, and its keys.
    // The left edges follow a real ANSI keyboard (Tab is 1.5 wide, Caps 1.75, Shift 2.25),
    // so the stagger between rows matches what your fingers already know.
    static let keys: [DeskKey] = {
        // F's left edge on a real keyboard is 4.75 key widths from the left side, so its center is 5.25
        let fCenter = 5.25
        var keys: [DeskKey] = []

        func row(_ y: Double, start: Double, _ items: [(String, DeskKey.Output, Double)]) {
            var left = start
            for (label, output, width) in items {
                let rect = CGRect(x: left - fCenter, y: y - 0.5, width: width, height: 1)
                keys.append(DeskKey(label: label, output: output, rect: rect))
                left += width
            }
        }
        func letters(_ s: String) -> [(String, DeskKey.Output, Double)] {
            s.map { (String($0).uppercased(), .text(String($0)), 1.0) }
        }

        row(-2, start: 1, letters("1234567890") + [("⌫", .backspace, 1.5)])
        row(-1, start: 1.5, letters("qwertyuiop"))
        row(0, start: 1.75, letters("asdfghjkl;") + [("⏎", .enter, 1.75)])
        row(1, start: 0, [("⇧", .shift, 2.25)] + letters("zxcvbnm,./"))
        row(2, start: 3.75, [("space", .space, 6.25)])
        return keys
    }()

    static let bounds: CGRect = keys.reduce(CGRect.null) { $0.union($1.rect) }

    /// The key at a point, or the nearest one if the point is just off the edge of a key.
    static func key(at p: CGPoint) -> DeskKey? {
        if let hit = keys.first(where: { $0.rect.contains(p) }) { return hit }
        let nearest = keys.min { distance(p, $0.rect) < distance(p, $1.rect) }
        return nearest.flatMap { distance(p, $0.rect) < 0.6 ? $0 : nil }
    }

    private static func distance(_ p: CGPoint, _ r: CGRect) -> CGFloat {
        let dx = max(r.minX - p.x, 0, p.x - r.maxX)
        let dy = max(r.minY - p.y, 0, p.y - r.maxY)
        return hypot(dx, dy)
    }
}

// MARK: - Desk keyboard

final class DeskKeyboard: NSObject, ObservableObject {
    // What the on-screen keyboard draws (main thread only)
    @Published var isOn = false
    @Published var status = ""
    @Published var calibrated = false
    @Published var fingertips: [CGPoint] = []          // in key units
    @Published var lit: [String: Date] = [:]            // key label -> when it was pressed
    @Published var typed = ""                           // the last few characters, for the overlay
    @Published var shiftOn = false

    /// Called when the desk keyboard turns on or off, so the main camera can step aside.
    var onToggle: ((Bool) -> Void)?

    private let session = AVCaptureSession()
    private let output = AVCaptureVideoDataOutput()
    private let queue = DispatchQueue(label: "deskCamera")
    private let handRequest = VNDetectHumanHandPoseRequest()
    private var configured = false
    private var overlay: KeyboardOverlay?

    // Everything below is used only on `queue`

    /// Width / height of the camera image. Vision's 0...1 coordinates are stretched
    /// differently in x and y, so x is multiplied by this to get square units.
    private var aspect: CGFloat = 16.0 / 9.0

    // Calibration: where the F key is on the desk, and which way is right and toward you
    private struct Frame {
        var origin: CGPoint       // center of F, in square image units
        var right: CGVector       // unit vector, F toward J
        var down: CGVector        // unit vector, toward you
        var pitch: CGFloat        // one key width, in square image units

        func keyUnits(_ p: CGPoint) -> CGPoint {
            let dx = p.x - origin.x, dy = p.y - origin.y
            return CGPoint(x: (dx * right.dx + dy * right.dy) / pitch,
                           y: (dx * down.dx + dy * down.dy) / pitch)
        }
    }
    private var frame: Frame?
    private var calibrating = true
    private var calibrationStart: Date?
    private var calibrationAnchor: [CGPoint] = []

    // Tap detection, per hand. Hands are told apart by which side of the keyboard they're on.
    private struct FingerTrack {
        var base: CGVector?              // usual tip offset from the knuckle, / hand size
        var lastTip: CGPoint?
    }
    private struct Tap {
        var finger: Joint
        var start: Date
        var peak: CGFloat
        var peakTip: CGPoint             // tip position at the deepest point of the tap
    }
    private struct HandTrack {
        var fingers: [Joint: FingerTrack] = [:]
        var tap: Tap?
        var lastWrist: CGPoint?
        var lastFire = Date.distantPast
    }
    private var tracks: [HandTrack] = [HandTrack(), HandTrack()]   // [left, right]

    // Tuning
    private let tapOn: CGFloat = 0.12      // tip moves this far from its usual spot (/ hand size) = tap starting
    private let tapOff: CGFloat = 0.05     // back within this = tap finished
    private let tapMaxTime = 0.45          // a tap that takes longer was a finger moving to a new key
    private let tapLead: CGFloat = 1.6     // the tapping finger must move this many times more than any other
    private let handMoveLimit: CGFloat = 0.35   // wrist moving faster than this per frame (/ hand size) = moving the hand, not typing
    private let baseFollow: CGFloat = 0.15      // how fast the "usual spot" follows slow drift
    private let calibrationHold = 1.5      // seconds both hands must rest still on the home row

    private static let fingers: [(tip: Joint, knuckle: Joint)] = [
        (.thumbTip, .thumbMP), (.indexTip, .indexMCP), (.middleTip, .middleMCP),
        (.ringTip, .ringMCP), (.littleTip, .littleMCP),
    ]

    override init() {
        super.init()
        handRequest.maximumHandCount = 2
    }

    // MARK: On / off

    func setOn(_ on: Bool) {
        guard on != isOn else { return }
        isOn = on
        onToggle?(on)
        if on {
            if overlay == nil { overlay = KeyboardOverlay(keyboard: self) }
            overlay?.show()
            recalibrate()
            start()
        } else {
            overlay?.hide()
            queue.async {
                if self.session.isRunning { self.session.stopRunning() }
            }
        }
    }

    func recalibrate() {
        queue.async {
            self.frame = nil
            self.calibrating = true
            self.calibrationStart = nil
            self.tracks = [HandTrack(), HandTrack()]
        }
        calibrated = false
        status = "Rest both hands on the home row and hold still"
    }

    /// Opens Apple's Desk View app, which sets up the iPhone's desk camera the first time.
    func openDeskViewSetup() {
        AVCaptureDeskViewApplication().present { error in
            if let error { print("Desk View failed to open: \(error)") }
        }
    }

    private func start() {
        AVCaptureDevice.requestAccess(for: .video) { granted in
            guard granted else {
                DispatchQueue.main.async { self.status = "Camera access denied" }
                return
            }
            self.queue.async {
                if !self.configured { self.configured = self.configure() }
                guard self.configured else {
                    DispatchQueue.main.async {
                        self.status = "No Desk View camera. Connect your iPhone with Continuity Camera, then click Set Up Desk View."
                    }
                    return
                }
                if !self.session.isRunning { self.session.startRunning() }
                DispatchQueue.main.async {
                    if !self.calibrated { self.status = "Rest both hands on the home row and hold still" }
                }
            }
        }
    }

    private func configure() -> Bool {
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.deskViewCamera], mediaType: .video, position: .unspecified)
        guard let device = discovery.devices.first,
              let input = try? AVCaptureDeviceInput(device: device) else { return false }

        session.beginConfiguration()
        guard session.canAddInput(input) else {
            session.commitConfiguration()
            return false
        }
        session.addInput(input)
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: queue)
        if session.canAddOutput(output) { session.addOutput(output) }
        session.commitConfiguration()

        // Full camera speed: taps are short, so every frame counts
        let dims = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
        if dims.height > 0 { aspect = CGFloat(dims.width) / CGFloat(dims.height) }
        return true
    }

    // MARK: Per frame

    /// Vision point (0...1 both ways) to square units
    private func square(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * aspect, y: p.y) }

    fileprivate func process(_ hands: [[Joint: CGPoint]], now: Date) {
        if calibrating {
            calibrate(hands, now: now)
            return
        }
        guard let frame else { return }

        var tips: [CGPoint] = []
        for hand in hands {
            for (tip, _) in Self.fingers {
                if let p = hand[tip] { tips.append(frame.keyUnits(square(p))) }
            }
        }

        // Left hand is whichever is further left on the keyboard
        let sorted = hands.compactMap { hand -> (Int, [Joint: CGPoint])? in
            guard let wrist = hand[.wrist] else { return nil }
            return (frame.keyUnits(square(wrist)).x < 0 ? 0 : 1, hand)
        }
        var seen = Set<Int>()
        for (side, hand) in sorted where !seen.contains(side) {
            seen.insert(side)
            if let key = detectTap(side: side, hand: hand, frame: frame, now: now) {
                DispatchQueue.main.async { self.press(key) }
            }
        }
        for side in 0..<2 where !seen.contains(side) { tracks[side] = HandTrack() }   // hand left the view

        DispatchQueue.main.async { self.fingertips = tips }
    }

    private func calibrate(_ hands: [[Joint: CGPoint]], now: Date) {
        // Need two hands, each with its index fingertip and wrist
        let ready = hands.compactMap { h -> (index: CGPoint, wrist: CGPoint)? in
            guard let i = h[.indexTip], let w = h[.wrist] else { return nil }
            return (i, w)
        }
        guard ready.count == 2 else {
            calibrationStart = nil
            return
        }
        let points = ready.flatMap { [$0.index, $0.wrist] }

        // The hands must stay put for a moment
        if let start = calibrationStart,
           zip(points, calibrationAnchor).allSatisfy({ dist($0, $1) < 0.03 }) {
            if now.timeIntervalSince(start) < calibrationHold { return }
        } else {
            calibrationStart = now
            calibrationAnchor = points
            DispatchQueue.main.async { self.status = "Hold still…" }
            return
        }

        // Toward you = from the fingertips back to the wrists
        let tipsMid = midpoint(ready[0].index, ready[1].index)
        let wristsMid = midpoint(ready[0].wrist, ready[1].wrist)
        var down = CGVector(dx: (wristsMid.x - tipsMid.x) * aspect, dy: wristsMid.y - tipsMid.y)
        let downLength = hypot(down.dx, down.dy)
        guard downLength > 0 else { return }
        down = CGVector(dx: down.dx / downLength, dy: down.dy / downLength)
        // Right is a quarter turn from "toward you" (image y grows downward)
        let right = CGVector(dx: -down.dy, dy: down.dx)

        let a = square(ready[0].index), b = square(ready[1].index)
        let along = { (p: CGPoint) in p.x * right.dx + p.y * right.dy }
        let (f, j) = along(a) < along(b) ? (a, b) : (b, a)

        // F to J is 3 keys (F G H J)
        let pitch = dist(f, j) / 3
        guard pitch > 0.01 else { return }

        frame = Frame(origin: f, right: right, down: down, pitch: pitch)
        calibrating = false
        calibrationStart = nil
        tracks = [HandTrack(), HandTrack()]
        DispatchQueue.main.async {
            self.calibrated = true
            self.status = "Ready: tap to type, thumb for space"
        }
    }

    /// Looks for one finger dipping and coming back. Returns the key it tapped, if any.
    private func detectTap(side: Int, hand: [Joint: CGPoint], frame: Frame, now: Date) -> DeskKey? {
        guard let wrist = hand[.wrist], let middleMCP = hand[.middleMCP] else { return nil }
        let size = dist(square(wrist), square(middleMCP))
        guard size > 0 else { return nil }
        var track = tracks[side]
        defer { tracks[side] = track }

        // Moving the whole hand isn't typing
        if let last = track.lastWrist {
            let moved = dist(square(wrist), square(last))
            if moved / size > handMoveLimit {
                track.lastWrist = wrist
                track.tap = nil
                return nil
            }
        }
        track.lastWrist = wrist

        // How far each fingertip is from its usual spot relative to its knuckle
        var moves: [Joint: CGFloat] = [:]
        var offsets: [Joint: CGVector] = [:]
        for (tip, knuckle) in Self.fingers {
            guard let t = hand[tip], let k = hand[knuckle] else { continue }
            let offset = CGVector(dx: (t.x - k.x) * aspect / size, dy: (t.y - k.y) / size)
            offsets[tip] = offset
            var finger = track.fingers[tip] ?? FingerTrack()
            if let base = finger.base {
                moves[tip] = hypot(offset.dx - base.dx, offset.dy - base.dy)
            } else {
                finger.base = offset
            }
            finger.lastTip = t
            track.fingers[tip] = finger
        }

        var fired: DeskKey?

        if var tap = track.tap {
            let move = moves[tap.finger] ?? 0
            if move > tap.peak, let t = hand[tap.finger] {
                tap.peak = move
                tap.peakTip = t
            }
            if move < tapOff {
                // Down and back up: that's a keypress
                if now.timeIntervalSince(track.lastFire) > 0.12 {
                    fired = keyFor(tap, frame: frame)
                    track.lastFire = now
                }
                track.tap = nil
            } else if now.timeIntervalSince(tap.start) > tapMaxTime {
                // Too slow: the finger moved to a new key. Take its new position as usual.
                if let o = offsets[tap.finger] { track.fingers[tap.finger]?.base = o }
                track.tap = nil
            } else {
                track.tap = tap
            }
        } else {
            // A tap starts when one finger clearly moves more than all the others
            let ranked = moves.sorted { $0.value > $1.value }
            if let top = ranked.first, top.value > tapOn,
               ranked.count < 2 || top.value > ranked[1].value * tapLead,
               let t = hand[top.key] {
                track.tap = Tap(finger: top.key, start: now, peak: top.value, peakTip: t)
            }
        }

        // The usual spot slowly follows drift, but not while a tap is in progress
        if track.tap == nil {
            for (tip, offset) in offsets {
                guard let base = track.fingers[tip]?.base else { continue }
                track.fingers[tip]?.base = CGVector(dx: base.dx + baseFollow * (offset.dx - base.dx),
                                                   dy: base.dy + baseFollow * (offset.dy - base.dy))
            }
        }
        return fired
    }

    private func keyFor(_ tap: Tap, frame: Frame) -> DeskKey? {
        if tap.finger == .thumbTip {
            return DeskLayout.keys.first { if case .space = $0.output { return true }; return false }
        }
        return DeskLayout.key(at: frame.keyUnits(square(tap.peakTip)))
    }

    // MARK: Typing (main thread)

    private func press(_ key: DeskKey) {
        lit[key.label] = Date()
        switch key.output {
        case .text(let s):
            let text = shiftOn ? s.uppercased() : s
            typeText(text)
            remember(text)
            shiftOn = false
        case .space:
            tapKey(49)
            remember(" ")
        case .enter:
            tapKey(36)
            remember("⏎")
        case .backspace:
            tapKey(51)
            if !typed.isEmpty { typed.removeLast() }
        case .shift:
            shiftOn.toggle()
        }
    }

    private func remember(_ s: String) {
        typed = String((typed + s).suffix(40))
    }

    private func tapKey(_ code: CGKeyCode) {
        key(code, down: true)
        key(code, down: false)
    }

    /// Types characters directly, so it works the same with any keyboard layout set in macOS.
    private func typeText(_ text: String) {
        let chars = Array(text.utf16)
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down) else { continue }
            event.keyboardSetUnicodeString(stringLength: chars.count, unicodeString: chars)
            event.post(tap: .cghidEventTap)
        }
    }
}

extension DeskKeyboard: AVCaptureVideoDataOutputSampleBufferDelegate {
    nonisolated func captureOutput(_ output: AVCaptureOutput,
                                   didOutput sampleBuffer: CMSampleBuffer,
                                   from connection: AVCaptureConnection) {
        let handler = VNImageRequestHandler(cmSampleBuffer: sampleBuffer, orientation: .up)
        try? handler.perform([handRequest])
        let hands: [[Joint: CGPoint]] = (handRequest.results ?? []).map { hand in
            let all = (try? hand.recognizedPoints(.all)) ?? [:]
            var joints: [Joint: CGPoint] = [:]
            for (name, p) in all where p.confidence > 0.3 {
                joints[name] = CGPoint(x: p.location.x, y: 1 - p.location.y)   // origin top-left
            }
            return joints
        }
        process(hands, now: Date())
    }
}
