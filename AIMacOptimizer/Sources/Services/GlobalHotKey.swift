import Carbon
import Combine
import Foundation

/// System-registered shortcut, without a global event monitor or Accessibility access.
final class GlobalHotKey: ObservableObject {
    static let shared = GlobalHotKey()
    static let defaultKeyCode = UInt32(kVK_ANSI_M)
    static let defaultModifiers = UInt32(controlKey | optionKey | cmdKey)
    static let shortcutDisplay = "⌃⌥⌘M"
    private static let defaultsKey = "openPopoverHotKeyEnabled"
    private static let signature: OSType = 0x41494D4F // AIMO

    @Published private(set) var enabled: Bool
    @Published private(set) var registrationError: OSStatus?
    private var handler: EventHandlerRef?
    private var hotKey: EventHotKeyRef?
    private var onPress: (() -> Void)?

    private init() {
        enabled = UserDefaults.standard.object(forKey: Self.defaultsKey) as? Bool ?? true
    }

    func start(onPress: @escaping () -> Void) {
        self.onPress = onPress
        updateRegistration()
    }

    func setEnabled(_ value: Bool) {
        enabled = value
        UserDefaults.standard.set(value, forKey: Self.defaultsKey)
        updateRegistration()
    }

    func stop() {
        unregister()
        onPress = nil
    }

    private func unregister() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let handler { RemoveEventHandler(handler) }
        hotKey = nil
        handler = nil
    }

    private func updateRegistration() {
        unregister()
        registrationError = nil
        guard enabled, onPress != nil else { return }

        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                      eventKind: UInt32(kEventHotKeyPressed))
        let context = Unmanaged.passUnretained(self).toOpaque()
        let target = GetApplicationEventTarget()
        let installStatus = InstallEventHandler(target, { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard status == noErr, id.signature == GlobalHotKey.signature, id.id == 1 else {
                return OSStatus(eventNotHandledErr)
            }
            let shortcut = Unmanaged<GlobalHotKey>.fromOpaque(context).takeUnretainedValue()
            DispatchQueue.main.async {
                if shortcut.enabled { shortcut.onPress?() }
            }
            return noErr
        }, 1, &eventType, context, &handler)
        guard installStatus == noErr else {
            registrationError = installStatus
            return
        }

        let id = EventHotKeyID(signature: Self.signature, id: 1)
        let status = RegisterEventHotKey(Self.defaultKeyCode, Self.defaultModifiers,
                                         id, target, UInt32(kEventHotKeyExclusive), &hotKey)
        if status != noErr {
            unregister()
            registrationError = status
        }
    }
}
