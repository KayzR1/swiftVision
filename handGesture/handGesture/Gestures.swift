import Foundation
import Vision
import Combine
import AppKit

typealias Joint = VNHumanHandPoseObservation.JointName

func dist(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }
func midpoint(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }

// Names a hand shape from its joints (0...1 coordinates, y grows downward)
func classify(_ j: [Joint: CGPoint]) -> String {
    guard let wrist = j[.wrist], let middleMCP = j[.middleMCP], let indexMCP = j[.indexMCP],
          let thumbTip = j[.thumbTip], let indexTip = j[.indexTip] else { return "other" }

    let size = dist(wrist, middleMCP)
    guard size > 0 else { return "other" }

    if dist(thumbTip, indexTip) / size < 0.35 { return "pinch" }

    // A finger is up if its tip is farther from the wrist than its middle joint
    func up(_ tip: Joint, _ pip: Joint) -> Bool {
        guard let t = j[tip], let p = j[pip] else { return false }
        return dist(t, wrist) > dist(p, wrist) * 1.15
    }
    let index = up(.indexTip, .indexPIP)
    let middle = up(.middleTip, .middlePIP)
    let ring = up(.ringTip, .ringPIP)
    let pinky = up(.littleTip, .littlePIP)

    // Thumb sticking out. Two checks:
    // 1. Extended: the tip is farther from the pinky knuckle than the thumb's middle joint is.
    //    A thumb folded across the palm (as in "four" or a fist) points toward the pinky, so this fails.
    // 2. Away from the hand: the tip is clear of the index knuckle.
    // The old single check (distance > 0.65) missed open palms when the thumb was relaxed
    // or angled toward the camera, so they showed as "four".
    let thumbOut: Bool
    if let thumbIP = j[.thumbIP], let littleMCP = j[.littleMCP] {
        let extended = dist(thumbTip, littleMCP) > dist(thumbIP, littleMCP) * 1.05
        thumbOut = extended && dist(thumbTip, indexMCP) / size > 0.45
    } else {
        thumbOut = dist(thumbTip, indexMCP) / size > 0.65
    }

    switch (index, middle, ring, pinky) {
    case (true, true, true, true):
        return thumbOut ? "palm" : "four"
    case (true, true, true, false):
        return "three"
    case (true, true, false, false):
        return "two"
    case (true, false, false, false):
        return thumbOut ? "L" : "point"
    case (false, false, false, false):
        guard thumbOut else { return "fist" }
        if thumbTip.y < min(wrist.y, indexMCP.y) - 0.2 * size { return "thumbsUp" }
        if thumbTip.y > max(wrist.y, indexMCP.y) + 0.2 * size { return "thumbsDown" }
        return "fist"
    default:
        return "other"
    }
}

// One Euro filter (Casiez, Roussel & Vogel, CHI 2012).
// A low-pass filter whose cutoff rises with speed: heavy smoothing when the hand is
// nearly still (no jitter), light smoothing when it moves fast (no lag).
struct OneEuroFilter {
    var minCutoff: Double   // Hz. Lower = less jitter at rest, more lag when slow.
    var beta: Double        // How fast the cutoff rises with speed. Higher = less lag when fast.
    var dCutoff: Double = 1.0

    private var x: Double?
    private var dx = 0.0
    private var lastTime: TimeInterval?

    init(minCutoff: Double, beta: Double) {
        self.minCutoff = minCutoff
        self.beta = beta
    }

    // Weight of the new sample for a low-pass filter with this cutoff and time step
    private func alpha(_ cutoff: Double, _ dt: Double) -> Double {
        let tau = 1.0 / (2 * .pi * cutoff)
        return 1.0 / (1.0 + tau / dt)
    }

    mutating func filter(_ value: Double, at time: TimeInterval) -> Double {
        guard let prev = x, let t0 = lastTime, time > t0 else {
            x = value
            dx = 0
            lastTime = time
            return value
        }
        let dt = time - t0
        lastTime = time

        // Smoothed speed
        let rawDx = (value - prev) / dt
        dx += alpha(dCutoff, dt) * (rawDx - dx)

        // Cutoff grows with speed
        let cutoff = minCutoff + beta * abs(dx)
        let next = prev + alpha(cutoff, dt) * (value - prev)
        x = next
        return next
    }

