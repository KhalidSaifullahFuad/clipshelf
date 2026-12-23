import AppKit
import Carbon
import ServiceManagement

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let history = History()
    private lazy var monitor = Monitor(history: history)
    private lazy var shelf = ShelfController(history: history)
    private let stack = PasteStack()
    private var statusItem: NSStatusItem!

    func applicationDidFinishLaunching(_ notification: Notification) {
        history.keepDays = UserDefaults.standard.integer(forKey: "keepDays")
        LinkPreviews.shared.directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ClipShelf/link-previews")
        LinkPreviews.shared.prune(keeping: history.allIDs)
        monitor.onCapture = { [weak self] in self?.stack.add($0) }
        stack.flushPendingCopy = { [weak self] in self?.monitor.flush() }
        monitor.start()

        let v = UInt32(Paster.keyCode(for: "v") ?? CGKeyCode(kVK_ANSI_V))
        HotKeys.register(id: 1, keyCode: v, modifiers: UInt32(cmdKey | shiftKey)) { [weak self] in self?.shelf.toggle() }
        // ⌃⌘C rather than Paste's ⇧⌘C, which browsers use for Inspect Element.
        let c = UInt32(Paster.keyCode(for: "c") ?? CGKeyCode(kVK_ANSI_C))
        HotKeys.register(id: 2, keyCode: c, modifiers: UInt32(cmdKey | controlKey)) { [weak self] in self?.toggleStack() }

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        updateIcon()
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
    }

    func applicationWillTerminate(_ notification: Notification) { history.flush() }

    // Rebuilt on open so the pause and permission items are current.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let open = menu.addItem(withTitle: "Open ClipShelf", action: #selector(openShelf), keyEquivalent: "v")
        open.keyEquivalentModifierMask = [.command, .shift]
        let stackItem = menu.addItem(withTitle: "Paste Stack", action: #selector(toggleStack), keyEquivalent: "c")
        stackItem.keyEquivalentModifierMask = [.command, .control]
        stackItem.state = stack.isActive ? .on : .off
        menu.addItem(withTitle: monitor.isPaused ? "Resume Capturing" : "Pause Capturing", action: #selector(togglePause), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Ignored Apps", action: nil, keyEquivalent: "").submenu = ignoredAppsMenu()
        menu.addItem(withTitle: "Keep History", action: nil, keyEquivalent: "").submenu = keepHistoryMenu()
        menu.addItem(withTitle: "Clear History…", action: #selector(clearHistory), keyEquivalent: "")
        if !AXIsProcessTrusted() {
            menu.addItem(withTitle: "Allow Pasting into Apps…", action: #selector(openAccessibility), keyEquivalent: "")
        }
        let login = menu.addItem(withTitle: "Launch at Login", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit ClipShelf", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        for item in menu.items where item.action != nil && item.action != #selector(NSApplication.terminate(_:)) { item.target = self }
    }

    /// "Ignore <frontmost app>", then every ignored app; choosing one stops ignoring it.
    private func ignoredAppsMenu() -> NSMenu {
        let menu = NSMenu()
        let ignored = monitor.ignoredApps
        func add(_ title: String, _ id: String, on: Bool) {
            let item = menu.addItem(withTitle: title, action: #selector(toggleIgnored(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = id
            item.state = on ? .on : .off
        }
        if let app = NSWorkspace.shared.frontmostApplication, let id = app.bundleIdentifier,
           id != Bundle.main.bundleIdentifier, !ignored.contains(id) {
            add("Ignore \(app.localizedName ?? id)", id, on: false)
            menu.addItem(.separator())
        }
        for id in ignored.sorted() {
            let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
            add(url.map { FileManager.default.displayName(atPath: $0.path) } ?? id, id, on: true)
        }
        return menu
    }

    @objc private func toggleIgnored(_ item: NSMenuItem) {
        guard let id = item.representedObject as? String else { return }
        monitor.ignoredApps.formSymmetricDifference([id])
    }

    private func keepHistoryMenu() -> NSMenu {
        let menu = NSMenu()
        for (title, days) in [("1 Day", 1), ("1 Week", 7), ("1 Month", 30), ("Forever (Last \(history.limit) Clips)", 0)] {
            let item = menu.addItem(withTitle: title, action: #selector(setKeepDays(_:)), keyEquivalent: "")
            item.target = self
            item.tag = days
            item.state = history.keepDays == days ? .on : .off
        }
        return menu
    }

    @objc private func setKeepDays(_ item: NSMenuItem) {
        let expired = history.clips.filter(history.isExpired(item.tag)).count
        if expired > 0, !confirmErase("Delete older clips?", "\(expired) saved clips are older than \(item.title.lowercased()) and will be deleted. This cannot be undone.") { return }
        UserDefaults.standard.set(item.tag, forKey: "keepDays")
        history.keepDays = item.tag
    }

    @objc private func openShelf() { shelf.show() }

    @objc private func toggleStack() {
        if monitor.isPaused { NSSound.beep(); return }   // the stack is filled by capturing
        stack.toggle()
    }

    @objc private func togglePause() {
        monitor.isPaused.toggle()
        if monitor.isPaused { stack.stop() }
        updateIcon()
    }

    @objc private func clearHistory() {
        if confirmErase("Erase clipboard history?", "All \(history.clips.count) saved clips will be deleted. This cannot be undone.") {
            history.clear()
            LinkPreviews.shared.prune(keeping: history.allIDs)
        }
    }

    private func confirmErase(_ title: String, _ detail: String) -> Bool {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: "Erase")
        alert.addButton(withTitle: "Cancel")
        alert.buttons[0].hasDestructiveAction = true
        return alert.runModal() == .alertFirstButtonReturn
    }

    @objc private func toggleLaunchAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch {
            NSApp.activate()
            NSAlert(error: error).runModal()
        }
    }

    @objc private func openAccessibility() {
        _ = Paster.isTrusted(prompt: true)
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    private func updateIcon() {
        let name = monitor.isPaused ? "pause.circle" : "doc.on.clipboard"
        statusItem.button?.image = NSImage(systemSymbolName: name, accessibilityDescription: "ClipShelf")
    }
}
