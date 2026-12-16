import AppKit
import Carbon

final class GlobalHotKey {
    static let shared = GlobalHotKey()
    private var reference: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var configured = false
    func register() {
        if let reference { UnregisterEventHotKey(reference); self.reference = nil }
        if !configured {
            var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, _, _ -> OSStatus in
                DispatchQueue.main.async { AppCoordinator.shared.pinClipboard() }
                return noErr
            }, 1, &event, nil, &handler)
            configured = true
        }
        let choice = UserDefaults.standard.string(forKey: "globalShortcut") ?? "optionCommandN"
        if choice == "off" { return }
        let key: UInt32 = choice == "controlOptionP" ? 35 : choice == "controlOptionV" ? 9 : 45
        let modifiers: UInt32 = choice == "optionCommandN" ? UInt32(cmdKey | optionKey) : UInt32(controlKey | optionKey)
        let status = RegisterEventHotKey(key, modifiers, EventHotKeyID(signature: 0x594C504E, id: 1), GetApplicationEventTarget(), 0, &reference)
        if status != noErr { DispatchQueue.main.async { AppCoordinator.shared.current?.notify("全局贴图快捷键被占用，可在设置中更换") } }
    }
}
