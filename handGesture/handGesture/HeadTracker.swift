import Foundation
import Vision
import AppKit

// Head-based features: walk-away lock, look-away pause, head-tilt scrolling.
// Runs on the camera thread. Each feature is switched on in the menu panel.
final class HeadTracker {
    var onStatus: ((String) -> Void)?

    private let faceRequest = VNDetectFaceRectanglesRequest()
    private var lastRun = Date.distantPast
    private var lastFaceSeen = Date()
    private var lockedWhileAway = false
    private var awaySince: Date?
    private var backSince: Date?
    private var triedPause = false
    private var pausedApp: String?
    private var pitchBaseline: Double?

    func update(handler: VNImageRequestHandler, now: Date) {
        let settings = UserDefaults.standard
        let walkAwayLock = settings.bool(forKey: "walkAwayLock")
        let lookAwayPause = settings.bool(forKey: "lookAwayPause")
        let headScroll = settings.bool(forKey: "headScroll")
        guard walkAwayLock || lookAwayPause || headScroll else {
            pitchBaseline = nil
            return
        }

        // Walk-away and look-away only need about 3 checks per second.
        // Head-tilt scrolling needs every frame to feel smooth.
        if !headScroll && now.timeIntervalSince(lastRun) < 0.3 { return }
        lastRun = now

        try? handler.perform([faceRequest])
        // The biggest face is the person closest to the screen
        let face = (faceRequest.results ?? []).max { $0.boundingBox.width < $1.boundingBox.width }
        let yaw = face?.yaw?.doubleValue ?? 0
        let facingScreen = face != nil && abs(yaw) < 0.5   // within about 30 degrees of straight on

        // Walk-away lock: no face for 15 seconds locks the Mac (once per absence)
        if face != nil {
            lastFaceSeen = now
            lockedWhileAway = false
        } else if walkAwayLock, !lockedWhileAway, now.timeIntervalSince(lastFaceSeen) > 15 {
            lockedWhileAway = true
            DispatchQueue.main.async { lockScreen() }
            onStatus?("Locked: you walked away")
        }

        // Look-away pause: pause music after 2 s looking away, resume when you look back
        if lookAwayPause {
            if facingScreen {
                awaySince = nil
                triedPause = false
                if let app = pausedApp {
                    if backSince == nil { backSince = now }
                    if now.timeIntervalSince(backSince!) > 0.7 {
                        resumeMusic(app)
                        pausedApp = nil
                        backSince = nil
                        onStatus?("Resumed \(app)")
                    }
                }
            } else {
                backSince = nil
                if awaySince == nil { awaySince = now }
                if !triedPause, now.timeIntervalSince(awaySince!) > 2 {
                    triedPause = true   // check once per look-away, not every frame
                    if let app = pauseMusicIfPlaying() {
                        pausedApp = app
                        onStatus?("Paused \(app): you looked away")
                    }
                }
            }
        }

        // Head-tilt scroll: tilt up or down past a small dead zone to scroll
        if headScroll, facingScreen, let pitch = face?.pitch?.doubleValue {
            if pitchBaseline == nil { pitchBaseline = pitch }
            let tilt = pitch - pitchBaseline!
            if abs(tilt) < 0.12 {
                pitchBaseline = pitchBaseline! * 0.98 + pitch * 0.02   // slowly follow your natural head position
            } else {
                let speed = Int32((abs(tilt) - 0.12) * 150) + 1
                let amount = tilt > 0 ? -speed : speed   // swap if it scrolls the wrong way
                DispatchQueue.main.async { scroll(amount) }
            }
        }
    }
}
