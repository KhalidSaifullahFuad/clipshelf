import AppKit
import Observation
import SwiftUI

@MainActor @Observable
final class ShelfModel {
    // The text field also writes back unchanged text; that must not move the selection.
    var query = "" {
        didSet {
            if query != oldValue { selection = 0 }
            if !query.isEmpty { searchExpanded = true }
        }
    }
    /// The search field always has the keyboard, so its size is tracked here rather than by focus.
    var searchExpanded = false
    var selection = 0
    var board: String? = nil { didSet { selection = 0 } }     // nil = clipboard history
    let history: History
    init(history: History) { self.history = history }
    var results: [Clip] { history.clips(in: board).filter { Search.matches($0, query) } }

    var selected: Clip? {
        let r = results
        return r.indices.contains(selection) ? r[selection] : nil
    }

    /// ⌘← / ⌘→: history, then each pinboard, wrapping around.
    func cycleBoard(_ step: Int) {
        let ids: [String?] = [nil] + history.pinboards.map(\.id)
        let i = ids.firstIndex(of: board) ?? 0
        board = ids[(i + step + ids.count) % ids.count]
    }
}

/// Borderless, non-activating: takes keystrokes while the app you were in stays frontmost,
/// so ⌘V can go straight back to it.
final class ShelfPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
                   backing: .buffered, defer: false)
        level = .mainMenu                       // 24, same level Paste uses
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        sharingType = .none                     // keep clipboard contents out of screen shares and recordings
    }
    var takesKey = true
    override var canBecomeKey: Bool { takesKey }
}

@MainActor
final class ShelfController: NSObject, NSWindowDelegate {
    private let panel = ShelfPanel()
    private lazy var preview: ShelfPanel = {
        let p = ShelfPanel()
        p.takesKey = false                      // the shelf keeps the keyboard
        p.hasShadow = false                     // the card changes size inside the window; its shadow would go stale
        return p
    }()
    private let model: ShelfModel
    private var target: NSRunningApplication?
    private var keyMonitor: Any?

    init(history: History) {
        model = ShelfModel(history: history)
        super.init()
        panel.delegate = self
    }

    func toggle() { panel.isVisible ? dismiss() : show() }

    /// Closes without pasting, handing focus back if a dialog had made ClipShelf the active app.
    private func dismiss() {
        hide()
        if NSApp.isActive { target?.activate() }
    }

