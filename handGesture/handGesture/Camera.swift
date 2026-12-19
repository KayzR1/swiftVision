import SwiftUI
import AVFoundation
import Combine
import Vision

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
    @Published var isRunning = false
    @Published var faceStatus = ""
    @Published var faceLockOn = false
    @Published var hasEnrollment = false

    let engine = GestureEngine()
    private let faceLock = FaceLock()
    private let head = HeadTracker()
    private var configured = false

    private let handRequest: VNDetectHumanHandPoseRequest = {
        let request = VNDetectHumanHandPoseRequest()
        request.maximumHandCount = 4   // see everyone's hands, then keep only yours
        return request
    }()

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
        start()
    }

    func start() {
        AVCaptureDevice.requestAccess(for: .video) { granted in
            guard granted else { print("Camera access denied"); return }
            self.queue.async {
                if !self.configured {
                    self.configure()
                    self.configured = true
                }
                self.session.startRunning()
                DispatchQueue.main.async { self.isRunning = true }
            }
        }
    }

    func stop() {
        queue.async {
            self.session.stopRunning()
            DispatchQueue.main.async {
                self.isRunning = false
                self.hands = []
                self.engine.reset()
            }
        }
    }

    func enrollFace() {
        queue.async { self.faceLock.startEnrolling() }
    }

    func setFaceLock(_ on: Bool) {
        faceLockOn = on
        if !on { faceStatus = "Face lock off: anyone's hands work" }
        queue.async { self.faceLock.enabled = on }
    }

    private func configure() {
        session.beginConfiguration()
        session.sessionPreset = .high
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
    }
}

extension Camera: AVCaptureVideoDataOutputSampleBufferDelegate {
    // Runs for every camera frame
    nonisolated func captureOutput(_ output: AVCaptureOutput,
                                   didOutput sampleBuffer: CMSampleBuffer,
                                   from connection: AVCaptureConnection) {
        let now = Date()
        let lockActive = faceLock.isActive || faceLock.isEnrolling
        let handler = VNImageRequestHandler(cmSampleBuffer: sampleBuffer, orientation: .up)
        try? handler.perform(lockActive ? [handRequest, faceLock.bodyRequest] : [handRequest])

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

        DispatchQueue.main.async {
            self.hands = found
            self.engine.process(found.filter { $0.isMine })   // only your hands drive gestures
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
