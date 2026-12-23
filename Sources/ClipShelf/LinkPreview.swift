import AppKit
import LinkPresentation
import Observation

/// Title + image for link clips, fetched with LinkPresentation when a card is first shown, then kept on disk.
// shortcut: saved previews never refresh; add an age limit if stale titles matter.
@MainActor @Observable
final class LinkPreviews {
    struct Preview { var title: String?; var image: NSImage?; var isIcon = false }
    struct Saved: Codable, Sendable { var title: String?; var image: Data?; var isIcon: Bool }

    static let shared = LinkPreviews()
    private(set) var previews: [String: Preview] = [:]
    /// Where previews are kept between launches; nil keeps them in memory only.
    @ObservationIgnored var directory: URL?
    @ObservationIgnored private var started: Set<String> = []

    /// Runs in its own task, so scrolling the card away doesn't cancel the fetch.
    func load(_ clip: Clip) {
        guard let url = clip.linkURL, started.insert(clip.id).inserted else { return }
        let id = clip.id, file = file(id)
        Task {
            if let file, let saved = await Task.detached(operation: { Self.read(file) }).value {
                previews[id] = Preview(title: saved.title, image: saved.image.flatMap(NSImage.init(data:)), isIcon: saved.isIcon)
            } else {
                await fetch(id, url)
            }
        }
    }

    /// Forgets previews of clips that are gone, so deleting a link leaves nothing behind.
    func prune(keeping ids: Set<String>) {
        previews = previews.filter { ids.contains($0.key) }
        started.formIntersection(ids)
        guard let directory, let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return }
        for file in files where !ids.contains(file.deletingPathExtension().lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    private func file(_ id: String) -> URL? { directory?.appendingPathComponent(id + ".plist") }

    private func fetch(_ id: String, _ url: URL) async {
        let provider = LPMetadataProvider()
        provider.timeout = 10
        guard let meta = try? await provider.startFetchingMetadata(for: url) else {
            started.remove(id)                  // failed or offline: try again next time the card appears
            return
        }
        let image = await Self.image(from: meta.imageProvider ?? meta.iconProvider)
        // Favicon fallback, or a tiny or square (logo-like) preview image: show as an icon, not a banner.
        let isIcon = meta.imageProvider == nil
            || (image.map { $0.size.width < 200 || $0.size.width / max($0.size.height, 1) < 1.3 } ?? false)
        let title = meta.title
        let (small, saved) = await Task.detached {
            let small = image?.tiffRepresentation.flatMap { Thumbnail.make($0, maxPixel: 900) }
            return (small, Saved(title: title, image: small.flatMap(Thumbnail.encode), isIcon: isIcon))
        }.value
        guard started.contains(id) else { return }      // deleted while loading
        previews[id] = Preview(title: title, image: small.map { NSImage(cgImage: $0, size: .zero) } ?? image, isIcon: isIcon)
        // Without a picture nothing is saved, so the next launch tries again.
        if let file = file(id), saved.image != nil { Task.detached { Self.write(saved, to: file) } }
    }

    nonisolated static func read(_ file: URL) -> Saved? {
        (try? Data(contentsOf: file)).flatMap { try? PropertyListDecoder().decode(Saved.self, from: $0) }
    }

    nonisolated static func write(_ saved: Saved, to file: URL) {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? encoder.encode(saved).write(to: file, options: .atomic)
    }

    private static func image(from provider: NSItemProvider?) async -> NSImage? {
        guard let provider, provider.canLoadObject(ofClass: NSImage.self) else { return nil }
        return await withCheckedContinuation { done in
            _ = provider.loadObject(ofClass: NSImage.self) { object, _ in done.resume(returning: object as? NSImage) }
        }
    }
}

extension Clip {
    /// Web URL for link clips: the public.url payload, else the copied text.
    var linkURL: URL? {
        guard kind == .link else { return nil }
        let raw = items.first?["public.url"].flatMap { String(data: $0, encoding: .utf8) } ?? text
        guard let s = raw?.trimmingCharacters(in: .whitespacesAndNewlines), let url = URL(string: s),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
        return url
    }
}
