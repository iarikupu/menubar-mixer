import AppKit
import SwiftUI

struct MixerApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    /// `--mock [--many|--empty]` shows canned apps in the real panel, for checking the design with real glass.
    @StateObject private var model: MixerModel = {
        let args = CommandLine.arguments
        guard args.contains("--mock") else { return MixerModel() }
        let m = MixerModel.mock(many: args.contains("--many"))
        if args.contains("--empty") { m.setChannelsForSnapshot([]) }
        return m
    }()

    var body: some Scene {
        MenuBarExtra {
            PanelView(model: model).modifier(MotionPreference())
        } label: {
            Image(nsImage: Self.menuBarIcon(muted: model.masterMuted, scrolling: model.scrollFeedback))
        }
        .menuBarExtraStyle(.window)
    }

    /// Drawn at an explicit point size: a bare SF Symbol in a MenuBarExtra renders a size smaller than the system's own items.
    /// While you scroll on it, the icon becomes a speaker whose waves fill with the volume.
    private static func menuBarIcon(muted: Bool, scrolling volume: Float?) -> NSImage {
        let config = NSImage.SymbolConfiguration(pointSize: 17, weight: .medium)
        let image: NSImage?
        if let volume {
            image = NSImage(systemSymbolName: volume == 0 ? "speaker.slash.fill" : "speaker.wave.3.fill",
                            variableValue: Double(volume), accessibilityDescription: "Volume")
        } else {
            image = NSImage(systemSymbolName: muted ? "speaker.slash.fill" : "slider.vertical.3", accessibilityDescription: "Menubar Mixer")
        }
        let sized = image?.withSymbolConfiguration(config)
        sized?.isTemplate = true
        return sized ?? NSImage()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        StatusItem.installScrollToChangeVolume()
        HotKey.shared.apply()
    }

    /// Opening the app again while it runs (Finder, Spotlight, Launchpad) shows the panel, so it stays reachable
    /// when macOS hides the menu bar icon behind the notch or a crowded menu bar.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if MixerModel.current?.panelVisible != true { PanelPresenter.open(reason: "reopened") }
        return false
    }
}

/// Opens and closes the panel from outside the menu bar icon (reopening the app, the keyboard shortcut).
enum PanelPresenter {
    static func toggle(reason: String) {
        if MixerModel.current?.panelVisible == true { close() } else { open(reason: reason) }
    }

    static func open(reason: String) {
        guard let model = MixerModel.current else { return }
        if StatusItem.isVisible {
            log("\(reason): opening panel")
            NSApp.activate(ignoringOtherApps: true)
            StatusItem.click()
        } else {
            log("\(reason): menu bar icon hidden, opening panel in its own window")
            FallbackPanel.show(model: model)
        }
    }

    static func close() {
        if FallbackPanel.isShown { FallbackPanel.hide() } else { StatusItem.click() }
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

    private static var scrollMonitor: Any?

    /// Scrolling on the menu bar icon changes the system volume. Scroll events over our own status item
    /// window are delivered to this app, so a local monitor sees them without any extra permission.
    static func installScrollToChangeVolume() {
        guard scrollMonitor == nil else { return }
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            guard let w = event.window, String(describing: type(of: w)).contains("StatusBar"),
                  let model = MixerModel.current else { return event }
            // Trackpads report points (a slow swipe is ~200), wheels report notches: one notch is 1/16, like the volume keys.
            var step = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY * 0.003 : event.scrollingDeltaY * 0.0625
            // Natural scrolling flips the deltas; "fingers up" should always mean louder.
            if event.isDirectionInvertedFromDevice { step = -step }
            model.nudgeMasterVolume(by: Float(step))
            return nil
        }
    }
}
