import AppKit

// Media and brightness key codes
let NX_PLAY: Int32 = 16, NX_NEXT: Int32 = 17, NX_PREVIOUS: Int32 = 18
let NX_BRIGHTNESS_UP: Int32 = 2, NX_BRIGHTNESS_DOWN: Int32 = 3

// Keyboard key codes
let KEY_TAB: CGKeyCode = 48, KEY_UP: CGKeyCode = 126, KEY_CMD: CGKeyCode = 55, KEY_ESC: CGKeyCode = 53
let KEY_LEFT: CGKeyCode = 123, KEY_RIGHT: CGKeyCode = 124
let KEY_M: CGKeyCode = 46, KEY_Q: CGKeyCode = 12
let KEY_EQUAL: CGKeyCode = 24, KEY_MINUS: CGKeyCode = 27, KEY_3: CGKeyCode = 20
let KEY_DIGITS: [CGKeyCode] = [18, 19, 20, 21]   // 1, 2, 3, 4

// MARK: - Keyboard and media keys

func mediaKey(_ key: Int32) {
    for down in [true, false] {
        let state = down ? 0xA : 0xB
        let event = NSEvent.otherEvent(
            with: .systemDefined, location: .zero,
            modifierFlags: NSEvent.ModifierFlags(rawValue: UInt(state << 8)),
            timestamp: 0, windowNumber: 0, context: nil,
            subtype: 8, data1: (Int(key) << 16) | (state << 8), data2: -1)
        event?.cgEvent?.post(tap: .cghidEventTap)
    }
}

func key(_ code: CGKeyCode, down: Bool, flags: CGEventFlags = []) {
    let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
    event?.flags = flags
    event?.post(tap: .cghidEventTap)
}

func tap(_ code: CGKeyCode, flags: CGEventFlags = []) {
    key(code, down: true, flags: flags)
    key(code, down: false, flags: flags)
}

// MARK: - Mouse and scrolling

func moveMouse(to point: CGPoint, dragging: Bool) {
    CGEvent(mouseEventSource: nil, mouseType: dragging ? .leftMouseDragged : .mouseMoved,
            mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
}

func mouseButton(down: Bool, at point: CGPoint) {
    CGEvent(mouseEventSource: nil, mouseType: down ? .leftMouseDown : .leftMouseUp,
            mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
}

func scroll(_ pixels: Int32) {
    CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
            wheel1: pixels, wheel2: 0, wheel3: 0)?.post(tap: .cghidEventTap)
}

// MARK: - System

func lockScreen() {
    tap(KEY_Q, flags: [.maskCommand, .maskControl])   // Ctrl+Cmd+Q
}

// MARK: - AppleScript (volume, mute, music)

@discardableResult
func runAppleScript(_ source: String, wait: Bool = true) -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    process.arguments = ["-e", source]
    let pipe = Pipe()
    if wait { process.standardOutput = pipe }
    do { try process.run() } catch { return "" }
    guard wait else { return "" }   // fire and forget, so the camera never stutters
    process.waitUntilExit()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
}

func getVolume() -> Int {
    Int(runAppleScript("output volume of (get volume settings)")) ?? 50
}

func setVolume(_ level: Int) {
    runAppleScript("set volume output volume \(level)", wait: false)
}

func setMuted(_ muted: Bool) {
    runAppleScript("set volume output muted \(muted)", wait: false)
}

private let musicApps = [("com.spotify.client", "Spotify"), ("com.apple.Music", "Music")]

/// Pauses Spotify or Apple Music if one is playing. Returns the app it paused, or nil.
func pauseMusicIfPlaying() -> String? {
    for (bundleID, name) in musicApps
    where !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty {
        let result = runAppleScript("""
            tell application "\(name)"
                if player state is playing then
                    pause
                    return "paused"
                end if
            end tell
            return "no"
            """)
        if result == "paused" { return name }
    }
    return nil
}

func resumeMusic(_ name: String) {
    runAppleScript("tell application \"\(name)\" to play", wait: false)
}