    mutating func reset() {
        x = nil
        dx = 0
        lastTime = nil
    }
}

final class GestureEngine: ObservableObject {
    @Published var poses: [String: String] = [:]
    @Published var status = ""
    @Published var paused = false   // hold an open palm still for 2 s to toggle

    // Pose smoothing
    private var rawPose: [String: String] = [:]
    private var rawCount: [String: Int] = [:]
    private var stable: [String: String] = [:]
    private var quietUntil = Date.distantPast

    // Holding a pose still (for fist, thumbs, desktops, screenshot)
    private var holdPose: [String: String] = [:]
    private var holdStart: [String: Date] = [:]
    private var holdAnchor: [String: CGPoint] = [:]
    private var holdFired: [String: Bool] = [:]

    // Volume (right pinch) and brightness (left pinch)
    private var pinchY0: CGFloat?
    private var pinchX0: CGFloat?
    private var pinchAxis: String?        // "volume" (up/down) or "seek" (left/right), locked per pinch
    private var seekSteps = 0
    private var seekApp: String?          // Spotify/Music if one was playing when the pinch started
    private let seekStep = 10             // seconds per step in Spotify / Music
    private var pinchBase = 0
    private var lastVolume = 0
    private var brightY0: CGFloat?
    private var brightSteps = 0

    // Zoom (both hands pinching)
    private var zoomBase: CGFloat?

    // Air mouse (right hand)
    private var cursor: CGPoint?
    // Values are for screen pixels. If it feels jittery when still, lower minCutoff (try 0.5).
    // If it lags when you move fast, raise beta (try 0.02).
    private var filterX = OneEuroFilter(minCutoff: 1.0, beta: 0.007)
    private var filterY = OneEuroFilter(minCutoff: 1.0, beta: 0.007)
    private var lastPosted: CGPoint?
    private var lastPointTime = Date.distantPast
    private var mouseDown = false

    // Clicking reads the raw thumb-index gap every frame instead of waiting for the
    // 6-frame pose check, so quick pinches aren't missed. Two thresholds (hysteresis)
    // stop it flickering on and off when your fingers sit near the edge.
    private let pinchOn: CGFloat = 0.40    // gap / hand size below this = pinched
    private let pinchOff: CGFloat = 0.55   // above this = released
    private var pinchFrames = 0
    private var openFrames = 0
    private var pinchHeld = false
    private var pressPoint: CGPoint?
    private var dragging = false

    // Double and triple click: a new press soon after the last one, in about the same spot
    private var lastClickTime = Date.distantPast
    private var lastClickPoint: CGPoint?
    private var clickCount = 1

    // Scrolling (right hand, two fingers)
    private let scrollGain = 2500.0   // pixels per full camera height at slow speed. Raise to scroll faster.
    private var scrollFilter = OneEuroFilter(minCutoff: 1.0, beta: 2.0)
    private var scrolling = false
    private var lastScrollY: Double?
    private var lastScrollX: Double?
    private var lastScrollT: TimeInterval?
    private var scrollVelocity = 0.0   // pixels per second, smoothed
    private var pendingScroll = 0.0    // pixels still to scroll from recent frames
    private var momentum = 0.0         // glide after a flick, pixels per second
    private var scrollRemainder = 0.0
    private var scrollTimer: Timer?
    private var lastScrollTime = Date.distantPast

    // Swipes
    private var history: [String: [(t: Date, x: CGFloat, y: CGFloat)]] = [:]
    private var swipePose: [String: String] = [:]
    private var lastSwipe = Date.distantPast
    private var cmdHeld = false
    private var lastAppSwipe = Date.distantPast

    private var screenshotFired = false

    private var airMouseOn: Bool { UserDefaults.standard.bool(forKey: "airMouse") }

    // Called when gestures are turned off: never leave Cmd or the mouse button stuck down
    func reset() {
        releaseEverything()
        poses = [:]
        status = ""
    }

