import AppKit

// Media and brightness key codes (same numbers as Python)
let NX_PLAY: Int32 = 16, NX_NEXT: Int32 = 17, NX_PREVIOUS: Int32 = 18
let NX_BRIGHTNESS_UP: Int32 = 2, NX_BRIGHTNESS_DOWN: Int32 = 3

// Keyboard key codes
let KEY_TAB: CGKeyCode = 48, KEY_UP: CGKeyCode = 126, KEY_CMD: CGKeyCode = 55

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

func getVolume() -> Int {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    process.arguments = ["-e", "output volume of (get volume settings)"]
    let pipe = Pipe()
    process.standardOutput = pipe
    try? process.run()
    process.waitUntilExit()
    let text = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    return Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 50
}

func setVolume(_ level: Int) {
    let process = Process()   // don't wait, so the camera never stutters
    process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    process.arguments = ["-e", "set volume output volume \(level)"]
    try? process.run()
}
