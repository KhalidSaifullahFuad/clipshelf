import Carbon

/// Global shortcuts through Carbon's RegisterEventHotKey: needs no Accessibility permission.
@MainActor
enum HotKeys {
    private static var actions: [UInt32: () -> Void] = [:]
    private static var installed = false

    static func register(id: UInt32, keyCode: UInt32, modifiers: UInt32, action: @escaping () -> Void) {
        if !installed {
            installed = true
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
                var hotKey = EventHotKeyID()
                GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                  nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKey)
                let id = hotKey.id
                MainActor.assumeIsolated { HotKeys.actions[id]?() }
                return noErr
            }, 1, &spec, nil, nil)
        }
        actions[id] = action
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(keyCode, modifiers, EventHotKeyID(signature: OSType(0x434C_5348), id: id),
                                         GetApplicationEventTarget(), 0, &ref)
        if status != noErr { NSLog("ClipShelf: hotkey \(id) not registered (\(status)); another app may own it") }
    }
}
