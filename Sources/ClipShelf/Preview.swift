import QuickLookUI
import SwiftUI
import UniformTypeIdentifiers

/// Preview of the selected clip (Space or ⌘Y); follows the selection while open.
/// The window has a fixed size and is transparent; the card sits at its bottom edge, only as big as the clip needs.
struct PreviewView: View {
    let model: ShelfModel

    var body: some View {
        GeometryReader { window in
            // What is left for the clip after the card's padding (32) and caption line (28).
            let room = CGSize(width: window.size.width - 32, height: window.size.height - 60)
            VStack(alignment: .leading, spacing: 12) {
                if let clip = model.selected {
                    let width = PreviewSize.width(of: clip, in: room)
                    content(clip, room).frame(width: width).id(clip.id)
                    HStack(spacing: 4) {
                        Text(clip.kind.rawValue.capitalized).fontWeight(.semibold)
                        if let app = clip.appName { Text("from \(app)") }
                        Spacer(minLength: 12)
                        Text(clip.date.formatted(date: .abbreviated, time: .shortened)).layoutPriority(1)
                    }
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    .frame(width: width)
                } else {
                    Text("Nothing to preview").foregroundStyle(.secondary)
                }
            }
            .padding(16)
            .background(VisualEffect().clipShape(RoundedRectangle(cornerRadius: 26)))
            .overlay(RoundedRectangle(cornerRadius: 26).strokeBorder(.primary.opacity(0.12)))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
    }

    @ViewBuilder private func content(_ clip: Clip, _ room: CGSize) -> some View {
        switch clip.kind {
        case .file:
            if let path = clip.filePath, FileManager.default.fileExists(atPath: path) {
                if let size = PreviewSize.file(path, in: room) {
                    FilePreview(path: path).frame(width: size.width, height: size.height)
                        .clipShape(RoundedRectangle(cornerRadius: 13))
                } else {
                    row(Image(nsImage: NSWorkspace.shared.icon(forFile: path)),
                        title: FileManager.default.displayName(atPath: path),
                        detail: (path as NSString).deletingLastPathComponent)
                }
            } else {
                Text("This file was moved or deleted.").foregroundStyle(.secondary)
            }
        case .image:
            if let image = Cache.image(clip) {
                picture(image, in: room)
            } else {
                Text("This image can’t be shown.").foregroundStyle(.secondary)
            }
        case .color:
            VStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 13).fill(Color(hex: clip.text ?? "") ?? .gray).frame(height: 110)
                    .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(.primary.opacity(0.12)))
                Text(clip.text ?? "").font(.system(.title3, design: .monospaced))
            }
        case .code:
            Text(clip.text ?? "").font(.system(size: 40, weight: .semibold, design: .monospaced)).lineLimit(1)
        case .link:
            let preview = LinkPreviews.shared.previews[clip.id]
            let address = clip.linkURL?.absoluteString ?? clip.text ?? ""
            Group {
                if let image = preview?.image, preview?.isIcon == false {
                    VStack(alignment: .leading, spacing: 8) {
                        picture(image, in: PreviewSize.banner(in: room))
                        if let title = preview?.title { Text(title).font(.headline).lineLimit(2) }
                        Text(address).font(.callout).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    row(preview?.image.map { Image(nsImage: $0) }, title: preview?.title ?? clip.linkURL?.host ?? "Link",
                        detail: address)
                }
            }
            .onAppear { LinkPreviews.shared.load(clip) }
        case .text:
            // shortcut: first 50,000 characters, one Text view gets slow beyond that; use NSTextView if needed.
            let text = Text(String((clip.text ?? "").prefix(50_000))).font(.system(size: PreviewSize.fontSize))
                .frame(maxWidth: .infinity, alignment: .leading)
            ViewThatFits(in: .vertical) {
                text
                ScrollView { text }
            }
        }
    }

    /// Compact layout for things with nothing large to show. No icon = a globe.
    private func row(_ icon: Image?, title: String, detail: String) -> some View {
        HStack(spacing: 12) {
            Group {
                if let icon {
                    icon.resizable().interpolation(.high).scaledToFit().clipShape(RoundedRectangle(cornerRadius: 13))
                } else {
                    Image(systemName: "globe").font(.system(size: 30)).foregroundStyle(.secondary)
                }
            }
            .frame(width: 48, height: 48)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline).lineLimit(2)
                Text(detail).font(.callout).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
            }
            Spacer(minLength: 0)
        }
    }

    private func picture(_ image: NSImage, in room: CGSize) -> some View {
        let size = PreviewSize.fit(image.size, in: room)
        return Image(nsImage: image).resizable().frame(width: size.width, height: size.height)
            .clipShape(RoundedRectangle(cornerRadius: min(13, min(size.width, size.height) / 6)))
    }
}

