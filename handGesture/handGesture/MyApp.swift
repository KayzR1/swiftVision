import SwiftUI
import ServiceManagement

@main
struct HandGestureApp: App {
    @StateObject private var camera = Camera()

    var body: some Scene {
        MenuBarExtra {
            MenuPanel(camera: camera)
        } label: {
            Image(systemName: camera.isRunning ? "hand.raised.fill" : "hand.raised.slash")
        }
        .menuBarExtraStyle(.window)
    }
}

struct MenuPanel: View {
    @ObservedObject var camera: Camera
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ContentView(camera: camera)
                .frame(width: 400, height: 260)
                .clipShape(RoundedRectangle(cornerRadius: 8))

            if AXIsProcessTrusted() {
                Label("Accessibility: allowed", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } else {
                Label("Accessibility: NOT allowed, gestures can't press keys",
                      systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                Button("Open Accessibility Settings") {
                    NSWorkspace.shared.open(URL(string:
                        "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                }
            }

            Toggle("Gestures On", isOn: Binding(
                get: { camera.isRunning },
                set: { $0 ? camera.start() : camera.stop() }
            ))

            // Face lock
            Toggle("Face Lock (only my hands)", isOn: Binding(
                get: { camera.faceLockOn },
                set: { camera.setFaceLock($0) }
            ))
            .disabled(!camera.hasEnrollment)

            HStack {
                Button(camera.hasEnrollment ? "Re-enroll My Face" : "Enroll My Face") {
                    camera.enrollFace()
                }
                Text(camera.faceStatus)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Toggle("Launch at Login", isOn: Binding(
                get: { launchAtLogin },
                set: { on in
                    do {
                        if on { try SMAppService.mainApp.register() }
                        else { try SMAppService.mainApp.unregister() }
                        launchAtLogin = on
                    } catch {
                        print("Launch at login failed: \(error)")
                    }
                }
            ))

            Divider()

            Button("Quit Hand Gesture") { NSApp.terminate(nil) }
                .keyboardShortcut("q")
        }
        .padding()
    }
}
