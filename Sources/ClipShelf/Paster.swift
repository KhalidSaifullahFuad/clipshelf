import AppKit
import Carbon

/// Puts a clip back on the pasteboard and, with Accessibility, sends ⌘V to the previous app.
@MainActor
enum Paster {
    /// Tags our own ⌘V so the paste stack ignores it.
    static let marker: Int64 = 0x434C_5348
    /// changeCount of our latest write, so the monitor doesn't record it as a new copy.
    private(set) static var lastWrite = -1

    static func isTrusted(prompt: Bool) -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        return AXIsProcessTrustedWithOptions([key: prompt] as CFDictionary)
    }

    static func write(_ clip: Clip, plainText: Bool) {
        let pb = NSPasteboard.general
        defer { lastWrite = pb.changeCount }
        pb.clearContents()
        if plainText, let text = clip.text {
            pb.setString(text, forType: .string)
            return
        }
        pb.writeObjects(clip.items.map { dict in
            let item = NSPasteboardItem()
            for (type, data) in dict { item.setData(data, forType: .init(type)) }
            return item
        })
    }

    /// Returns false when only copied (no Accessibility permission yet).
    @discardableResult
    static func paste(_ clip: Clip, plainText: Bool, into app: NSRunningApplication?) -> Bool {
        write(clip, plainText: plainText)
        guard isTrusted(prompt: true) else { return false }
        app?.activate()
        // Let the target's window become key again before the keystroke lands.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { postCommandV() }
        return true
    }

    static func postCommandV() {
        let v = keyCode(for: "v") ?? CGKeyCode(kVK_ANSI_V)
        let src = CGEventSource(stateID: .combinedSessionState)
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: src, virtualKey: v, keyDown: down)
            e?.flags = .maskCommand
            e?.setIntegerValueField(.eventSourceUserData, value: marker)
            e?.post(tap: .cghidEventTap)
        }
    }

    /// Virtual key code that types `char` on the current ASCII-capable layout (Dvorak, AZERTY, …).
    nonisolated static func keyCode(for char: Character) -> CGKeyCode? {
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let layoutData = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        return layoutData.withUnsafeBytes { buffer -> CGKeyCode? in
            guard let layout = buffer.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return nil }
            for code in 0..<128 {
                var dead: UInt32 = 0
                var length = 0
                var chars = [UniChar](repeating: 0, count: 4)
                let status = UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDown), 0,
                                            UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit),
                                            &dead, chars.count, &length, &chars)
                if status == noErr, length == 1, let scalar = Unicode.Scalar(chars[0]),
                   Character(scalar) == char { return CGKeyCode(code) }
            }
            return nil
        }
    }
}
