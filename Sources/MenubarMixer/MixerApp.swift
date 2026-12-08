import AppKit
import SwiftUI

struct MixerApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @StateObject private var model = MixerModel()

    var body: some Scene {
        MenuBarExtra {
            PanelView(model: model)
        } label: {
            Image(nsImage: Self.menuBarIcon(muted: model.masterMuted))
        }
        .menuBarExtraStyle(.window)
    }

    /// Drawn at an explicit point size: a bare SF Symbol in a MenuBarExtra renders a size smaller than the system's own items.
    private static func menuBarIcon(muted: Bool) -> NSImage {
        let name = muted ? "speaker.slash.fill" : "slider.vertical.3"
        let config = NSImage.SymbolConfiguration(pointSize: 17, weight: .medium)
        let image = NSImage(systemSymbolName: name, accessibilityDescription: "Menubar Mixer")?.withSymbolConfiguration(config)
        image?.isTemplate = true
        return image ?? NSImage()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Opening the app again while it runs (Finder, Spotlight, Launchpad) shows the panel, so it stays reachable
    /// when macOS hides the menu bar icon behind the notch or a crowded menu bar.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard let model = MixerModel.current, !model.panelVisible else { return false }
        if StatusItem.isVisible {
            log("reopened: opening panel")
            StatusItem.click()
        } else {
            log("reopened: menu bar icon hidden, opening panel in its own window")
            FallbackPanel.show(model: model)
        }
        return false
    }
}

enum StatusItem {
    private static var window: NSWindow? {
        NSApp.windows.first { String(describing: type(of: $0)).contains("StatusBar") }
    }

    /// False when macOS hides the icon, behind the notch or because the menu bar is full.
    static var isVisible: Bool { window?.occlusionState.contains(.visible) ?? false }

    /// Clicks the MenuBarExtra's status item button, which toggles the panel. SwiftUI offers no API for this.
    @discardableResult
    static func click() -> Bool {
        func findButton(_ v: NSView) -> NSButton? {
            if let b = v as? NSButton { return b }
            for s in v.subviews { if let b = findButton(s) { return b } }
            return nil
        }
        guard let button = window?.contentView.flatMap(findButton) else { return false }
        button.performClick(nil)
        return true
    }
}