    private func releaseEverything() {
        if cmdHeld {
            key(KEY_CMD, down: false)
            cmdHeld = false
        }
        releaseMouse()
        pinchHeld = false
        pinchFrames = 0
        openFrames = 0
        cursor = nil
        pinchY0 = nil
        pinchX0 = nil
        pinchAxis = nil
        brightY0 = nil
        zoomBase = nil
        stopScroll()
        history = [:]
    }

    func process(_ hands: [HandInfo]) {
        let now = Date()
        var current: [String: String] = [:]
        var handBySide: [String: HandInfo] = [:]

        // 1. Steady poses: only trust a pose after 6 frames in a row
        for hand in hands {
            let side = hand.isLeft ? "Left" : "Right"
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
            handBySide[side] = hand
            trackHold(side: side, pose: pose, hand: hand, now: now)
        }

        // Forget per-hand state for hands that left the frame
        for side in ["Left", "Right"] where handBySide[side] == nil {
            holdPose[side] = nil
            history[side] = nil
            if side == "Right" { endScroll(fling: true) }   // flicked out of frame: let it glide
        }

        // Pause switch: hold an open palm still for 2 seconds (either hand) to pause or resume.
        // Stops natural hand movement (like talking on a video call) from triggering anything.
        for (side, pose) in current where pose == "palm" && heldStill(side, for: 2.0, now: now) {
            holdFired[side] = true   // lower or change your hand before it can toggle again
            paused.toggle()
            if paused { releaseEverything() }
            status = paused ? "Gestures paused (hold palm 2s to resume)" : "Gestures on"
            break
        }
        if paused {
            poses = current
            return
        }

        // While pinching (and briefly after), block swipes and fists
        if current.values.contains("pinch") { quietUntil = now.addingTimeInterval(0.6) }

        // 2. Two-hand gestures
        let bothPinch = current["Left"] == "pinch" && current["Right"] == "pinch"
        let bothL = current["Left"] == "L" && current["Right"] == "L"

        if bothPinch, let left = handBySide["Left"], let right = handBySide["Right"] {
            handleZoom(left, right)
        } else {
            zoomBase = nil
        }
        if bothL { handleScreenshot(now: now) } else { screenshotFired = false }

        // 3. One-hand gestures
        for (side, hand) in handBySide {
            let pose = current[side] ?? "other"

            if side == "Right", airMouseOn, !bothL, !bothPinch, handleMouse(hand, pose: pose, now: now) {
                continue   // this hand is the mouse right now
            }
            if bothPinch {
                pinchY0 = nil
                pinchX0 = nil
                pinchAxis = nil
                brightY0 = nil
            } else {
                handlePinch(hand, side: side, pose: pose)
            }
            handleFist(side: side, pose: pose, now: now)
            handleThumbs(side: side, pose: pose, now: now)
            if side == "Left" && !bothL { handleDesktops(hand, side: side, pose: pose, now: now) }
            if side == "Right" { handleScroll(hand, pose: pose) }
            handleSwipe(hand, side: side, pose: pose, now: now)
        }

        // Let go of the mouse button if the mouse hand is gone
        if handBySide["Right"] == nil || !airMouseOn || bothPinch || bothL {
            releaseMouse()
            pinchHeld = false
            pinchFrames = 0
            openFrames = 0
        }

        // App switcher stays open while you hold two fingers up
        if cmdHeld {
            if current.values.contains("fist") {
                // Cancel: Esc closes the switcher without switching
                tap(KEY_ESC, flags: .maskCommand)
                key(KEY_CMD, down: false)
                cmdHeld = false
                for (side, pose) in current where pose == "fist" {
                    holdFired[side] = true   // don't also play/pause with this fist
                }
                status = "App switch cancelled"
            } else if !current.values.contains("two") || now.timeIntervalSince(lastAppSwipe) > 5.0 {
                key(KEY_CMD, down: false)   // lowered your hand: select the highlighted app
                cmdHeld = false
                status = "App selected"
            }
        }

        poses = current
    }

    // MARK: - Holding still

    private func trackHold(side: String, pose: String, hand: HandInfo, now: Date) {
        guard let palm = hand.joints[.middleMCP] else { return }
        if holdPose[side] != pose {
            holdPose[side] = pose
            holdStart[side] = now
            holdAnchor[side] = palm
            holdFired[side] = false
        } else if let anchor = holdAnchor[side], dist(palm, anchor) > 0.04 {
            holdStart[side] = now   // hand moved: start timing again
            holdAnchor[side] = palm
        }
    }