    func show() {
        // Keep the old target when we were the frontmost app (e.g. reopening after the New Pinboard dialog).
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != getpid() { target = front }
        model.history.prune()
        model.query = ""
        model.searchExpanded = false
        model.board = nil
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
        let area = screen.frame                 // not visibleFrame: the shelf covers the Dock
        panel.setFrame(NSRect(x: area.minX + 8, y: area.minY + 8, width: area.width - 16, height: 308), display: false)
        // Fresh view on every open, so the search field takes focus again.
        panel.contentView = NSHostingView(rootView: ShelfView(model: model, controller: self))
        panel.makeKeyAndOrderFront(nil)
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // Not `self?.handle(event) ?? event`: nil means "handled" and must stay nil.
            guard let self else { return event }
            return MainActor.assumeIsolated { self.handle(event) }
        }
    }

    func hide() {
        guard panel.isVisible else { return }
        panel.orderOut(nil)
        closePreview()
        LinkPreviews.shared.prune(keeping: model.history.allIDs)
        if let m = keyMonitor { NSEvent.removeMonitor(m); keyMonitor = nil }
    }

    func windowDidResignKey(_ notification: Notification) { hide() }

    private func closePreview() {
        preview.orderOut(nil)
        preview.contentView = nil               // stops video or audio in a file preview
    }

    private func togglePreview() {
        if preview.isVisible { closePreview(); return }
        guard model.selected != nil, let area = panel.screen?.visibleFrame else { return }
        let bottom = panel.frame.maxY + 10
        let width = min(900, area.width - 16), height = min(640, area.maxY - bottom - 8)
        preview.contentView = NSHostingView(rootView: PreviewView(model: model))
        preview.setFrame(NSRect(x: panel.frame.midX - width / 2, y: bottom, width: width, height: height), display: true)
        preview.orderFrontRegardless()
    }

    private func handle(_ e: NSEvent) -> NSEvent? {
        let count = model.results.count
        let cmd = e.modifierFlags.contains(.command)
        switch Int(e.keyCode) {
        case 49 where !cmd && model.query.isEmpty:          // Space; types a space while searching
            if !e.isARepeat { togglePreview() }
        case 53:                                            // Esc: close preview, clear and shrink search, then close
            if preview.isVisible { togglePreview() } else if model.searchExpanded {
                model.query = ""
                model.searchExpanded = false
            } else { dismiss() }
        case 123 where cmd: model.cycleBoard(-1)                                     // ⌘←
        case 124 where cmd: model.cycleBoard(1)                                      // ⌘→
        case 123: model.selection = max(0, model.selection - 1)                     // ←
        case 124: model.selection = min(max(count - 1, 0), model.selection + 1)     // →
        case 36, 76: pick(model.selection, plainText: e.modifierFlags.contains(.shift))  // Return / ⇧Return
        case 51 where cmd:                                  // ⌘⌫ deletes the selected clip
            let results = model.results
            if results.indices.contains(model.selection) {
                model.history.remove(id: results[model.selection].id, from: model.board)
                model.selection = min(model.selection, max(model.results.count - 1, 0))
            }
        default:
            if cmd, let n = Int(e.charactersIgnoringModifiers ?? ""), (1...9).contains(n) {
                pick(n - 1, plainText: e.modifierFlags.contains(.shift))
            } else if cmd, e.charactersIgnoringModifiers == "y" {
                togglePreview()
            } else {
                return e
            }
        }
        return nil
    }

    /// Creates a pinboard, optionally pins `clip`, and shows it.
    func newPinboard(pinning clip: Clip?) {
        let fallback = "Pinboard \(model.history.pinboards.count + 1)"
        guard let name = askName("New Pinboard", button: "Create", initial: "") else { return }
        let id = model.history.addPinboard(name.isEmpty ? fallback : name)
        if let clip { model.history.pin(clip, to: id) }
        model.board = id
    }

    func renamePinboard(_ board: Pinboard) {
        if let name = askName("Rename Pinboard", button: "Rename", initial: board.name), !name.isEmpty {
            model.history.renamePinboard(board.id, to: name)
        }
        model.board = board.id
    }

    /// Name dialog; needs the app active, so the shelf closes and reopens around it. Nil when cancelled.
    private func askName(_ title: String, button: String, initial: String) -> String? {
        hide()
        defer { show() }
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = title
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.placeholderString = "Name"
        field.stringValue = initial
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func pick(_ index: Int, plainText: Bool) {
        let results = model.results
        guard results.indices.contains(index) else { return }
        var clip = results[index]
        clip.date = Date()
        let app = target
        model.history.add(clip)                 // move to the top; the monitor skips our own writes
        hide()
        Paster.paste(clip, plainText: plainText, into: app)
    }
}

struct ShelfView: View {
    @Bindable var model: ShelfModel
    let controller: ShelfController
    @FocusState private var searchFocused: Bool