/// How much space each clip gets in the preview.
@MainActor
enum PreviewSize {
    static let fontSize: CGFloat = 14
    static let minWidth: CGFloat = 240          // room for the caption line
    private static let rowWidth: CGFloat = 340

    static func width(of clip: Clip, in room: CGSize) -> CGFloat {
        let wanted: CGFloat
        switch clip.kind {
        case .text: wanted = text(clip.text ?? "")
        case .color, .code: wanted = minWidth
        case .image: wanted = Cache.image(clip).map { fit($0.size, in: room).width } ?? minWidth
        case .link:
            let preview = LinkPreviews.shared.previews[clip.id]
            if let image = preview?.image, preview?.isIcon == false {
                wanted = fit(image.size, in: banner(in: room)).width
            } else { wanted = rowWidth }
        case .file:
            guard let path = clip.filePath, FileManager.default.fileExists(atPath: path) else { wanted = minWidth; break }
            wanted = file(path, in: room)?.width ?? rowWidth
        }
        return min(max(wanted, minWidth), room.width)
    }

    /// Scaled down to fit, never enlarged.
    static func fit(_ size: CGSize, in room: CGSize) -> CGSize {
        guard size.width > 0, size.height > 0 else { return .zero }
        let scale = min(1, room.width / size.width, room.height / size.height)
        return CGSize(width: size.width * scale, height: size.height * scale)
    }

    /// Largest picture shown for a link; leaves height for the title and address.
    static func banner(in room: CGSize) -> CGSize {
        CGSize(width: min(420, room.width), height: max(80, min(260, room.height - 90)))
    }

    /// Width of the longest line; lines over 620 wrap.
    static func text(_ s: String) -> CGFloat {
        let box = (String(s.prefix(5_000)) as NSString).boundingRect(
            with: NSSize(width: 620, height: CGFloat.greatestFiniteMagnitude), options: [.usesLineFragmentOrigin],
            attributes: [.font: NSFont.systemFont(ofSize: fontSize)])
        return min(620, ceil(box.width) + 4)
    }

    /// Nil = nothing worth opening (folder, app, archive, unknown type): show the compact row.
    /// Goes by type and byte count: reading the file could raise a folder-access prompt.
    static func file(_ path: String, in room: CGSize) -> CGSize? {
        var isFolder: ObjCBool = false
        FileManager.default.fileExists(atPath: path, isDirectory: &isFolder)
        guard !isFolder.boolValue, let type = UTType(filenameExtension: (path as NSString).pathExtension), !type.isDynamic,
              ![.archive, .diskImage, .executable].contains(where: { type.conforms(to: $0) }) else { return nil }
        let bytes = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? 0
        let size: CGSize
        if type.conforms(to: .audio) { size = CGSize(width: 420, height: 160) }
        else if type.conforms(to: .image) { size = bytes < 50_000 ? CGSize(width: 320, height: 220) : CGSize(width: 640, height: 420) }
        else if type.conforms(to: .audiovisualContent) { size = CGSize(width: 640, height: 400) }
        else if type.conforms(to: .text), bytes < 1_000 { size = CGSize(width: 360, height: bytes < 200 ? 90 : 180) }
        else { size = CGSize(width: 620, height: 560) }
        return CGSize(width: min(size.width, room.width), height: min(size.height, room.height))
    }
}

struct FilePreview: NSViewRepresentable {
    let path: String
    func makeNSView(context: Context) -> NSView {
        guard let view = QLPreviewView(frame: .zero, style: .normal) else { return NSView() }
        view.previewItem = URL(fileURLWithPath: path) as NSURL
        return view
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
    static func dismantleNSView(_ nsView: NSView, coordinator: ()) { (nsView as? QLPreviewView)?.close() }
}
