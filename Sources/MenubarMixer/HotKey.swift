import AppKit
import Carbon.HIToolbox

/// The global keyboard shortcut (⌃⌥M) that opens or closes the panel from any app.
/// Carbon's hot key API needs no Accessibility permission, unlike a global event monitor.
final class HotKey {
    static let shared = HotKey()
    static let display = "⌃⌥M"

    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?

    func apply() {
        let wanted = MixerModel.current?.hotKeyEnabled ?? false
        if wanted, ref == nil { register() } else if !wanted, ref != nil { unregister() }
    }

    private func register() {
        if handler == nil {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
                DispatchQueue.main.async { PanelPresenter.toggle(reason: "shortcut") }
                return noErr
            }, 1, &spec, nil, &handler)
        }
        let id = EventHotKeyID(signature: OSType(0x4D4D_5852), id: 1) // 'MMXR'
        let status = RegisterEventHotKey(UInt32(kVK_ANSI_M), UInt32(controlKey | optionKey), id, GetApplicationEventTarget(), 0, &ref)
        log("global shortcut \(Self.display): \(status == noErr ? "registered" : "failed (\(status))")")
    }

    private func unregister() {
        if let ref { UnregisterEventHotKey(ref) }
        ref = nil
        log("global shortcut \(Self.display): off")
    }
}
