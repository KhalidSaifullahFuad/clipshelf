import AppKit

/// `ClipShelf --self-test`: checks the capture rules, search, settle timing and persistence.
@MainActor
enum SelfTest {
    private static var failures = 0

    private static func check(_ ok: Bool, _ name: String) {
        print(ok ? "PASS" : "FAIL", name)
        if !ok { failures += 1 }
    }

    private static func text(_ s: String, extra: [String: Data] = [:]) -> [[String: Data]] {
        [["public.utf8-plain-text": Data(s.utf8)].merging(extra) { a, _ in a }]
    }

    static func run() -> Int32 {
        // Kind detection
        check(Capture.kind(types: ["public.utf8-plain-text"], text: "#FF5733") == .color, "hex color")
        check(Capture.kind(types: ["public.utf8-plain-text"], text: "ff5733") == .color, "hex color without #")
        check(Capture.kind(types: ["public.utf8-plain-text"], text: "12a456") == .color, "one hex letter is enough for a color")
        check(Capture.kind(types: ["public.utf8-plain-text"], text: "#123456") == .color, "digits after # are a color")
        check(Capture.kind(types: ["public.utf8-plain-text"], text: " 482913\n") == .code, "six bare digits are a code")
        check(Capture.kind(types: ["public.utf8-plain-text"], text: "4829137") == .text, "seven digits are text")
        do {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("clipshelf-\(UUID().uuidString)/h.plist")
            defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
            var old = ["482913", "#482913"].compactMap {
                Capture.makeClip(items: [["public.utf8-plain-text": Data($0.utf8)]], appBundleID: nil, appName: nil, ignoredApps: [])
            }
            for i in old.indices { old[i].kind = .color }
            History.write(old, to: url)
            let board = Pinboard(name: "Old", clips: old)
            History.write([board], to: url.deletingLastPathComponent().appendingPathComponent("h-pinboards.plist"))
            let loaded = History(url: url)
            check(loaded.clips.map(\.kind) == [.code, .color], "old codes saved as colors are relabelled")
            check(loaded.clips(in: board.id).map(\.kind) == [.code, .color], "pinned ones too")
        }
        check(Capture.kind(types: ["public.utf8-plain-text"], text: "#FF5733 is red") == .text, "color inside text is text")
        check(Capture.kind(types: ["public.utf8-plain-text"], text: "https://example.com/a?b=1") == .link, "url text is link")
        check(Capture.kind(types: ["public.utf8-plain-text"], text: "see https://example.com") == .text, "sentence with url is text")
        check(Capture.kind(types: ["public.url", "public.utf8-plain-text"], text: "x") == .link, "public.url is link")
        check(Capture.kind(types: ["public.file-url", "public.utf8-plain-text"], text: "a.txt") == .file, "file url is file")
        check(Capture.kind(types: ["public.png"], text: nil) == .image, "png is image")

        // Link preview URL
        let link = Capture.makeClip(items: text(" https://example.com/x "), appBundleID: nil, appName: nil, ignoredApps: [])
        check(link?.linkURL?.absoluteString == "https://example.com/x", "link clip yields preview url")
        let urlType = Capture.makeClip(items: text("Example", extra: ["public.url": Data("https://example.com/y".utf8)]),
                                       appBundleID: nil, appName: nil, ignoredApps: [])
        check(urlType?.linkURL?.absoluteString == "https://example.com/y", "public.url beats title text")
        check(Capture.makeClip(items: text("hello"), appBundleID: nil, appName: nil, ignoredApps: [])?.linkURL == nil,
              "text clip has no preview url")

        // Preview sizes
        let room = CGSize(width: 868, height: 580)
        check(PreviewSize.fit(CGSize(width: 32, height: 32), in: room) == CGSize(width: 32, height: 32), "small image is not enlarged")
        check(PreviewSize.fit(CGSize(width: 1736, height: 580), in: room) == CGSize(width: 868, height: 290), "big image scales to fit")
        check(PreviewSize.text("hi") < 60 && PreviewSize.text(String(repeating: "word ", count: 500)) <= 620, "text width follows its lines")
        check(PreviewSize.file("/Applications", in: room) == nil, "folder gets the compact preview")

        // Dedupe key = MD5 of the text (what Paste stores)
        check(Capture.md5(Data("abc".utf8)) == "900150983cd24fb0d6963f7d28e17f72", "md5 known vector")
        let a = Capture.makeClip(items: text("hello"), appBundleID: nil, appName: nil, ignoredApps: [])
        let b = Capture.makeClip(items: text("hello", extra: ["public.rtf": Data("{\\rtf1 hello}".utf8)]),
                                 appBundleID: nil, appName: nil, ignoredApps: [])
        check(a != nil && a?.id == b?.id, "same text, different formats → same id")
        check(a?.id != Capture.makeClip(items: text("hello!"), appBundleID: nil, appName: nil, ignoredApps: [])?.id, "different text → different id")

        // Privacy filters
        for marker in ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType", "org.nspasteboard.AutoGeneratedType"] {
            check(Capture.makeClip(items: text("secret", extra: [marker: Data()]), appBundleID: nil, appName: nil,
                                   ignoredApps: []) == nil, "skips \(marker)")
        }
        check(Capture.makeClip(items: text("pw"), appBundleID: "com.apple.keychainaccess", appName: nil,
                               ignoredApps: Set(Capture.defaultIgnoredApps)) == nil, "skips ignored app")
        check(Capture.makeClip(items: [], appBundleID: nil, appName: nil, ignoredApps: []) == nil, "skips empty pasteboard")
        let huge = [["public.png": Data(count: Capture.maxClipBytes + 1)]]
        check(Capture.makeClip(items: huge, appBundleID: nil, appName: nil, ignoredApps: []) == nil, "skips oversized clip")

