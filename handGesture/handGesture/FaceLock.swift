import Foundation
import Vision
import CoreImage
import CoreML

// Recognizes the enrolled user's face with the SFace model (converted to Core ML) and finds
// their body, so only that person's hands can control the Mac.
final class FaceLock {
    let wristMatch: CGFloat = 0.08            // how close a hand's wrist must be to your body's wrist
    private let matchThreshold: Float = 0.40  // SFace cosine similarity needed to count as you
    private let checkEvery: TimeInterval = 1.0
    private let timeout: TimeInterval = 3.0
    private let samplesNeeded = 15

    // Off by default. Your choice is remembered between launches.
    var enabled = false {
        didSet { UserDefaults.standard.set(enabled, forKey: "faceLock") }
    }
    var onStatus: ((String) -> Void)?
    var onEnrolled: (() -> Void)?

    private var model: MLModel?
    private var inputName = "data"
    private var outputName = ""
    private let ciContext = CIContext()
    private let faceRequest = VNDetectFaceLandmarksRequest()
    let bodyRequest = VNDetectHumanBodyPoseRequest()

    private(set) var enrolled: [[Float]] = []
    private var enrolling: [[Float]]?
    private var lastSample = Date.distantPast

    private var myCenter: CGPoint?
    private var lastConfirmed = Date.distantPast
    private var lastCheck = Date.distantPast
    private var lastStatus = ""

    var isEnrolling: Bool { enrolling != nil }
    var isActive: Bool { enabled && !enrolled.isEmpty }

    // Your face data lives here on your Mac, never in the repo
    private static let saveURL = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("HandGesture/face-sface.bin")

    init() {
        loadModel()
        loadEnrollment()
        // Only on if you turned it on last time (and a face is enrolled)
        enabled = UserDefaults.standard.bool(forKey: "faceLock") && !enrolled.isEmpty
    }

    func startEnrolling() {
        enrolling = []
        report("Look at the camera and move your head slightly")
    }

    /// Call once per frame. Returns your body's wrist positions (0...1, top-left origin),
    /// or an empty list while locked or enrolling.
    func update(pixelBuffer: CVPixelBuffer, handler: VNImageRequestHandler, now: Date) -> [CGPoint] {
        if enrolling != nil {
            enroll(pixelBuffer: pixelBuffer, handler: handler, now: now)
            return []
        }

        // 1. Every second, compare every face in frame with yours
        if now.timeIntervalSince(lastCheck) > checkEvery {
            lastCheck = now
            try? handler.perform([faceRequest])
            var best = matchThreshold
            for face in faceRequest.results ?? [] {
                let center = CGPoint(x: face.boundingBox.midX, y: 1 - face.boundingBox.midY)
                guard let e = embedding(of: face, in: pixelBuffer) else { continue }
                let score = enrolled.map { dot($0, e) }.max() ?? 0
                print("Face match score: \(score) (need \(matchThreshold))")   // for tuning
                if score > best {
                    best = score
                    myCenter = center
                    lastConfirmed = now
                } else if let c = myCenter, distance(center, c) < 0.15 {
                    myCenter = nil   // someone else is where you were: lock immediately
                }
            }
        }

        guard let center = myCenter, now.timeIntervalSince(lastConfirmed) < timeout else {
            report("Locked: face not recognized")
            return []
        }

        // 2. Your body is the one whose nose is where your face is
        var bestDistance: CGFloat = 0.15
        var myBody: VNHumanBodyPoseObservation?
        var myNose: CGPoint?
        for body in bodyRequest.results ?? [] {
            guard let nose = point(body, .nose) else { continue }
            let d = distance(nose, center)
            if d < bestDistance {
                bestDistance = d
                myBody = body
                myNose = nose
            }
        }
        guard let body = myBody, let nose = myNose else {
            report("Locked: can't see your body")
            return []
        }
        myCenter = nose   // follow you between face checks
        report("Unlocked: recognized you")

        // 3. Only hands attached to these wrists count
        return [point(body, .leftWrist), point(body, .rightWrist)].compactMap { $0 }
    }

    // MARK: - Enrollment

