import AppKit

/// Polls the general pasteboard every 250 ms (macOS has no change notification).
@MainActor
final class Monitor {
    var isPaused = false
    private var settle = Settle(last: NSPasteboard.general.changeCount)
    private var timer: Timer?
    private let history: History

    init(history: History) { self.history = history }

    /// Called for each clip copied by the user, not for ClipShelf's own writes.
    var onCapture: (Clip) -> Void = { _ in }

    var ignoredApps: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: "ignoredApps") ?? Capture.defaultIgnoredApps) }
        set { UserDefaults.standard.set(newValue.sorted(), forKey: "ignoredApps") }
    }

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func tick() {
        guard settle.tick(NSPasteboard.general.changeCount), !isPaused else { return }
        capture()
    }

    /// Saves a copy that is still waiting to settle.
    func flush() {
        guard settle.flush(NSPasteboard.general.changeCount), !isPaused else { return }
        capture()
    }

    private func capture() {
        let pb = NSPasteboard.general
        guard pb.changeCount != Paster.lastWrite else { return }
        let items: [[String: Data]] = (pb.pasteboardItems ?? []).map { item in
            var d: [String: Data] = [:]
            for t in item.types { if let data = item.data(forType: t) { d[t.rawValue] = data } }
            return d
        }
        // Source app: the copier's own tag if it set one, else the frontmost app (what Paste does).
        let tagged = pb.string(forType: .init("org.nspasteboard.source")).flatMap { $0.isEmpty ? nil : $0 }
        let front = NSWorkspace.shared.frontmostApplication
        // The tag must not let an ignored app through.
        if let id = front?.bundleIdentifier, ignoredApps.contains(id) { return }
        let bundleID = tagged ?? front?.bundleIdentifier
        let name = tagged.flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
            .map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") }
            ?? front?.localizedName
        if let clip = Capture.makeClip(items: items, appBundleID: bundleID, appName: name, ignoredApps: ignoredApps) {
            history.add(clip)
            onCapture(clip)
            if clip.kind == .image, let data = clip.imageData {
                let history = history, id = clip.id
                Task.detached(priority: .utility) {
                    guard let text = OCR.recognize(data) else { return }
                    await MainActor.run { history.setOCR(id: id, text) }
                }
            }
        }
    }
}
