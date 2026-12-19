import AppKit

// A small label at the top of the screen showing what gesture just happened,
// like "Volume 40" or "Desktop 2". Fades out after a moment.
// Clicks go straight through it, and it never takes focus from the app you're using.
final class HUD {
    private let panel: NSPanel
    private let box = NSView()
    private let label = NSTextField(labelWithString: "")
    private var hideWork: DispatchWorkItem?

    init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 44),
                        styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]

        box.wantsLayer = true
        box.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.75).cgColor
        box.layer?.cornerRadius = 12

        label.font = .systemFont(ofSize: 18, weight: .semibold)
        label.textColor = .white
        label.alignment = .center
        box.addSubview(label)
        panel.contentView = box
    }

    func show(_ text: String) {
        guard UserDefaults.standard.bool(forKey: "showHUD") else { return }

        label.stringValue = text
        label.sizeToFit()
        let width = label.frame.width + 40
        let height: CGFloat = 44
        label.frame = NSRect(x: 20, y: (height - label.frame.height) / 2,
                             width: label.frame.width, height: label.frame.height)

        // Top middle of whichever screen the cursor is on
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        if let area = screen?.visibleFrame {
            panel.setFrame(NSRect(x: area.midX - width / 2, y: area.maxY - height - 40,
                                  width: width, height: height), display: true)
        }

        panel.alphaValue = 1
        panel.orderFrontRegardless()

        // Fade out 1.2 s after the last update
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let panel = self?.panel else { return }
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.3
                panel.animator().alphaValue = 0
            }, completionHandler: {
                if panel.alphaValue == 0 { panel.orderOut(nil) }
            })
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
    }
}