    var body: some View {
        let results = model.results
        VStack(spacing: 12) {
            HStack(spacing: 6) {
                searchField(count: results.count)
                tab("Clipboard History", nil)
                ForEach(model.history.pinboards) { board in
                    tab(board.name, board.id).contextMenu {
                        Button("Rename…") { controller.renamePinboard(board) }
                        Button("Delete Pinboard “\(board.name)”", role: .destructive) {
                            if model.board == board.id { model.board = nil }
                            model.history.deletePinboard(board.id)
                        }
                    }
                }
                Button { controller.newPinboard(pinning: nil) } label: { Image(systemName: "plus") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("New Pinboard")
            }
            .font(.callout)
            .padding(.horizontal, 16)
            .animation(.easeOut(duration: 0.15), value: model.searchExpanded)

            if results.isEmpty {
                Spacer()
                Text(model.history.clips.isEmpty ? "History is empty" : "Nothing found").foregroundStyle(.secondary)
                Spacer()
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 14) {
                            ForEach(Array(results.enumerated()), id: \.element.id) { index, clip in
                                ClipCard(clip: clip, selected: index == model.selection, number: index < 9 ? index + 1 : nil)
                                    .id(clip.id)
                                    .onTapGesture(count: 2) { controller.pick(index, plainText: false) }
                                    .onTapGesture { model.selection = index; shrinkEmptySearch() }
                                    .contextMenu { menu(for: clip, at: index) }
                            }
                        }
                        .padding(.horizontal, 18)
                    }
                    .onChange(of: model.selection) { _, selected in
                        guard results.indices.contains(selected) else { return }
                        withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(results[selected].id, anchor: .center) }
                    }
                }
            }
        }
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(VisualEffect())
        .clipShape(RoundedRectangle(cornerRadius: 30))      // also keeps scrolled cards inside the corners
        .overlay(RoundedRectangle(cornerRadius: 30).strokeBorder(.primary.opacity(0.12)))
        .onAppear { DispatchQueue.main.async { searchFocused = true } }
    }

    /// Small until clicked or typed into. Typing works at either size.
    private func searchField(count: Int) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search", text: $model.query)
                .textFieldStyle(.plain)
                .focused($searchFocused)
                .allowsHitTesting(model.searchExpanded)     // while small, the click goes to the capsule
            if model.searchExpanded { Text("\(count)").foregroundStyle(.secondary).monospacedDigit() }
        }
        .padding(.horizontal, 12).padding(.vertical, 5)
        .background(.quaternary, in: Capsule())
        .contentShape(Capsule())
        .onTapGesture { model.searchExpanded = true; searchFocused = true }
        .frame(width: model.searchExpanded ? 300 : 96)
    }

    private func shrinkEmptySearch() {
        if model.query.isEmpty { model.searchExpanded = false }
    }

    private func tab(_ name: String, _ id: String?) -> some View {
        Text(name)
            .padding(.horizontal, 12).padding(.vertical, 5)
            .background(model.board == id ? Color.accentColor.opacity(0.35) : .clear, in: Capsule())
            .contentShape(Capsule())
            .onTapGesture { model.board = id; shrinkEmptySearch() }
    }

    @ViewBuilder private func menu(for clip: Clip, at index: Int) -> some View {
        Button("Paste") { controller.pick(index, plainText: false) }
        Button("Paste as Plain Text") { controller.pick(index, plainText: true) }.disabled(clip.text == nil)
        Menu("Pin to") {
            ForEach(model.history.pinboards) { board in
                Button(board.name) { model.history.pin(clip, to: board.id) }
            }
            if !model.history.pinboards.isEmpty { Divider() }
            Button("New Pinboard…") { controller.newPinboard(pinning: clip) }
        }
        Divider()
        Button(model.board == nil ? "Delete" : "Remove from Pinboard", role: .destructive) {
            model.history.remove(id: clip.id, from: model.board)
        }
    }
}