    private func enroll(pixelBuffer: CVPixelBuffer, handler: VNImageRequestHandler, now: Date) {
        guard now.timeIntervalSince(lastSample) > 0.3 else { return }   // spread samples over angles
        try? handler.perform([faceRequest])
        let faces = faceRequest.results ?? []
        guard faces.count == 1 else {
            report(faces.isEmpty ? "No face found" : "Only one face in frame, please")
            return
        }
        guard let e = embedding(of: faces[0], in: pixelBuffer) else {
            report("Face model not loaded: check SFace.mlpackage is in the app")
            return
        }
        enrolling?.append(e)
        lastSample = now

        let count = enrolling?.count ?? 0
        report("Enrolling \(count)/\(samplesNeeded)")
        if count >= samplesNeeded {
            enrolled = enrolling ?? []
            enrolling = nil
            enabled = true   // you just enrolled, so switch it on
            save()
            report("Face saved")
            onEnrolled?()
        }
    }

    // MARK: - SFace embedding (same steps as OpenCV's alignCrop + feature)

    private func embedding(of face: VNFaceObservation, in pixelBuffer: CVPixelBuffer) -> [Float]? {
        guard let model, let lm = face.landmarks,
              let leftPupil = lm.leftPupil, let rightPupil = lm.rightPupil,
              let nose = lm.nose, let lips = lm.outerLips else { return nil }

        // Five landmark points, in Core Image coordinates (pixels, origin bottom-left)
        let size = CGSize(width: CVPixelBufferGetWidth(pixelBuffer), height: CVPixelBufferGetHeight(pixelBuffer))
        let eyes = (leftPupil.pointsInImage(imageSize: size) + rightPupil.pointsInImage(imageSize: size))
            .sorted { $0.x < $1.x }
        let nosePoints = nose.pointsInImage(imageSize: size)
        let lipPoints = lips.pointsInImage(imageSize: size)
        guard eyes.count >= 2, !nosePoints.isEmpty,
              let mouthLeft = lipPoints.min(by: { $0.x < $1.x }),
              let mouthRight = lipPoints.max(by: { $0.x < $1.x }) else { return nil }
        let noseCenter = CGPoint(x: nosePoints.map(\.x).reduce(0, +) / CGFloat(nosePoints.count),
                                 y: nosePoints.map(\.y).reduce(0, +) / CGFloat(nosePoints.count))

        // Where those points belong in SFace's standard 112x112 crop. Template y is flipped for Core Image.
        let template: [CGPoint] = [(38.2946, 51.6963), (73.5318, 51.5014), (56.0252, 71.7366),
                                   (41.5493, 92.3655), (70.7299, 92.2041)]
            .map { CGPoint(x: $0.0, y: 112 - $0.1) }
        let source = [eyes.first!, eyes.last!, noseCenter, mouthLeft, mouthRight]
        let crop = CGRect(x: 0, y: 0, width: 112, height: 112)
        let aligned = CIImage(cvPixelBuffer: pixelBuffer)
            .transformed(by: similarityTransform(from: source, to: template))
            .cropped(to: crop)
        guard let image = ciContext.createCGImage(aligned, from: crop) else { return nil }

        // Read the pixels
        var rgba = [UInt8](repeating: 0, count: 112 * 112 * 4)
        let drew = rgba.withUnsafeMutableBytes { buffer -> Bool in
            guard let ctx = CGContext(data: buffer.baseAddress, width: 112, height: 112,
                                      bitsPerComponent: 8, bytesPerRow: 112 * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(image, in: crop)
            return true
        }
        guard drew else { return nil }

        do {
            // SFace wants 1 x 3 x 112 x 112: all red values, then green, then blue, each 0...255
            let plane = 112 * 112
            let input = try MLMultiArray(shape: [1, 3, 112, 112], dataType: .float32)
            let values = input.dataPointer.bindMemory(to: Float.self, capacity: 3 * plane)
            for i in 0..<plane {
                values[i] = Float(rgba[i * 4])
                values[plane + i] = Float(rgba[i * 4 + 1])
                values[2 * plane + i] = Float(rgba[i * 4 + 2])
            }

            let features = try MLDictionaryFeatureProvider(
                dictionary: [inputName: MLFeatureValue(multiArray: input)])
            let output = try model.prediction(from: features)
            guard let result = output.featureValue(for: outputName)?.multiArrayValue else { return nil }
            let vector = (0..<result.count).map { result[$0].floatValue }
            return normalized(vector)
        } catch {
            print("SFace failed: \(error)")
            return nil
        }
    }

    // Best-fit rotation + scale + shift that maps one set of points onto another (least squares)
    private func similarityTransform(from src: [CGPoint], to dst: [CGPoint]) -> CGAffineTransform {
        let n = CGFloat(src.count)
        let srcMean = CGPoint(x: src.map(\.x).reduce(0, +) / n, y: src.map(\.y).reduce(0, +) / n)
        let dstMean = CGPoint(x: dst.map(\.x).reduce(0, +) / n, y: dst.map(\.y).reduce(0, +) / n)
        var dotSum: CGFloat = 0, crossSum: CGFloat = 0, variance: CGFloat = 0
        for (p, q) in zip(src, dst) {
            let a = CGPoint(x: p.x - srcMean.x, y: p.y - srcMean.y)
            let b = CGPoint(x: q.x - dstMean.x, y: q.y - dstMean.y)
            dotSum += a.x * b.x + a.y * b.y
            crossSum += a.x * b.y - a.y * b.x
            variance += a.x * a.x + a.y * a.y
        }
        guard variance > 0 else { return .identity }
        let cosPart = dotSum / variance     // scale * cos(angle)
        let sinPart = crossSum / variance   // scale * sin(angle)
        let tx = dstMean.x - (cosPart * srcMean.x - sinPart * srcMean.y)
        let ty = dstMean.y - (sinPart * srcMean.x + cosPart * srcMean.y)
        return CGAffineTransform(a: cosPart, b: sinPart, c: -sinPart, d: cosPart, tx: tx, ty: ty)
    }

    // MARK: - Helpers

    private func point(_ body: VNHumanBodyPoseObservation,
                       _ joint: VNHumanBodyPoseObservation.JointName) -> CGPoint? {
        guard let p = try? body.recognizedPoint(joint), p.confidence > 0.2 else { return nil }
        return CGPoint(x: p.location.x, y: 1 - p.location.y)
    }

    private func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }

