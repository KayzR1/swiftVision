import SwiftUI
import AVFoundation
import Combine
import Vision
import AppKit
import IOKit.ps

struct HandInfo: Identifiable {
    let id = UUID()
    let joints: [VNHumanHandPoseObservation.JointName: CGPoint]   // 0...1, origin top-left
    let isLeft: Bool
    let isMine: Bool
    var points: [CGPoint] { Array(joints.values) }
}

final class Camera: NSObject, ObservableObject {
    let session = AVCaptureSession()
    private let output = AVCaptureVideoDataOutput()
    private let queue = DispatchQueue(label: "camera")

    @Published var hands: [HandInfo] = []
    @Published var isRunning = false          // camera is actually on
    @Published var wantsOn = true             // your "Gestures On" switch
    @Published var pauseReason: String?       // why it's paused even though you want it on
    @Published var faceStatus = ""
    @Published var faceLockOn = false
    @Published var hasEnrollment = false

    let engine = GestureEngine()
    let deskKeyboard = DeskKeyboard()
    private let faceLock = FaceLock()
    private let head = HeadTracker()
    private let hud = HUD()
    private var cancellables = Set<AnyCancellable>()
    private var configured = false

    /// Set by the menu panel. Hand dots are only sent to the screen while it's open.
    var previewVisible = false

    // Auto-pause
    private var screenLocked = false
    private var displayAsleep = false
    private var batteryPaused = false
    private var deskKeyboardOn = false   // typing on the desk: hand gestures step aside
    private var observers: [NSObjectProtocol] = []
    private var powerTimer: Timer?

    // Battery saving
    private var frameCount = 0
    private var lastHandSeen = Date.distantPast

    private let handRequest = VNDetectHumanHandPoseRequest()

    override init() {
        super.init()
        // Ask macOS for Accessibility permission (shows a prompt if not granted yet)
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)

        faceLockOn = faceLock.isActive
        hasEnrollment = !faceLock.enrolled.isEmpty
        faceLock.onStatus = { [weak self] text in
            DispatchQueue.main.async { self?.faceStatus = text }
        }
        faceLock.onEnrolled = { [weak self] in
            DispatchQueue.main.async {
                self?.hasEnrollment = true
                self?.faceLockOn = true
            }
        }
        head.onStatus = { [weak self] text in
            DispatchQueue.main.async { self?.engine.status = text }
        }

        // On-screen label: show each new status, except the constant "Mouse" while pointing
        engine.$status
            .removeDuplicates()
            .filter { !$0.isEmpty && $0 != "Mouse" }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] text in self?.hud.show(text) }
            .store(in: &cancellables)

        // While you type on the desk, hand gestures would fire by accident, so pause them
        deskKeyboard.onToggle = { [weak self] on in
            self?.deskKeyboardOn = on
            self?.updateRunning()
        }

        watchSystemEvents()
        checkPower()
        updateRunning()
    }

    // MARK: - On / off

    func start() {
        wantsOn = true
        updateRunning()
    }

    func stop() {
        wantsOn = false
        updateRunning()
    }

    // The camera runs only if you want it on AND nothing says to pause
    private func updateRunning() {
        let reason: String?
        if screenLocked {
            reason = "Paused: screen locked"
        } else if displayAsleep {
            reason = "Paused: display asleep"
        } else if batteryPaused {
            reason = "Paused: on battery power"
        } else if deskKeyboardOn {
            reason = "Paused: desk keyboard is on"
        } else {
            reason = nil
        }
        pauseReason = wantsOn ? reason : nil

        if wantsOn && reason == nil {
            startSession()
        } else {
            stopSession()
        }
    }

    private func startSession() {
        AVCaptureDevice.requestAccess(for: .video) { granted in
            guard granted else { print("Camera access denied"); return }
            self.queue.async {
                if !self.configured {
                    self.configure()
                    self.configured = true
                }
                guard !self.session.isRunning else { return }
                self.session.startRunning()
                DispatchQueue.main.async { self.isRunning = true }
            }
        }
    }

    private func stopSession() {
        queue.async {
            if self.session.isRunning { self.session.stopRunning() }   // camera light turns off
            DispatchQueue.main.async {
                self.isRunning = false
                self.hands = []
                self.engine.reset()
            }
        }
    }

    // MARK: - Auto-pause: screen lock, sleep, battery

    private func watchSystemEvents() {
        // Screen lock and unlock
        let distributed = DistributedNotificationCenter.default()
        observers.append(distributed.addObserver(forName: .init("com.apple.screenIsLocked"),
                                                 object: nil, queue: .main) { [weak self] _ in
            self?.screenLocked = true
            self?.updateRunning()
        })
        observers.append(distributed.addObserver(forName: .init("com.apple.screenIsUnlocked"),
                                                 object: nil, queue: .main) { [weak self] _ in
            self?.screenLocked = false
            self?.updateRunning()
        })

        // Display sleep and Mac sleep
        let workspace = NSWorkspace.shared.notificationCenter
        let sleepEvents: [(Notification.Name, Bool)] = [
            (NSWorkspace.screensDidSleepNotification, true),
            (NSWorkspace.screensDidWakeNotification, false),
            (NSWorkspace.willSleepNotification, true),
            (NSWorkspace.didWakeNotification, false),
        ]
        for (name, asleep) in sleepEvents {
            observers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.displayAsleep = asleep
                self?.updateRunning()
            })
        }

        // Check the power source every 30 seconds
        powerTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            self?.checkPower()
        }
    }

    /// Pauses on battery if that setting is on. Also called when you flip the setting.
    func checkPower() {
        let paused = UserDefaults.standard.bool(forKey: "pauseOnBattery") && Camera.onBattery()
        if paused != batteryPaused {
            batteryPaused = paused
            updateRunning()
        }
    }

    private static func onBattery() -> Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return false }
        return (type as String) == "Battery Power"
    }

    // MARK: - Face lock

    func enrollFace() {
        queue.async { self.faceLock.startEnrolling() }
    }

    func setFaceLock(_ on: Bool) {
        faceLockOn = on
        if !on { faceStatus = "Face lock off: anyone's hands work" }
        queue.async { self.faceLock.enabled = on }
    }

    // MARK: - Camera setup

    private func configure() {
        session.beginConfiguration()
        // Hand tracking doesn't need HD, 640x480 is plenty
        session.sessionPreset = .vga640x480
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else {
            print("No camera found")
            session.commitConfiguration()
            return
        }
        session.addInput(input)
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: queue)
        if session.canAddOutput(output) { session.addOutput(output) }
        session.commitConfiguration()

        // 15 frames per second is plenty for gestures and half the work of 30
        let supports15 = device.activeFormat.videoSupportedFrameRateRanges
            .contains { $0.minFrameRate <= 15 && $0.maxFrameRate >= 15 }
        if supports15, (try? device.lockForConfiguration()) != nil {
            device.activeVideoMinFrameDuration = CMTime(value: 1, timescale: 15)
            device.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: 15)
            device.unlockForConfiguration()
        }
    }
}

