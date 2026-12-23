import Foundation
import Observation

/// Clip history (newest first) and pinboards, persisted as binary plists (raw bytes, no base64).
@MainActor @Observable
final class History {
    private(set) var clips: [Clip] = []
    private(set) var pinboards: [Pinboard] = []
    let url: URL
    let limit: Int
    /// Clips older than this many days are deleted; 0 keeps them until `limit`. Pinboards are never pruned.
    var keepDays = 0 { didSet { prune() } }
    @ObservationIgnored private let io = DispatchQueue(label: "clipshelf.history.io")

    nonisolated static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ClipShelf/history.plist")
    }

    /// history.plist → history-pinboards.plist, next to it.
    var pinboardsURL: URL {
        url.deletingLastPathComponent().appendingPathComponent(url.deletingPathExtension().lastPathComponent + "-pinboards.plist")
    }

    init(url: URL = History.defaultURL, limit: Int = 1000) {
        self.url = url
        self.limit = limit
        clips = (Self.load(url) ?? []).map(Self.fixKind)
        pinboards = Self.load(pinboardsURL) ?? []
        for i in pinboards.indices { pinboards[i].clips = pinboards[i].clips.map(Self.fixKind) }
    }

    /// Clips saved before the `code` kind existed have six-digit codes stored as colors.
    private static func fixKind(_ clip: Clip) -> Clip {
        guard clip.kind == .color else { return clip }
        var clip = clip
        clip.kind = Capture.kind(types: Set(clip.items.flatMap(\.keys)), text: clip.text)
        return clip
    }

    /// New clip goes on top; a re-copy moves the existing clip up and refreshes its date.
    func add(_ clip: Clip) {
        if let i = clips.firstIndex(where: { $0.id == clip.id }) {
            var existing = clips.remove(at: i)
            existing.date = clip.date
            existing.appBundleID = clip.appBundleID ?? existing.appBundleID
            existing.appName = clip.appName ?? existing.appName
            clips.insert(existing, at: 0)
        } else {
            clips.insert(clip, at: 0)
            if clips.count > limit { clips.removeLast(clips.count - limit) }
        }
        clips.removeAll(where: isExpired(keepDays))
        save()
    }

    func isExpired(_ days: Int) -> (Clip) -> Bool {
        let cutoff = Date().addingTimeInterval(-Double(days) * 86_400)
        return { days > 0 && $0.date < cutoff }
    }

    func prune() {
        guard clips.contains(where: isExpired(keepDays)) else { return }
        clips.removeAll(where: isExpired(keepDays))
        save()
    }

    func setOCR(id: String, _ text: String) {
        guard let i = clips.firstIndex(where: { $0.id == id }) else { return }
        clips[i].ocrText = text
        save()
    }

    /// Clips of a pinboard, or the history when `board` is nil.
    func clips(in board: String?) -> [Clip] {
        guard let board else { return clips }
        return pinboards.first { $0.id == board }?.clips ?? []
    }

    var allIDs: Set<String> { Set((clips + pinboards.flatMap(\.clips)).map(\.id)) }

    /// Deletes from the history when `board` is nil, else only from that pinboard.
    func remove(id: String, from board: String? = nil) {
        if let board, let b = pinboards.firstIndex(where: { $0.id == board }) {
            pinboards[b].clips.removeAll { $0.id == id }
            savePinboards()
        } else if board == nil {
            clips.removeAll { $0.id == id }
            save()
        }
    }

    func clear() {
        clips.removeAll()
        save()
    }

    @discardableResult
    func addPinboard(_ name: String) -> String {
        let board = Pinboard(name: name)
        pinboards.append(board)
        savePinboards()
        return board.id
    }

    func renamePinboard(_ id: String, to name: String) {
        guard let b = pinboards.firstIndex(where: { $0.id == id }) else { return }
        pinboards[b].name = name
        savePinboards()
    }

    func deletePinboard(_ id: String) {
        pinboards.removeAll { $0.id == id }
        savePinboards()
    }

    /// Copies the clip onto the pinboard (top); pinning again just moves it up.
    func pin(_ clip: Clip, to board: String) {
        guard let b = pinboards.firstIndex(where: { $0.id == board }) else { return }
        pinboards[b].clips.removeAll { $0.id == clip.id }
        pinboards[b].clips.insert(clip, at: 0)
        savePinboards()
    }

    /// Writes off the main thread, in order.
    func save() {
        let snapshot = clips, url = url
        io.async { History.write(snapshot, to: url) }
    }

    func savePinboards() {
        let snapshot = pinboards, url = pinboardsURL
        io.async { History.write(snapshot, to: url) }
    }

    /// Blocks until queued writes finish (self-test, quit).
    func flush() { io.sync {} }

    nonisolated static func load<T: Decodable>(_ url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        do { return try PropertyListDecoder().decode(T.self, from: data) }
        catch {
            // Keep the unreadable file instead of overwriting it on the next save.
            let backup = url.deletingPathExtension().appendingPathExtension("corrupt-\(Int(Date().timeIntervalSince1970)).plist")
            try? FileManager.default.moveItem(at: url, to: backup)
            NSLog("ClipShelf: \(url.lastPathComponent) unreadable (\(error)); moved to \(backup.lastPathComponent)")
            return nil
        }
    }

    nonisolated static func write<T: Encodable>(_ value: T, to url: URL) {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let enc = PropertyListEncoder()
            enc.outputFormat = .binary
            try enc.encode(value).write(to: url, options: .atomic)
        } catch {
            NSLog("ClipShelf: could not save \(url.lastPathComponent): \(error)")
        }
    }
}
