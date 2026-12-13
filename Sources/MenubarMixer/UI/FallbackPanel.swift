import AppKit
import SwiftUI

/// The panel in a window of its own, pinned to the top-right corner. Used when the app is opened again while macOS
/// hides the menu bar icon (behind the notch or a crowded menu bar): a MenuBarExtra panel closes at once without a visible icon.
final class FallbackPanel: NSPanel {
    fileprivate static var shared: FallbackPanel?

    static func show(model: MixerModel) {
        let panel = shared ?? FallbackPanel(model: model)
        shared = panel
        NSApp.activate(ignoringOtherApps: true)
        panel.pinToCorner()
        panel.makeKeyAndOrderFront(nil)
    }

    private init(model: MixerModel) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: Theme.panelWidth, height: 400),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isFloatingPanel = true
        level = .statusBar
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        contentView = NSHostingView(rootView: PanelView(model: model)
            .modifier(MotionPreference())
            .background(PanelBackground())
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous)))
        // The hosting view resizes the window as the content grows (device list, more apps); keep the top edge in place.
        NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: self, queue: .main) { [weak self] _ in
            self?.pinToCorner()
        }
    }

    override var canBecomeKey: Bool { true }

    /// Clicking anywhere else closes it, like the menu bar panel.
    override func resignKey() {
        super.resignKey()
        orderOut(nil)
    }

    override func cancelOperation(_ sender: Any?) { orderOut(nil) }

    private func pinToCorner() {
        guard let area = (screen ?? NSScreen.main)?.visibleFrame else { return }
        let origin = NSPoint(x: area.maxX - frame.width - 8, y: area.maxY - frame.height - 6)
        if frame.origin != origin { setFrameOrigin(origin) }
    }
}

private struct PanelBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .popover
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

extension FallbackPanel {
    static var isShown: Bool { shared?.isVisible == true }
    static func hide() { shared?.orderOut(nil) }
}