        // Settle: a change must stay put for one more tick; bursts keep only the last state
        var s = Settle(last: 0)
        check(!s.tick(1) && s.tick(1) && !s.tick(1), "single change saved on the next tick, once")
        check(!s.tick(2) && !s.tick(3) && s.tick(3), "burst of changes saves only the last")

        check(!s.flush(3) && s.flush(4) && !s.tick(4), "flush saves an unseen change once")
        check(!s.tick(5) && s.flush(5) && !s.tick(5), "flush saves a waiting change once")

        // Finder-style file reference URLs resolve to a real path
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("clipshelf-\(UUID().uuidString).txt")
        try? Data("x".utf8).write(to: file)
        let ref = (CFURLCreateFileReferenceURL(nil, file as CFURL, nil)?.takeRetainedValue()).map { CFURLGetString($0) as String } ?? ""
        let fileClip = Capture.makeClip(items: [["public.file-url": Data(ref.utf8)]], appBundleID: nil, appName: nil, ignoredApps: [])
        check(ref.contains(".file/id") && fileClip?.filePath?.hasSuffix(file.lastPathComponent) == true, "file reference resolves to path")
        try? FileManager.default.removeItem(at: file)

        // Search: all words must match text, app or kind
        if let c = Capture.makeClip(items: text("Meeting slides link"), appBundleID: "com.apple.mail", appName: "Mail",
                                    ignoredApps: []) {
            check(Search.matches(c, "mail slides"), "search matches app + text")
            check(Search.matches(c, "TEXT meeting"), "search matches kind, case-insensitive")
            check(!Search.matches(c, "slides budget"), "search needs every word")
            check(Search.matches(c, "  "), "empty query matches")
        }

        // History: dedupe moves to top, cap, persistence round trip
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("clipshelf-selftest-\(UUID().uuidString).plist")
        let h = History(url: url, limit: 3)
        for (i, t) in ["one", "two", "three", "four"].enumerated() {
            h.add(Capture.makeClip(items: text(t), appBundleID: nil, appName: nil, ignoredApps: [],
                                   date: Date(timeIntervalSince1970: Double(i)))!)
        }
        check(h.clips.map(\.text) == ["four", "three", "two"], "history capped, newest first")
        h.add(Capture.makeClip(items: text("two"), appBundleID: nil, appName: nil, ignoredApps: [], date: Date())!)
        check(h.clips.map(\.text) == ["two", "four", "three"] && h.clips.count == 3, "re-copy moves clip to top, no duplicate")
        h.flush()
        check(History(url: url, limit: 3).clips == h.clips, "history survives reload")
        try? FileManager.default.removeItem(at: url)

        // Pinboards: separate from history, survive Clear History and reload
        let pbURL = FileManager.default.temporaryDirectory.appendingPathComponent("clipshelf-selftest-\(UUID().uuidString).plist")
        let ph = History(url: pbURL, limit: 2)
        let board = ph.addPinboard("Work")
        let one = Capture.makeClip(items: text("pin me"), appBundleID: nil, appName: nil, ignoredApps: [])!
        let two = Capture.makeClip(items: text("and me"), appBundleID: nil, appName: nil, ignoredApps: [])!
        ph.add(one)
        ph.pin(one, to: board); ph.pin(two, to: board); ph.pin(one, to: board)
        check(ph.clips(in: board).map(\.text) == ["pin me", "and me"], "re-pin moves to top, no duplicate")
        ph.clear()
        check(ph.clips.isEmpty && ph.clips(in: board).count == 2, "Clear History keeps pinboards")
        ph.remove(id: two.id, from: board)
        check(ph.clips(in: board).map(\.text) == ["pin me"], "remove from pinboard")
        ph.flush()
        check(History(url: pbURL, limit: 2).pinboards == ph.pinboards, "pinboards survive reload")
        ph.renamePinboard(board, to: "Home")
        check(ph.pinboards.map(\.name) == ["Home"] && ph.clips(in: board).count == 1, "rename keeps clips")