    private func dot(_ a: [Float], _ b: [Float]) -> Float { zip(a, b).map(*).reduce(0, +) }

    private func normalized(_ v: [Float]) -> [Float] {
        let length = sqrt(v.map { $0 * $0 }.reduce(0, +))
        return length > 0 ? v.map { $0 / length } : v
    }

    private func report(_ text: String) {
        guard text != lastStatus else { return }
        lastStatus = text
        onStatus?(text)
    }

    private func loadModel() {
        // Xcode compiles SFace.mlpackage into SFace.mlmodelc inside the app
        guard let url = Bundle.main.url(forResource: "SFace", withExtension: "mlmodelc") else {
            print("SFace model missing: add SFace.mlpackage to the app target")
            return
        }
        do {
            let model = try MLModel(contentsOf: url)
            inputName = model.modelDescription.inputDescriptionsByName.keys.first ?? "data"
            outputName = model.modelDescription.outputDescriptionsByName.keys.first ?? ""
            self.model = model
        } catch {
            print("Could not load SFace: \(error)")
        }
    }

    // File layout: [vector length, then every sample's numbers]
    private func save() {
        guard let size = enrolled.first?.count else { return }
        let flat = [Float(size)] + enrolled.flatMap { $0 }
        let data = flat.withUnsafeBufferPointer { Data(buffer: $0) }
        try? FileManager.default.createDirectory(at: Self.saveURL.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        try? data.write(to: Self.saveURL)
    }

    private func loadEnrollment() {
        guard let data = try? Data(contentsOf: Self.saveURL) else { return }
        let flat = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        guard let first = flat.first, first > 0 else { return }
        let size = Int(first)
        let body = Array(flat.dropFirst())
        enrolled = stride(from: 0, to: body.count - size + 1, by: size).map { Array(body[$0..<$0 + size]) }
    }
}
