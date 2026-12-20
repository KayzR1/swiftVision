import SwiftUI
import ServiceManagement

@main
struct HandGestureApp: App {
    @StateObject private var camera = Camera()

    init() {
        UserDefaults.standard.register(defaults: ["airMouse": true, "showHUD": true])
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
    @AppStorage("showHUD") private var showHUD = true
    @AppStorage("headScroll") private var headScroll = false
    @AppStorage("lookAwayPause") private var lookAwayPause = false
    @AppStorage("walkAwayLock") private var walkAwayLock = false
    @AppStorage("pauseOnBattery") private var pauseOnBattery = false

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
                get: { camera.wantsOn },
                set: { $0 ? camera.start() : camera.stop() }
            ))
            if let reason = camera.pauseReason {
                Text(reason)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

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
            Toggle("Show gesture labels on screen", isOn: $showHUD)
            Text("Hold an open palm still for 2 seconds to pause or resume gestures.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Toggle("Air mouse (point to move, pinch to click)", isOn: $airMouse)
            Toggle("Scroll by tilting my head", isOn: $headScroll)
            Toggle("Pause music when I look away", isOn: $lookAwayPause)
            Toggle("Lock my Mac when I walk away", isOn: $walkAwayLock)

            Divider()

            DeskKeyboardControls(keyboard: camera.deskKeyboard)

            Divider()

            Text("Battery").font(.headline)
            Toggle("Pause gestures on battery power", isOn: $pauseOnBattery)
                .onChange(of: pauseOnBattery) { _, _ in camera.checkPower() }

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
        .onAppear { camera.previewVisible = true }
        .onDisappear { camera.previewVisible = false }
    }
}

struct DeskKeyboardControls: View {
    @ObservedObject var keyboard: DeskKeyboard

    var body: some View {
        Text("Desk Keyboard").font(.headline)
        Toggle("Type on my desk (iPhone Desk View)", isOn: Binding(
            get: { keyboard.isOn },
            set: { keyboard.setOn($0) }
        ))
        if keyboard.isOn {
            if !keyboard.status.isEmpty {
                Text(keyboard.status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Button("Recalibrate") { keyboard.recalibrate() }
                Button("Set Up Desk View") { keyboard.openDeskViewSetup() }
            }
        }
        Text("Rest both hands on the home row to start. Tap a finger to type, tap a thumb for space. Hand gestures pause while it's on.")
            .font(.caption)
            .foregroundStyle(.secondary)
    }
}