    private func heldStill(_ side: String, for seconds: TimeInterval, now: Date) -> Bool {
        guard holdFired[side] != true, let start = holdStart[side] else { return false }
        return now.timeIntervalSince(start) >= seconds
    }

    // MARK: - Air mouse

    /// Thumb-to-index gap divided by hand size (nil if joints are missing)
    private func pinchRatio(_ hand: HandInfo) -> CGFloat? {
        guard let wrist = hand.joints[.wrist], let mcp = hand.joints[.middleMCP],
              let thumb = hand.joints[.thumbTip], let index = hand.joints[.indexTip] else { return nil }
        let size = dist(wrist, mcp)
        return size > 0 ? dist(thumb, index) / size : nil
    }

    /// Returns true while this hand is acting as the mouse.
    private func handleMouse(_ hand: HandInfo, pose: String, now: Date) -> Bool {
        let pointing = pose == "point" || pose == "L"
        let recentlyPointed = now.timeIntervalSince(lastPointTime) < 0.6
        let ratio = pinchRatio(hand)

        // Raw pinch with hysteresis: 2 frames in a row to press, 2 to release
        if let r = ratio {
            if r < pinchOn { pinchFrames += 1; openFrames = 0 }
            else if r > pinchOff { openFrames += 1; pinchFrames = 0 }
        }
        if !pinchHeld && pinchFrames >= 2 && (pointing || recentlyPointed) { pinchHeld = true }
        if pinchHeld && openFrames >= 2 { pinchHeld = false }

        // Stay in mouse mode while pointing, pinching to click, or just after a click
        // (so the pinch doesn't turn into a volume change)
        let active = pointing || pinchHeld || (pose == "pinch" && recentlyPointed)
        guard active, let knuckle = hand.joints[.indexMCP] else {
            releaseMouse()
            pinchHeld = false
            pinchFrames = 0
            openFrames = 0
            cursor = nil
            filterX.reset()
            filterY.reset()
            return false
        }
        if pointing && !pinchHeld { lastPointTime = now }

        // The middle 80% of the camera view covers the whole screen (mirrored, like a selfie).
        // Bigger area = calmer cursor. Try 0.05 / 0.9 for even calmer.
        let screen = CGDisplayBounds(CGMainDisplayID())
        let nx = min(max(((1 - knuckle.x) - 0.1) / 0.8, 0), 1)
        let ny = min(max((knuckle.y - 0.1) / 0.8, 0), 1)
        let target = CGPoint(x: screen.minX + nx * screen.width, y: screen.minY + ny * screen.height)

        // One Euro filter on each axis, using real timestamps so it still works
        // when the camera drops to a lower frame rate
        let t = now.timeIntervalSinceReferenceDate
        let smoothed = CGPoint(x: filterX.filter(Double(target.x), at: t),
                               y: filterY.filter(Double(target.y), at: t))

        var out = smoothed
        if pinchHeld {
            if !mouseDown {
                // Press exactly where the cursor was before the fingers started closing
                var p = cursor ?? smoothed
                // Uses the double-click speed from System Settings
                if let last = lastClickPoint,
                   now.timeIntervalSince(lastClickTime) < NSEvent.doubleClickInterval,
                   dist(p, last) < 15 {
                    clickCount = min(clickCount + 1, 3)
                    p = last   // snap to the first click so the clicks line up exactly
                } else {
                    clickCount = 1
                }
                mouseButton(down: true, at: p, clickCount: clickCount)
                mouseDown = true
                pressPoint = p
                dragging = false
                lastClickTime = now
                lastClickPoint = p
                status = ["Click", "Double click", "Triple click"][clickCount - 1]
            }
            // Stay put for a click; only start dragging after a clear move
            if !dragging, let pp = pressPoint, dist(smoothed, pp) > 25 {
                dragging = true
                lastClickPoint = nil   // a drag never starts a double click
                status = "Drag"
            }
            out = dragging ? smoothed : (pressPoint ?? smoothed)
        } else {
            releaseMouse()
            // Fingers closing toward a pinch: hold the cursor still so the click lands on target
            if let r = ratio, r < 0.6, let c = cursor { out = c }
            if pointing { status = "Mouse" }
        }
        cursor = out

        // Ignore tiny jitter under 3 pixels
        if lastPosted == nil || dist(out, lastPosted!) > 3 {
            moveMouse(to: out, dragging: mouseDown)
            lastPosted = out
        }
        return true
    }

