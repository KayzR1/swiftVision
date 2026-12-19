import Foundation
import Vision
import Combine

typealias Joint = VNHumanHandPoseObservation.JointName

func dist(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
    hypot(a.x - b.x, a.y - b.y)
}

func classify(_ j: [Joint: CGPoint]) -> String {
    guard let wrist = j[.wrist], let middleMCP = j[.middleMCP],
          let thumbTip = j[.thumbTip], let indexTip = j[.indexTip] else { return "other" }

    let size = dist(wrist, middleMCP)
    guard size > 0 else { return "other" }

    if dist(thumbTip, indexTip) / size < 0.35 { return "pinch" }

    func up(_ tip: Joint, _ pip: Joint) -> Bool {
        guard let t = j[tip], let p = j[pip] else { return false }
        return dist(t, wrist) > dist(p, wrist) * 1.15
    }
    let index = up(.indexTip, .indexPIP)
    let middle = up(.middleTip, .middlePIP)
    let ring = up(.ringTip, .ringPIP)
    let pinky = up(.littleTip, .littlePIP)

    if index && middle && ring && pinky { return "palm" }
    if !index && !middle && !ring && !pinky { return "fist" }
    if index && middle && ring && !pinky { return "three" }
    if index && middle && !ring && !pinky { return "two" }
    return "other"
}

final class GestureEngine: ObservableObject {
    @Published var poses: [String: String] = [:]
    @Published var status = ""

    // Pose smoothing
    private var rawPose: [String: String] = [:]
    private var rawCount: [String: Int] = [:]
    private var stable: [String: String] = [:]
    private var quietUntil = Date.distantPast

    // Play / pause
    private var fistStart: Date?
    private var fistFired = false

    // Volume (right pinch)
    private var pinchY0: CGFloat?
    private var pinchBase = 0
    private var lastVolume = 0

    // Brightness (left pinch)
    private var brightY0: CGFloat?
    private var brightSteps = 0

    // Swipes
    private var history: [(t: Date, x: CGFloat, y: CGFloat)] = []
    private var lastPose: String?
    private var lastSwipe = Date.distantPast
    private var cmdHeld = false
    private var lastAppSwipe = Date.distantPast
    
    // Called when gestures are turned off: never leave Cmd stuck down
    func reset() {
        if cmdHeld {
            key(KEY_CMD, down: false)
            cmdHeld = false
        }
        poses = [:]
        status = ""
    }

    func process(_ hands: [HandInfo]) {
        let now = Date()
        var current: [String: String] = [:]

        for hand in hands {
            let side = hand.isLeft ? "Left" : "Right"

            // Only trust a pose after 6 frames in a row
            let raw = classify(hand.joints)
            if raw == rawPose[side] {
                rawCount[side, default: 0] += 1
            } else {
                rawPose[side] = raw
                rawCount[side] = 1
            }
            if rawCount[side, default: 0] >= 6 { stable[side] = raw }
            let pose = stable[side] ?? "other"
            current[side] = pose

            // While pinching (and briefly after), block every other gesture
            if pose == "pinch" { quietUntil = now.addingTimeInterval(0.6) }

            handlePinch(hand, side: side, pose: pose)
            handleSwipe(hand, pose: pose, now: now)
        }

        handleFist(anyFist: current.values.contains("fist"), now: now)

        // Release Cmd once you stop swiping through apps
        if cmdHeld && now.timeIntervalSince(lastAppSwipe) > 1.0 {
            key(KEY_CMD, down: false)
            cmdHeld = false
        }

        poses = current
    }

    // Volume and brightness: pinch, then move up or down
    private func handlePinch(_ hand: HandInfo, side: String, pose: String) {
        guard pose == "pinch",
              let thumb = hand.joints[.thumbTip], let index = hand.joints[.indexTip] else {
            if side == "Right" { pinchY0 = nil } else { brightY0 = nil }
            return
        }
        let y = (thumb.y + index.y) / 2   // smaller y = higher on screen

        if side == "Right" {
            if pinchY0 == nil {
                pinchY0 = y
                pinchBase = getVolume()
                lastVolume = pinchBase
            }
            let volume = max(0, min(100, pinchBase + Int((pinchY0! - y) * 200)))
            if abs(volume - lastVolume) >= 2 {
                setVolume(volume)
                lastVolume = volume
                status = "Volume \(volume)"
            }
        } else {
            if brightY0 == nil {
                brightY0 = y
                brightSteps = 0
            }
            let target = Int((brightY0! - y) / 0.04)
            while brightSteps < target { mediaKey(NX_BRIGHTNESS_UP); brightSteps += 1 }
            while brightSteps > target { mediaKey(NX_BRIGHTNESS_DOWN); brightSteps -= 1 }
            status = "Brightness \(target >= 0 ? "+" : "")\(target)"
        }
    }

    // Play / pause: hold a fist
    private func handleFist(anyFist: Bool, now: Date) {
        guard anyFist, now > quietUntil else {
            if !anyFist { fistStart = nil; fistFired = false }
            return
        }
        if fistStart == nil {
            fistStart = now
        } else if !fistFired, now.timeIntervalSince(fistStart!) > 0.6 {
            mediaKey(NX_PLAY)
            fistFired = true
            status = "Play / pause"
        }
    }

    // Swipes: palm = tabs / Mission Control, two = apps, three = tracks
    private func handleSwipe(_ hand: HandInfo, pose: String, now: Date) {
        if pose != lastPose {
            history.removeAll()
            lastPose = pose
        }
        guard ["palm", "two", "three"].contains(pose), now > quietUntil,
              let palm = hand.joints[.middleMCP] else { return }

        history.append((now, palm.x, palm.y))
        history.removeAll { now.timeIntervalSince($0.t) > 0.35 }
        guard history.count >= 2, now.timeIntervalSince(lastSwipe) > 0.7 else { return }

        // The camera image isn't mirrored, so flip x to get screen direction
        let dx = -(history.last!.x - history.first!.x)
        let dy = history.last!.y - history.first!.y

        var swipe: String?
        if abs(dx) > 0.18 && abs(dx) > 2 * abs(dy) {
            swipe = dx > 0 ? "right" : "left"
        } else if dy < -0.18 && abs(dy) > 2 * abs(dx) {
            swipe = "up"
        }
        guard let swipe else { return }

        lastSwipe = now
        history.removeAll()

        switch (pose, swipe) {
        case ("palm", "up"):
            tap(KEY_UP, flags: .maskControl)
            status = "Mission Control"
        case ("palm", _):
            tap(KEY_TAB, flags: swipe == "right" ? .maskControl : [.maskControl, .maskShift])
            status = "Tab \(swipe)"
        case ("two", "left"), ("two", "right"):
            if !cmdHeld {
                key(KEY_CMD, down: true, flags: .maskCommand)
                cmdHeld = true
            }
            tap(KEY_TAB, flags: swipe == "right" ? .maskCommand : [.maskCommand, .maskShift])
            lastAppSwipe = now
            status = "App \(swipe)"
        case ("three", "left"), ("three", "right"):
            mediaKey(swipe == "right" ? NX_NEXT : NX_PREVIOUS)
            status = "Track \(swipe)"
        default:
            break
        }
    }
}
