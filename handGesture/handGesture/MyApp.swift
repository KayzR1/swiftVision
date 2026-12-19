import SwiftUI
import ServiceManagement

@main
struct HandGestureApp: App {
    @StateObject private var camera = Camera()

    init() {
        UserDefaults.standard.register(defaults: ["airMouse": true])
    }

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

    @AppStorage("airMouse") private var airMouse = true
    @AppStorage("headScroll") private var headScroll = false
    @AppStorage("lookAwayPause") private var lookAwayPause = false
    @AppStorage("walkAwayLock") private var walkAwayLock = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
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

            Divider()

            Text("Extras").font(.headline)
            Toggle("Air mouse (point to move, pinch to click)", isOn: $airMouse)
            Toggle("Scroll by tilting my head", isOn: $headScroll)
            Toggle("Pause music when I look away", isOn: $lookAwayPause)
            Toggle("Lock my Mac when I walk away", isOn: $walkAwayLock)

            Divider()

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

            Button("Quit Hand Gesture") { NSApp.terminate(nil) }
                .keyboardShortcut("q")
        }
        .padding()
    }
}