        // Auto-cleanup: only expired history goes, pinboards stay
        var old = one
        old.date = Date().addingTimeInterval(-8 * 86_400)
        ph.pin(old, to: board)
        ph.add(old); ph.add(two)
        ph.keepDays = 30
        check(ph.clips.count == 2, "clips inside the keep period stay")
        ph.keepDays = 7
        check(ph.clips.map(\.text) == ["and me"] && ph.clips(in: board).count == 1, "expired clips deleted, pinned kept")
        ph.deletePinboard(board)
        check(ph.pinboards.isEmpty && ph.clips(in: board).isEmpty, "delete pinboard")
        ph.flush()
        try? FileManager.default.removeItem(at: pbURL)
        try? FileManager.default.removeItem(at: ph.pinboardsURL)

        // OCR: words in a copied image become searchable
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 900, pixelsHigh: 160, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.white.setFill(); NSRect(x: 0, y: 0, width: 900, height: 160).fill()
        ("Invoice 4821 paid" as NSString).draw(at: NSPoint(x: 30, y: 45),
            withAttributes: [.font: NSFont.systemFont(ofSize: 64), .foregroundColor: NSColor.black])
        NSGraphicsContext.restoreGraphicsState()
        let ocr = OCR.recognize(rep.representation(using: .png, properties: [:])!)
        check(ocr?.contains("Invoice 4821") == true, "OCR reads text in image (got \(ocr.debugDescription))")
        if var img = Capture.makeClip(items: [["public.png": Data([1])]], appBundleID: nil, appName: nil, ignoredApps: []) {
            img.ocrText = ocr
            check(Search.matches(img, "invoice"), "search finds OCR text")
        }

        // Thumbnails and card pictures
        let png = rep.representation(using: .png, properties: [:])!
        check(Thumbnail.make(png, maxPixel: 300).map { $0.width == 300 && $0.height < 60 } == true, "thumbnail is scaled down")
        check(Thumbnail.make(png, maxPixel: 5000)?.width == 900, "thumbnail is never enlarged")
        check(Thumbnail.pixelSize(png) == CGSize(width: 900, height: 160), "pixel size from image header")
        check(Thumbnail.make(Data([1, 2]), maxPixel: 300) == nil, "broken image data gives no thumbnail")
        let area = CGSize(width: 230, height: 108)
        check(CardPicture.size(CGSize(width: 1200, height: 630), in: area).width.rounded() == 230, "normal picture fills the card")
        let wide = CardPicture.size(CGSize(width: 3000, height: 300), in: area)
        check(wide.width.rounded() == 230 && wide.height.rounded() == 23, "wide picture stays inside the card")
        check(CardPicture.size(CGSize(width: 32, height: 32), in: area) == CGSize(width: 32, height: 32), "tiny picture is not enlarged")

        // Link previews on disk: survive a relaunch, disappear with their clip
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("clipshelf-links-\(UUID().uuidString)")
        let links = LinkPreviews()
        links.directory = dir
        let kept = dir.appendingPathComponent("kept.plist"), gone = dir.appendingPathComponent("gone.plist")
        for f in [kept, gone] {
            LinkPreviews.write(.init(title: "T", image: Thumbnail.make(png, maxPixel: 300).flatMap(Thumbnail.encode), isIcon: true), to: f)
        }
        links.prune(keeping: ["kept"])
        let saved = LinkPreviews.read(kept)
        check(saved?.title == "T" && saved?.isIcon == true && saved?.image.flatMap(Thumbnail.pixelSize)?.width == 300, "link preview saved and read back")
        check(!FileManager.default.fileExists(atPath: gone.path), "link preview deleted with its clip")
        try? FileManager.default.removeItem(at: dir)

        // Keyboard layout lookup used for ⌘V
        check(Paster.keyCode(for: "v") != nil, "layout has a key for 'v'")

        print(failures == 0 ? "All checks passed" : "\(failures) check(s) failed")
        return failures == 0 ? 0 : 1
    }
}
