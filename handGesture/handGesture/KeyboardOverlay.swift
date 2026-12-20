import SwiftUI
import AppKit

// A floating keyboard at the bottom of the screen that mirrors your desk typing:
// dots for your fingertips, keys that light up as you press them, and the last few
// characters you typed. It shows up in screen shares and recordings, so people can
// watch you type. Clicks go straight through it and it never takes focus.
final class KeyboardOverlay {
    private let panel: NSPanel
    private static let size = NSSize(width: 720, height: 300)

    init(keyboard: DeskKeyboard) {
        panel = NSPanel(contentRect: NSRect(origin: .zero, size: Self.size),
                        styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.contentView = NSHostingView(rootView: OverlayKeyboardView(keyboard: keyboard))
    }

    func show() {
        // Bottom middle of whichever screen the cursor is on
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        if let area = screen?.visibleFrame {
            panel.setFrame(NSRect(x: area.midX - Self.size.width / 2, y: area.minY + 24,
                                  width: Self.size.width, height: Self.size.height), display: true)
        }
        panel.orderFrontRegardless()
    }

    func hide() {
        panel.orderOut(nil)
    }
}

struct OverlayKeyboardView: View {
    @ObservedObject var keyboard: DeskKeyboard

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Text(keyboard.typed.isEmpty ? " " : keyboard.typed)
                    .font(.system(size: 20, weight: .medium, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.head)
                Spacer()
                Text(keyboard.status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            .foregroundStyle(.white)

            // Redraw often enough for key flashes to fade smoothly
            TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
                Canvas { gc, size in
                    draw(in: &gc, size: size, now: context.date)
                }
            }
        }
        .padding(14)
        .background(.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 16))
    }

    private func draw(in gc: inout GraphicsContext, size: CGSize, now: Date) {
        let bounds = DeskLayout.bounds
        let scale = min(size.width / bounds.width, size.height / bounds.height)
        let xOffset = (size.width - bounds.width * scale) / 2
        func toView(_ p: CGPoint) -> CGPoint {
            CGPoint(x: (p.x - bounds.minX) * scale + xOffset, y: (p.y - bounds.minY) * scale)
        }

        for key in DeskLayout.keys {
            let origin = toView(key.rect.origin)
            let rect = CGRect(x: origin.x, y: origin.y,
                              width: key.rect.width * scale, height: key.rect.height * scale)
                .insetBy(dx: 2.5, dy: 2.5)

            // A pressed key glows, then fades over 0.35 s
            var glow = 0.0
            if let pressed = keyboard.lit[key.label] {
                glow = max(0, 1 - now.timeIntervalSince(pressed) / 0.35)
            }
            if case .shift = key.output, keyboard.shiftOn { glow = max(glow, 0.6) }

            let shape = RoundedRectangle(cornerRadius: 6).path(in: rect)
            gc.fill(shape, with: .color(Color(white: 0.22).mix(with: .green, by: glow)))
            gc.stroke(shape, with: .color(.white.opacity(0.15)), lineWidth: 1)

            let isHome = key.label == "F" || key.label == "J"
            let label = Text(key.label)
                .font(.system(size: key.label.count > 1 ? 13 : 17, weight: isHome ? .bold : .medium))
                .foregroundStyle(glow > 0.3 ? Color.black : Color.white)
            gc.draw(label, at: CGPoint(x: rect.midX, y: rect.midY))
        }

        // Fingertips
        if keyboard.calibrated {
            for tip in keyboard.fingertips {
                let p = toView(tip)
                let dot = CGRect(x: p.x - 6, y: p.y - 6, width: 12, height: 12)
                gc.fill(Circle().path(in: dot), with: .color(.cyan.opacity(0.85)))
            }
        }
    }
}
