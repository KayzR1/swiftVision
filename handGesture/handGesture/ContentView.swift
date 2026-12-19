import SwiftUI

struct ContentView: View {
    @ObservedObject var camera: Camera

    var body: some View {
        ZStack {
            CameraPreview(session: camera.session)
            GeometryReader { geo in
                ForEach(camera.hands) { hand in
                    ForEach(Array(hand.points.enumerated()), id: \.offset) { _, p in
                        Circle()
                            .fill(!hand.isMine ? Color.gray : (hand.isLeft ? Color.blue : Color.green))
                            .frame(width: 8, height: 8)
                            .position(x: p.x * geo.size.width, y: p.y * geo.size.height)
                    }
                }
            }
        }
        .scaleEffect(x: -1, y: 1)   // mirror video and dots together, like a selfie
        .overlay(alignment: .topLeading) {
            PoseLabel(engine: camera.engine)
        }
    }
}

struct PoseLabel: View {
    @ObservedObject var engine: GestureEngine

    var body: some View {
        VStack(alignment: .leading) {
            Text("Left: \(engine.poses["Left"] ?? "-")")
            Text("Right: \(engine.poses["Right"] ?? "-")")
            Text(engine.status)
        }
        .font(.system(size: 18, weight: .bold, design: .monospaced))
        .foregroundStyle(.green)
        .padding(12)
        .background(.black.opacity(0.5))
        .padding()
    }
}