    private func releaseMouse() {
        guard mouseDown else { return }
        mouseButton(down: false, at: cursor ?? lastPosted ?? .zero, clickCount: clickCount)
        mouseDown = false
        pressPoint = nil
        dragging = false
    }

    // MARK: - Pinch: volume, song scrubbing, brightness
    //
    // Right hand: pinch, then move up/down for volume or left/right to scrub through the song.
    // The first clear movement picks the direction, and it stays locked until you let go,
    // so changing volume never skips the song by accident.

    private func handlePinch(_ hand: HandInfo, side: String, pose: String) {
        guard pose == "pinch",
              let thumb = hand.joints[.thumbTip], let index = hand.joints[.indexTip] else {
            if side == "Right" {
                pinchY0 = nil
                pinchX0 = nil
                pinchAxis = nil
                seekApp = nil
            } else {
                brightY0 = nil
            }
            return
        }
        let y = (thumb.y + index.y) / 2   // smaller y = higher
        let x = (thumb.x + index.x) / 2

        if side == "Right" {
            if pinchY0 == nil {
                pinchY0 = y
                pinchX0 = x
                pinchAxis = nil
                seekSteps = 0
                pinchBase = getVolume()
                lastVolume = pinchBase
                // Check in the background whether Spotify or Music is playing
                DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                    let app = playingMusicApp()
                    DispatchQueue.main.async {
                        if self?.pinchY0 != nil { self?.seekApp = app }
                    }
                }
            }
            guard let y0 = pinchY0, let x0 = pinchX0 else { return }
            let dy = y0 - y   // positive = hand moved up
            let dx = x0 - x   // positive = hand moved to YOUR right (the camera image is not mirrored)

            if pinchAxis == nil, max(abs(dx), abs(dy)) > 0.04 {
                pinchAxis = abs(dx) > abs(dy) ? "seek" : "volume"
            }

            if pinchAxis == "volume" {
                let volume = max(0, min(100, pinchBase + Int(dy * 200)))
                if abs(volume - lastVolume) >= 2 {
                    setVolume(volume)
                    lastVolume = volume
                    status = "Volume \(volume)"
                }
            } else if pinchAxis == "seek" {
                // One step per 6% of the camera width.
                //   Spotify or Music playing: 10 s per step (works with the player in the background)
                //   Anything else (YouTube, QuickTime...): left/right arrow key to the app in front
                let target = Int(dx / 0.06)
                while seekSteps != target {
                    let forward = target > seekSteps
                    seekSteps += forward ? 1 : -1
                    if let app = seekApp {
                        seekMusic(app, by: forward ? seekStep : -seekStep)
                    } else {
                        tap(forward ? KEY_RIGHT : KEY_LEFT)
                    }
                }
                if seekApp != nil {
                    let total = seekSteps * seekStep
                    status = total >= 0 ? "Song +\(total)s" : "Song \(total)s"
                } else {
                    status = seekSteps >= 0 ? "Forward \(seekSteps)" : "Back \(-seekSteps)"
                }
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

    // MARK: - Zoom: both hands pinching

    private func handleZoom(_ left: HandInfo, _ right: HandInfo) {
        guard let lt = left.joints[.thumbTip], let li = left.joints[.indexTip],
              let rt = right.joints[.thumbTip], let ri = right.joints[.indexTip] else { return }
        let gap = dist(midpoint(lt, li), midpoint(rt, ri))
        guard let base = zoomBase else {
            zoomBase = gap
            return
        }
        if gap > base * 1.15 {
            tap(KEY_EQUAL, flags: .maskCommand)
            zoomBase = gap
            status = "Zoom in"
        } else if gap < base * 0.87 {
            tap(KEY_MINUS, flags: .maskCommand)
            zoomBase = gap
            status = "Zoom out"
        }
    }

    // MARK: - Fist: hold still for play/pause

    private func handleFist(side: String, pose: String, now: Date) {
        guard pose == "fist", now > quietUntil, heldStill(side, for: 0.6, now: now) else { return }
        mediaKey(NX_PLAY)
        holdFired[side] = true
        status = "Play / pause"
    }

    // MARK: - Thumbs: mute / unmute

    private func handleThumbs(side: String, pose: String, now: Date) {
        guard pose == "thumbsUp" || pose == "thumbsDown", heldStill(side, for: 0.4, now: now) else { return }
        setMuted(pose == "thumbsDown")
        holdFired[side] = true
        status = pose == "thumbsDown" ? "Muted" : "Unmuted"
    }

    // MARK: - Desktops: left hand holds up 1-4 fingers

    private func handleDesktops(_ hand: HandInfo, side: String, pose: String, now: Date) {
        let number: Int?
        switch pose {
        case "point", "L": number = 1
        case "two": number = 2
        case "three": number = 3
        case "four": number = 4
        default: number = nil
        }
        guard let number, !cmdHeld,
              now.timeIntervalSince(lastScrollTime) > 2,   // not right after scrolling
              let palm = hand.joints[.middleMCP],
              palm.x > 0.5,                                // on your left side of the frame (flip to < if it never fires)
              heldStill(side, for: 1.0, now: now) else { return }
        tap(KEY_DIGITS[number - 1], flags: .maskControl)   // Ctrl+1...4
        holdFired[side] = true
        status = "Desktop \(number)"
    }

    // MARK: - Screenshot: both hands make an L

    private func handleScreenshot(now: Date) {
        guard !screenshotFired,
              heldStill("Left", for: 0.5, now: now), heldStill("Right", for: 0.5, now: now) else { return }
        tap(KEY_3, flags: [.maskCommand, .maskShift])   // Cmd+Shift+3
        screenshotFired = true
        status = "Screenshot"
    }

    // MARK: - Scroll: right hand, two fingers, move up or down
    //
    // 1. The palm height goes through a One Euro filter (no jitter, little lag).
    // 2. Faster hand movement scrolls further per centimeter (acceleration, like a trackpad).
    // 3. Each camera frame's scroll is spread over 60 small steps per second instead of
    //    one jump per frame, so it looks smooth even though the camera runs at 15 fps.
    // 4. Flick and drop your fingers mid-move and it keeps gliding, then slows (momentum).
    //    Starting a new scroll, pinching, or making a fist stops the glide.

    private func handleScroll(_ hand: HandInfo, pose: String) {
        // End right away when your fingers fold, instead of waiting for the 6-frame pose check,
        // so lowering your hand after scrolling doesn't scroll more
        let stillTwo = rawPose["Right"] == "two"
        guard pose == "two", stillTwo, !cmdHeld, let palm = hand.joints[.middleMCP] else {
            endScroll(fling: true)
            if pose == "pinch" || pose == "fist" { stopMomentum() }
            return
        }

        let t = Date().timeIntervalSinceReferenceDate
        let y = scrollFilter.filter(Double(palm.y), at: t)
        let x = Double(palm.x)
        defer {
            lastScrollY = y
            lastScrollX = x
            lastScrollT = t
        }
        guard let ly = lastScrollY, let lx = lastScrollX, let lt = lastScrollT, t > lt else {
            // Scroll just started: cancel any glide still running
            scrolling = true
            stopMomentum()
            return
        }

        let dt = t - lt
        let dy = y - ly
        let dx = x - lx
        guard abs(dy) > 0.001, abs(dy) > abs(dx) else {
            scrollVelocity *= 0.5   // hand paused: don't fling from an old speed
            return
        }

        // Speed in camera-heights per second. Slow = precise, fast = covers more ground.
        let speed = abs(dy) / dt
        let gain = scrollGain * min(1 + speed * 1.5, 4)
        let pixels = dy * gain   // positive = hand moving down (inverted, as you set it)

        pendingScroll += pixels
        scrollVelocity = scrollVelocity * 0.6 + (pixels / dt) * 0.4
        lastScrollTime = Date()
        status = "Scroll"
        startScrollTimer()
    }

    private func endScroll(fling: Bool) {
        guard scrolling else { return }
        scrolling = false
        if fling && abs(scrollVelocity) > 300 {
            momentum = max(min(scrollVelocity, 6000), -6000)
            startScrollTimer()
        }
        scrollVelocity = 0
        lastScrollY = nil
        lastScrollX = nil
        lastScrollT = nil
        scrollFilter.reset()
    }

    private func stopMomentum() {
        momentum = 0
    }

    private func stopScroll() {
        endScroll(fling: false)
        pendingScroll = 0
        momentum = 0
        scrollRemainder = 0
        scrollTimer?.invalidate()
        scrollTimer = nil
    }

    // Runs only while there's scrolling left to do, then switches itself off
    private func startScrollTimer() {
        guard scrollTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            self?.scrollTick()
        }
        RunLoop.main.add(timer, forMode: .common)
        scrollTimer = timer
    }

    private func scrollTick() {
        // Ease out the queued scroll: 30% of what's left each tick
        let step = pendingScroll * 0.3
        pendingScroll -= step

        var total = step + momentum / 60
        momentum *= 0.95
        if abs(momentum) < 30 { momentum = 0 }

        // Keep fractions of a pixel for the next tick so slow scrolls still move
        total += scrollRemainder
        let whole = total.rounded(.towardZero)
        scrollRemainder = total - whole
        if whole != 0 { scroll(Int32(whole)) }

        if abs(pendingScroll) < 0.5 && momentum == 0 {
            pendingScroll = 0
            scrollRemainder = 0
            scrollTimer?.invalidate()
            scrollTimer = nil
        }
    }

    // MARK: - Swipes

    private func handleSwipe(_ hand: HandInfo, side: String, pose: String, now: Date) {
        if pose != swipePose[side] {
            history[side] = []
            swipePose[side] = pose
        }
        guard ["palm", "four", "two", "three"].contains(pose), now > quietUntil,
              let palm = hand.joints[.middleMCP] else { return }

        var h = history[side] ?? []
        h.append((now, palm.x, palm.y))
        h.removeAll { now.timeIntervalSince($0.t) > 0.35 }
        history[side] = h
        guard h.count >= 2, now.timeIntervalSince(lastSwipe) > 0.7 else { return }

        // The camera image isn't mirrored, so flip x to get screen direction
        let dx = -(h.last!.x - h.first!.x)
        let dy = h.last!.y - h.first!.y

        var swipe: String?
        if abs(dx) > 0.18 && abs(dx) > 2 * abs(dy) {
            swipe = dx > 0 ? "right" : "left"
        } else if dy < -0.18 && abs(dy) > 2 * abs(dx) {
            swipe = "up"
        } else if dy > 0.18 && abs(dy) > 2 * abs(dx) && h.last!.y < 0.8 {
            swipe = "down"   // must stay in frame, so just lowering your hand doesn't count
        }
        guard let swipe else { return }

        lastSwipe = now
        history[side] = []
        let flatHand = pose == "palm" || pose == "four"

        if flatHand && swipe == "up" {
            tap(KEY_UP, flags: .maskControl)
            status = "Mission Control"
        } else if flatHand && swipe == "down" {
            tap(KEY_M, flags: .maskCommand)
            status = "Minimize window"
        } else if flatHand {
            tap(KEY_TAB, flags: swipe == "right" ? .maskControl : [.maskControl, .maskShift])
            status = "Tab \(swipe)"
        } else if pose == "two" && (swipe == "left" || swipe == "right") {
            if !cmdHeld {
                key(KEY_CMD, down: true, flags: .maskCommand)
                cmdHeld = true
            }
            tap(KEY_TAB, flags: swipe == "right" ? .maskCommand : [.maskCommand, .maskShift])
            lastAppSwipe = now
            status = "App \(swipe)"
        } else if pose == "three" && (swipe == "left" || swipe == "right") {
            mediaKey(swipe == "right" ? NX_NEXT : NX_PREVIOUS)
            status = "Track \(swipe)"
        }
    }
}