extension Camera: AVCaptureVideoDataOutputSampleBufferDelegate {
    // Runs for every camera frame
    nonisolated func captureOutput(_ output: AVCaptureOutput,
                                   didOutput sampleBuffer: CMSampleBuffer,
                                   from connection: AVCaptureConnection) {
        let now = Date()
        frameCount += 1

        // The longer no hands are seen, the fewer frames get checked.
        // Full speed while enrolling or while head-tilt scrolling is on.
        let enrolling = faceLock.isEnrolling
        let headScrollOn = UserDefaults.standard.bool(forKey: "headScroll")
        let sinceHand = now.timeIntervalSince(lastHandSeen)
        var every = 1
        if !enrolling && !headScrollOn {
            if sinceHand > 120 {
                every = 15      // deep idle: about 1 check per second
            } else if sinceHand > 3 {
                every = 5       // idle: about 3 checks per second
            }
        }
        if ProcessInfo.processInfo.isLowPowerModeEnabled {
            every = max(every, 2)   // Low Power Mode: at most half speed
        }
        if frameCount % every != 0 { return }

        let lockActive = faceLock.isActive || enrolling

        // 2 hands normally. With face lock on, look for 4 so other people's hands can be ignored.
        handRequest.maximumHandCount = lockActive ? 4 : 2
        var requests: [VNRequest] = [handRequest]
        // Body tracking every 3rd frame is plenty to follow you (it reuses the last result in between)
        if faceLock.isActive && frameCount % 3 == 0 {
            requests.append(faceLock.bodyRequest)
        }
        let handler = VNImageRequestHandler(cmSampleBuffer: sampleBuffer, orientation: .up)
        try? handler.perform(requests)

        // Head features (walk-away lock, look-away pause, head-tilt scroll)
        head.update(handler: handler, now: now)

        // Face lock decides whose hands count. nil = face lock off, every hand counts.
        var myWrists: [CGPoint]? = nil
        if lockActive, let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) {
            myWrists = faceLock.update(pixelBuffer: pixels, handler: handler, now: now)
        }
        let wristMatch = faceLock.wristMatch

        let found: [HandInfo] = (handRequest.results ?? []).map { hand in
            let all = (try? hand.recognizedPoints(.all)) ?? [:]
            var joints: [VNHumanHandPoseObservation.JointName: CGPoint] = [:]
            for (name, p) in all where p.confidence > 0.3 {
                // Vision's origin is bottom-left, so flip y. Mirroring happens in ContentView.
                joints[name] = CGPoint(x: p.location.x, y: 1 - p.location.y)
            }

            var isMine = true
            if let myWrists {
                isMine = joints[.wrist].map { w in
                    myWrists.contains { hypot(w.x - $0.x, w.y - $0.y) < wristMatch }
                } ?? false
            }
            return HandInfo(joints: joints, isLeft: hand.chirality == .left, isMine: isMine)
        }

        // A hand in view: back to full speed
        if !found.isEmpty { lastHandSeen = now }

        let showDots = previewVisible
        DispatchQueue.main.async {
            if showDots { self.hands = found }   // only redraw dots while the panel is open
            self.engine.process(found.filter { $0.isMine })
        }
    }
}

struct CameraPreview: NSViewRepresentable {
    let session: AVCaptureSession

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resize
        view.layer = layer
        view.wantsLayer = true
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
