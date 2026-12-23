import AppKit
import SwiftUI

/// While active, copies queue up and each ⌘V pastes the next one, first copied first.
/// An event tap swaps the pasteboard just before the app you're in receives the ⌘V. Needs Accessibility.
@MainActor
final class PasteStack {
    private(set) var isActive = false
    private(set) var queue: [Clip] = []
    /// Saves a copy the monitor hasn't picked up yet, so copy-then-paste in quick succession works.
    var flushPendingCopy: () -> Void = {}
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private let vKey = Int64(Paster.keyCode(for: "v") ?? 9)
    private lazy var hud: ShelfPanel = {
        let p = ShelfPanel()
        p.takesKey = false
        p.ignoresMouseEvents = true
        return p
    }()

    func toggle() { isActive ? stop() : start() }

    func start() {
        guard !isActive, Paster.isTrusted(prompt: true) else { return }
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                     eventsOfInterest: mask, callback: { _, type, event, info in
            let stack = Unmanaged<PasteStack>.fromOpaque(info!).takeUnretainedValue()
            MainActor.assumeIsolated { stack.handle(type, event) }
            return Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque())
        guard let port else { NSSound.beep(); return }
        tap = port
        source = CFMachPortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        queue = []
        isActive = true
        updateHUD()
    }

    func stop() {
        guard isActive else { return }
        isActive = false
        queue = []
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        source = nil
        tap = nil
        hud.orderOut(nil)
    }

    func add(_ clip: Clip) {
        guard isActive else { return }
        queue.append(clip)
        updateHUD()
    }

    func handle(_ type: CGEventType, _ event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return
        }
        guard type == .keyDown, isActive,
              event.getIntegerValueField(.keyboardEventKeycode) == vKey,
              event.flags.intersection([.maskCommand, .maskShift, .maskAlternate, .maskControl]) == .maskCommand,
              event.getIntegerValueField(.keyboardEventAutorepeat) == 0,
              event.getIntegerValueField(.eventSourceUserData) != Paster.marker else { return }
        flushPendingCopy()
        guard !queue.isEmpty else { return }
        Paster.write(queue.removeFirst(), plainText: false)
        // Tearing the tap down inside its own callback is unsafe, so end the stack on the next turn.
        if queue.isEmpty { DispatchQueue.main.async { if self.queue.isEmpty { self.stop() } } } else { updateHUD() }
    }

    private func updateHUD() {
        let text = queue.isEmpty ? "Paste Stack: copy items, then ⌘V to paste in order"
                                 : "Paste Stack: \(queue.count) to paste with ⌘V"
        let view = NSHostingView(rootView: Label(text, systemImage: "square.stack.3d.up")
            .font(.callout.weight(.medium)).padding(.horizontal, 14).padding(.vertical, 8)
            .background(VisualEffect().clipShape(Capsule())).fixedSize())
        hud.contentView = view
        let area = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame, size = view.fittingSize
        hud.setFrame(NSRect(x: area.midX - size.width / 2, y: area.maxY - size.height - 10,
                            width: size.width, height: size.height), display: true)
        hud.orderFrontRegardless()
    }
}
