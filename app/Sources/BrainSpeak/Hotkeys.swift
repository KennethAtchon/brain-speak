import Carbon
import Foundation

/// System-wide shortcuts, Control-Option plus a key, through Carbon's hot-key API (no Accessibility
/// permission needed). A shortcut another app already holds is logged and left out.
@MainActor
final class Hotkeys {
    struct Binding {
        let keyCode: Int
        let key: String  // as the menu shows it
        let action: () -> Void
    }

    static let shared = Hotkeys()
    private var actions: [UInt32: () -> Void] = [:]
    private var references: [EventHotKeyRef] = []

    func register(_ bindings: [Binding]) {
        installHandler()
        for (index, binding) in bindings.enumerated() {
            let id = UInt32(index + 1)
            var reference: EventHotKeyRef?
            let status = RegisterEventHotKey(UInt32(binding.keyCode), UInt32(controlKey | optionKey), EventHotKeyID(signature: 0x4253_504B, id: id),
                                             GetApplicationEventTarget(), 0, &reference)
            if status == noErr, let reference {
                references.append(reference)
                actions[id] = binding.action
            } else {
                NSLog("Brain Speak: shortcut ⌃⌥%@ is unavailable (%d)", binding.key, status)
            }
        }
    }

    fileprivate func fire(_ id: UInt32) { actions[id]?() }

    private func installHandler() {
        var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &id)
            let key = id.id
            DispatchQueue.main.async { MainActor.assumeIsolated { Hotkeys.shared.fire(key) } }
            return noErr
        }, 1, &pressed, nil, nil)
    }
}
