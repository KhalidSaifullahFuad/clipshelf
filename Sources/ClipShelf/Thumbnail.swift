import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// Small copies of pictures, so cards never decode full-size images on the main thread.
enum Thumbnail {
    /// Scaled down so the longest side is at most `maxPixel`; never enlarged.
    static func make(_ data: Data, maxPixel: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        // Icon files hold several sizes; take the largest.
        let index = (0..<CGImageSourceGetCount(source)).max { width(source, $0) < width(source, $1) } ?? 0
        return CGImageSourceCreateThumbnailAtIndex(source, index, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ] as CFDictionary)
    }

    /// Reads only the image's header.
    static func pixelSize(_ data: Data) -> CGSize? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return CGSize(width: w, height: h)
    }

    static func encode(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let out = CGImageDestinationCreateWithData(data, UTType.heic.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(out, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(out) ? data as Data : nil
    }

    private static func width(_ source: CGImageSource, _ index: Int) -> Int {
        (CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any])?[kCGImagePropertyPixelWidth] as? Int ?? 0
    }
}

/// Picture of an image clip: decoded in the background, then faded in.
struct ClipThumbnail: View {
    let clip: Clip
    @State private var loaded: NSImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            if let image = Cache.thumbnail(clip.id) ?? loaded {
                CardPicture(image: image).transition(.opacity)
            } else {
                Image(systemName: failed ? "photo.badge.exclamationmark" : "photo").font(.title).foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: clip.id) {
            guard Cache.thumbnail(clip.id) == nil, let data = clip.imageData else { return }
            let image = await Task.detached(priority: .userInitiated) { Thumbnail.make(data, maxPixel: 700) }.value
            guard let image else { failed = true; return }
            let small = NSImage(cgImage: image, size: .zero)
            Cache.setThumbnail(small, for: clip.id)
            withAnimation(.easeOut(duration: 0.15)) { loaded = small }
        }
    }
}

/// Fills the space it is given when that crops little, else shows the whole picture. Never enlarges.
/// Always exactly the offered size, so an odd-shaped picture can't push the rest of the card around.
struct CardPicture: View {
    let image: NSImage

    var body: some View {
        GeometryReader { area in
            let size = Self.size(image.size, in: area.size)
            Image(nsImage: image).resizable().interpolation(.high)
                .frame(width: size.width, height: size.height)
                .frame(width: area.size.width, height: area.size.height)
        }
        .clipped()
    }

    nonisolated static func size(_ image: CGSize, in area: CGSize) -> CGSize {
        guard image.width > 0, image.height > 0 else { return .zero }
        let x = area.width / image.width, y = area.height / image.height
        let fill = max(x, y), fit = min(x, y)
        // fit / fill is the share of the picture that stays visible when filling.
        let scale = fill <= 1 && fit / fill > 0.7 ? fill : min(1, fit)
        return CGSize(width: image.width * scale, height: image.height * scale)
    }
}