struct ClipCard: View {
    private static let width: CGFloat = 230
    let clip: Clip
    let selected: Bool
    let number: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(clip.kind.rawValue.capitalized).font(.headline)
                Text(Self.age.localizedString(for: clip.date, relativeTo: Date())).font(.caption).opacity(0.85)
                Spacer(minLength: 30)
            }
            .lineLimit(1)
            .padding(.horizontal, 14)
            .frame(height: 40)
            .overlay(alignment: .trailing) {
                if let icon = Cache.appIcon(clip.appBundleID) {
                    Image(nsImage: icon).resizable().frame(width: 26, height: 26).padding(.trailing, 10)
                }
            }
            .foregroundStyle(.white)
            // Slightly darkened: white text is hard to read on plain teal and green.
            .background(Color.black.opacity(0.14))
            .background(headerColor.gradient)

            preview.frame(width: Self.width, height: 150, alignment: .topLeading).clipped()

            HStack {
                Text(footer).lineLimit(1).truncationMode(.middle)
                Spacer()
                if let n = number { Text("⌘\(n)") }
            }
            .font(.caption).foregroundStyle(.secondary)
            .padding(.horizontal, 14).padding(.bottom, 2).frame(height: 30)
        }
        .frame(width: Self.width, height: 220)
        .background(Color(nsColor: .textBackgroundColor).opacity(0.85))
        .clipShape(RoundedRectangle(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(.primary.opacity(0.1)))
        // Drawn outside the card, so it never covers the content.
        .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2.5).padding(-4))
        .contentShape(Rectangle())
    }

    @ViewBuilder private var preview: some View {
        switch clip.kind {
        case .image:
            ClipThumbnail(clip: clip).background(.quaternary.opacity(0.5))
        case .color:
            Rectangle()
                .fill(Color(hex: clip.text ?? "") ?? .gray)
                .overlay(Text(clip.text ?? "").font(.system(.title3, design: .monospaced)).foregroundStyle(.white).shadow(radius: 2))
        case .code:
            Text(clip.text ?? "").font(.system(size: 34, weight: .semibold, design: .monospaced))
                .lineLimit(1).minimumScaleFactor(0.5)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .file:
            if let path = clip.filePath {
                Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable().scaledToFit()
                    .padding(12).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        case .link:
            let preview = LinkPreviews.shared.previews[clip.id]
            // The picture area keeps its size while loading, so nothing jumps when the picture arrives.
            VStack(alignment: .leading, spacing: 0) {
                ZStack {
                    if let image = preview?.image, preview?.isIcon == true {
                        Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
                            .frame(width: 52, height: 52)
                            .clipShape(RoundedRectangle(cornerRadius: 13))
                    } else if let image = preview?.image {
                        CardPicture(image: image)
                    } else {
                        Image(systemName: "globe").font(.system(size: 34, weight: .light)).foregroundStyle(.tertiary)
                    }
                }
                .frame(maxWidth: .infinity).frame(height: 104)
                .background(.quaternary.opacity(0.5))
                Text(preview?.title ?? clip.text ?? "")
                    .font(.system(size: 12, weight: preview?.title == nil ? .regular : .semibold)).lineLimit(2)
                    .padding(.horizontal, 14).padding(.top, 8)
            }
            .animation(.easeOut(duration: 0.15), value: preview?.image)
            .onAppear { LinkPreviews.shared.load(clip) }
        case .text:
            Text(clip.text.map { String($0.prefix(600)) } ?? "").font(.system(size: 12)).lineLimit(8).padding(.horizontal, 14).padding(.vertical, 10)
        }
    }

    private var footer: String {
        switch clip.kind {
        case .text: return "\(clip.text?.count ?? 0) characters"
        case .link: return clip.text.flatMap { URL(string: $0)?.host } ?? clip.text ?? ""
        case .color: return clip.text ?? ""
        case .code: return "6-digit code"
        case .file: return clip.filePath ?? ""
        case .image:
            return Cache.pixelSize(clip).map { "\(Int($0.width)) × \(Int($0.height))" } ?? ""
        }
    }

    private var headerColor: Color {
        switch clip.kind {
        case .text: return .gray
        case .link: return .blue
        case .color: return .purple
        case .code: return .green
        case .image: return .teal
        case .file: return .orange
        }
    }

    private static let age: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .full
        f.dateTimeStyle = .named                // "now" instead of "in 0 seconds"
        return f
    }()
}

/// Decoded images and app icons, so redraws on selection change don't decode again.
@MainActor
enum Cache {
    private static let images = NSCache<NSString, NSImage>()
    private static let thumbnails: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 200
        return cache
    }()
    private static var sizes: [String: CGSize] = [:]
    private static var icons: [String: NSImage] = [:]

    static func thumbnail(_ id: String) -> NSImage? { thumbnails.object(forKey: id as NSString) }
    static func setThumbnail(_ image: NSImage, for id: String) { thumbnails.setObject(image, forKey: id as NSString) }

    static func pixelSize(_ clip: Clip) -> CGSize? {
        if let hit = sizes[clip.id] { return hit }
        let size = clip.imageData.flatMap(Thumbnail.pixelSize)
        sizes[clip.id] = size
        return size
    }

    /// Full-size image, for the preview.

    static func image(_ clip: Clip) -> NSImage? {
        if let hit = images.object(forKey: clip.id as NSString) { return hit }
        guard let data = clip.imageData, let image = NSImage(data: data) else { return nil }
        images.setObject(image, forKey: clip.id as NSString)
        return image
    }

    static func appIcon(_ bundleID: String?) -> NSImage? {
        guard let id = bundleID else { return nil }
        if let hit = icons[id] { return hit }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        icons[id] = icon
        return icon
    }
}

struct VisualEffect: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .hudWindow
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

extension Color {
    init?(hex: String) {
        let s = hex.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "#", with: "")
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
}
