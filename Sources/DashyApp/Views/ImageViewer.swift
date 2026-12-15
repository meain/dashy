import AppKit
import DashyCore
import SwiftUI

/// One image the viewer can show: one sent with a user message, or one a Read tool call read from disk.
struct ViewerItem: Identifiable, Hashable {
    /// `link` is the `src` of a markdown image: an http(s) URL, a `file://` URL or a path.
    /// `diagram` is the source of a ```mermaid block, drawn by `MermaidRenderer`.
    enum Source: Hashable { case encoded(EntryImage), path(String), link(String), diagram(String) }
    let id: String
    let name: String
    let source: Source

    static func read(toolId: String, path: String) -> ViewerItem {
        ViewerItem(id: "read-\(toolId)", name: (ReadPreview.resolved(path) as NSString).lastPathComponent, source: .path(path))
    }
    static func sent(_ image: EntryImage) -> ViewerItem {
        ViewerItem(id: "sent-\(image.id.uuidString)", name: "Pasted image", source: .encoded(image))
    }
    static func markdown(src: String, alt: String) -> ViewerItem {
        ViewerItem(id: markdownId(src), name: alt.isEmpty ? (src as NSString).lastPathComponent : alt, source: .link(src))
    }
    static func markdownId(_ src: String) -> String { "md-\(src)" }

    var isDiagram: Bool { if case .diagram = source { true } else { false } }

    /// What the copy icon copies: a diagram's mermaid source, an image's path or URL. Nil for a pasted image.
    var copyText: String? {
        switch source {
        case .diagram(let code): code
        case .link(let s): s
        case .path(let p): ReadPreview.resolved(p)
        case .encoded: nil
        }
    }
    static func diagram(_ code: String) -> ViewerItem { ViewerItem(id: diagramId(code), name: "Diagram", source: .diagram(code)) }
    static func diagramId(_ code: String) -> String { "mmd-\(code.hashValue)" }

    /// Loads a markdown image source of any of the three kinds. Kept in `linkCache`, so a message scrolled back
    /// into view (or redrawn after an agent switch) doesn't fetch or read the image again; a local file is keyed
    /// by its modification date too, so one rewritten on disk loads afresh.
    /// The image if `loadLink` has already loaded it, without waiting: a recycled transcript row can start with its
    /// picture instead of a one-line placeholder that would change the row's height twice.
    nonisolated static func cachedLink(_ src: String) -> NSImage? {
        if src.hasPrefix("http://") || src.hasPrefix("https://") { return linkCache.object(forKey: src as NSString) }
        var path = src
        if let url = URL(string: src), url.isFileURL { path = url.path }
        path = (path as NSString).expandingTildeInPath
        let modified = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
        return linkCache.object(forKey: "\(path)|\(modified?.timeIntervalSinceReferenceDate ?? 0)" as NSString)
    }

    nonisolated static func loadLink(_ src: String) async -> NSImage? {
        if src.hasPrefix("http://") || src.hasPrefix("https://") {
            let key = src as NSString
            if let hit = linkCache.object(forKey: key) { return hit }
            guard let url = URL(string: src), let (data, _) = try? await URLSession.shared.data(from: url),
                  let img = NSImage(data: data) else { return nil }
            linkCache.setObject(img, forKey: key, cost: cost(img))
            return img
        }
        var path = src
        if let url = URL(string: src), url.isFileURL { path = url.path }
        path = (path as NSString).expandingTildeInPath
        return await Task.detached {
            let modified = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
            let key = "\(path)|\(modified?.timeIntervalSinceReferenceDate ?? 0)" as NSString
            if let hit = linkCache.object(forKey: key) { return hit }
            guard let img = NSImage(contentsOfFile: path) else { return nil }
            linkCache.setObject(img, forKey: key, cost: cost(img))
            return img
        }.value
    }

    /// Markdown images by source. NSCache is thread-safe and drops entries under memory pressure.
    nonisolated(unsafe) static let linkCache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.totalCostLimit = 200 << 20
        return c
    }()

    /// Roughly the decoded size in bytes.
    nonisolated private static func cost(_ img: NSImage) -> Int {
        let rep = img.representations.first
        return max(1, (rep?.pixelsWide ?? Int(img.size.width)) * (rep?.pixelsHigh ?? Int(img.size.height)) * 4)
    }

    /// The id of the viewer item for a Read tool call, so a thumbnail can say which one it is.
    static func readId(_ toolId: String) -> String { "read-\(toolId)" }
    static func sentId(_ image: EntryImage) -> String { "sent-\(image.id.uuidString)" }

    nonisolated static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic", "tiff", "bmp"]

    nonisolated func load() async -> NSImage? {
        switch source {
        case .encoded(let e):
            guard let data = Data(base64Encoded: e.base64) else { return nil }
            return NSImage(data: data)
        case .path(let p):
            let url = URL(fileURLWithPath: ReadPreview.resolved(p))
            return await Task.detached { NSImage(contentsOf: url) }.value
        case .link(let s):
            return await Self.loadLink(s)
        case .diagram(let code):
            return try? await MermaidRenderer.shared.image(for: code)
        }
    }
}

/// The agent whose thread a message is drawn in, so a markdown image can open the viewer among the thread's images.
private struct ViewerAgentKey: EnvironmentKey { static let defaultValue: AgentSession? = nil }
extension EnvironmentValues {
    var viewerAgent: AgentSession? {
        get { self[ViewerAgentKey.self] }
        set { self[ViewerAgentKey.self] = newValue }
    }
}

extension AgentSession {
    /// The `![alt](src)` image lines of a message, the same ones `MarkdownText` and `UserText` draw.
    static func markdownImages(in text: String) -> [ViewerItem] {
        guard text.contains("![") else { return [] }
        return text.components(separatedBy: "\n").compactMap { line in
            MarkdownParser.imageLine(line.trimmingCharacters(in: .whitespaces)).map { ViewerItem.markdown(src: $0.src, alt: $0.alt) }
        }
    }

    /// The images and mermaid diagrams of an agent message, in the order `MarkdownText` draws them.
    static func agentPictures(in text: String) -> [ViewerItem] {
        guard text.contains("![") || text.contains("mermaid") else { return [] }
        return MarkdownParser.blocks(text).compactMap { b in
            switch b {
            case .image(let alt, let src): .markdown(src: src, alt: alt)
            case .code(let lang, let body) where lang.lowercased() == "mermaid" && MermaidRenderer.isInstalled: .diagram(body)
            default: nil
            }
        }
    }

    /// Every image in the thread, in order: what was sent with messages and what Read calls read.
    func viewerItems() -> [ViewerItem] {
        var out: [ViewerItem] = []
        let tools = shownTools
        for e in shownEntries {
            switch e.kind {
            case .user:
                out += e.images.map(ViewerItem.sent)
                out += Self.markdownImages(in: e.text)
            case .agent:
                out += Self.agentPictures(in: e.text)
            case .tool(let id):
                guard let t = tools[id], t.kind == .read, t.command == nil, t.fileDiffs.isEmpty, let p = t.paths.first,
                      ViewerItem.imageExtensions.contains((p as NSString).pathExtension.lowercased()) else { continue }
                out.append(.read(toolId: id, path: p))
            default:
                continue
            }
        }
        // The same picture shown twice in a thread is one stop in the viewer.
        var seen = Set<String>()
        return out.filter { seen.insert($0.id).inserted }
    }
}

/// The open viewer: the images of one thread and which one is showing.
@MainActor @Observable
final class ImageViewerState {
    let id = UUID()
    let items: [ViewerItem]
    var index: Int
    var images: [String: NSImage] = [:]
    var failed: Set<String> = []
    /// Zoom to open the first image at instead of fitting it (the snapshot scenes use it).
    var startZoom: CGFloat?

    init(items: [ViewerItem], index: Int) { self.items = items; self.index = min(max(index, 0), max(items.count - 1, 0)) }

    var current: ViewerItem? { items.indices.contains(index) ? items[index] : nil }

    func step(_ d: Int) {
        guard items.count > 1 else { return }
        index = (index + d + items.count) % items.count
    }

    func ensureLoaded(_ item: ViewerItem) async {
        guard images[item.id] == nil, !failed.contains(item.id) else { return }
        if let img = await item.load() { images[item.id] = img } else { failed.insert(item.id) }
    }
}

extension AppModel {
    /// Opens the viewer on the image with this id, among all the images of the agent's thread.
    func openImage(_ itemId: String, in agent: AgentSession) {
        let items = agent.viewerItems()
        guard let i = items.firstIndex(where: { $0.id == itemId }) else { return }
        imageViewer = ImageViewerState(items: items, index: i)
    }
}

/// A dimmed backdrop and a panel over three quarters of the window: zoom, pan, step between the thread's images.
/// Only the ✕ button and Esc close it, so a stray click can't.
struct ImageViewerView: View {
    let state: ImageViewerState
    @Environment(AppModel.self) private var model
    @ViewState private var zoom: CGFloat = 1
    @ViewState private var offset: CGSize = .zero
    /// Whether the user changed the zoom since the image opened (a window resize re-fits otherwise).
    @ViewState private var userZoomed = false
    @ViewState private var canvas: CGSize = .zero

    private static let stripHeight: CGFloat = 84
    private static let minZoom: CGFloat = 0.05, maxZoom: CGFloat = 16

    private var image: NSImage? { state.current.flatMap { state.images[$0.id] } }
    private var showStrip: Bool { state.items.count > 1 }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.opacity(0.4)
                    .contentShape(Rectangle())
                    .onTapGesture {} // swallow clicks; closing is the ✕ button and Esc
                panel
                    .frame(width: geo.size.width * 0.75, height: geo.size.height * 0.75)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                    .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.white.opacity(0.12)))
                    .shadow(color: .black.opacity(0.45), radius: 24, y: 8)
            }
        }
        .environment(\.colorScheme, .dark)
        .transition(.opacity)
        .onAppear {
            // The caret may be in the message box, which would take Esc and the keys.
            NSApp.keyWindow?.makeFirstResponder(nil)
            installKeys()
        }
        .onDisappear {
            for c in Self.keys { KeyRouter.shared.clearLetter(c, owner: state.id) }
        }
        .task(id: state.current?.id) {
            guard let item = state.current else { return }
            userZoomed = false
            offset = .zero
            await state.ensureLoaded(item)
            fit()
            // Thumbnails of the others, so the strip fills in.
            for other in state.items { await state.ensureLoaded(other) }
        }
    }

    private var panel: some View {
        ZStack {
            Color(white: 0.09)
            GeometryReader { g in
                let area = CGSize(width: g.size.width, height: g.size.height - (showStrip ? Self.stripHeight : 0))
                ZStack {
                    if let img = image, img.representations.first is NSPDFImageRep {
                        // A diagram: drawn by AppKit at the current zoom, since SwiftUI would scale a bitmap of it.
                        VectorImageSurface(image: img, zoom: zoom, offset: offset)
                    } else if let img = image {
                        Image(nsImage: img)
                            .resizable()
                            .interpolation(zoom >= 2 ? .none : .high)
                            .frame(width: img.size.width * zoom, height: img.size.height * zoom)
                            .offset(offset)
                    } else if let item = state.current, state.failed.contains(item.id) {
                        Text("Couldn't load this image").font(Typo.ui(size: 13)).foregroundStyle(.secondary)
                    } else {
                        Text("Loading…").font(Typo.ui(size: 13)).foregroundStyle(.secondary)
                    }
                }
                .frame(width: area.width, height: area.height)
                .clipped()
                .overlay(ZoomSurface(
                    onZoom: { f, p in zoomBy(f, at: p, in: area) },
                    onPan: { d in pan(by: d, in: area) },
                    onDoubleClick: { p in toggle(at: p, in: area) }))
                .onAppear { canvas = area }
                .onChange(of: area) { _, new in canvas = new; if !userZoomed { fit() } else { clamp() } }
                .overlay(alignment: .topLeading) { zoomControls.padding(14) }
                .overlay(alignment: .topTrailing) { closeButton.padding(14) }
                .frame(maxHeight: .infinity, alignment: .top)
                if showStrip {
                    strip.frame(width: g.size.width, height: Self.stripHeight).position(x: g.size.width / 2, y: g.size.height - Self.stripHeight / 2)
                }
            }
        }
    }

    // MARK: chrome

    private var closeButton: some View {
        Button { model.imageViewer = nil } label: { Icon("xmark") }
            .buttonStyle(.dashy)
            .help("Close (Esc)")
            .glass()
    }

    private var zoomControls: some View {
        HStack(spacing: 2) {
            Button { zoomStep(1 / 1.25) } label: { Icon("minus", size: .small) }.help("Zoom out (−)")
            Text("\(Int((zoom * 100).rounded()))%")
                .font(Typo.mono(size: 11.5)).foregroundStyle(.secondary).frame(minWidth: 48)
            Button { zoomStep(1.25) } label: { Icon("plus", size: .small) }.help("Zoom in (+)")
            separator
            Button("Fit") { fit() }.help("Fit to window (0)")
            Button("100%") { zoomTo(1) }.help("Actual size")
            if let text = state.current?.copyText {
                separator
                ImageCopyChip(text: text, help: state.current?.isDiagram == true ? "Copy mermaid source" : "Copy path")
            }
            if let item = state.current, showStrip {
                separator
                Text("\(state.index + 1) / \(state.items.count)").font(Typo.mono(size: 11.5)).foregroundStyle(.secondary).padding(.horizontal, 4)
                    .help(item.name)
            }
        }
        .buttonStyle(.dashyBorderless)
        .controlSize(.small)
        .padding(4)
        .glass()
    }

    /// Not a `Divider`: a vertical one stretches the layout.
    private var separator: some View {
        Rectangle().fill(Color.white.opacity(0.18)).frame(width: 1, height: 14).padding(.horizontal, 4)
    }

    private var strip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(Array(state.items.enumerated()), id: \.element.id) { i, item in
                        Button { state.index = i } label: {
                            ZStack {
                                Color.white.opacity(0.08)
                                if let img = state.images[item.id] {
                                    Image(nsImage: img).resizable().scaledToFill()
                                }
                            }
                            .frame(width: 96, height: 62)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                            .opacity(i == state.index ? 1 : 0.55)
                            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.accentColor, lineWidth: i == state.index ? 2 : 0))
                        }
                        .buttonStyle(.plain)
                        .help(item.name)
                        .id(item.id)
                    }
                }
                .padding(.horizontal, 16)
                .frame(minWidth: 0, maxWidth: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black.opacity(0.35))
            .wheelScrollsHorizontally()
            .onChange(of: state.index) { _, i in
                if state.items.indices.contains(i) { withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(state.items[i].id) } }
            }
        }
    }

    // MARK: zoom and pan

    /// The scale that shows the whole image in the area, never above actual size.
    private func fitScale(_ img: NSImage, _ area: CGSize) -> CGFloat {
        guard img.size.width > 0, img.size.height > 0, area.width > 0, area.height > 0 else { return 1 }
        return min(1, (area.width - 32) / img.size.width, (area.height - 32) / img.size.height)
    }

    private func fit() {
        guard let img = image else { return }
        if let z = state.startZoom { state.startZoom = nil; zoom = z; offset = .zero; userZoomed = true; return }
        zoom = fitScale(img, canvas)
        offset = .zero
        userZoomed = false
    }

    private func zoomTo(_ s: CGFloat) { zoomBy(s / zoom, at: CGPoint(x: canvas.width / 2, y: canvas.height / 2), in: canvas) }
    private func zoomStep(_ f: CGFloat) { zoomBy(f, at: CGPoint(x: canvas.width / 2, y: canvas.height / 2), in: canvas) }

    /// Zooms by `factor` keeping the image point under `p` (in the canvas, top-left origin) where it is.
    private func zoomBy(_ factor: CGFloat, at p: CGPoint, in area: CGSize) {
        guard image != nil else { return }
        let new = min(max(zoom * factor, Self.minZoom), Self.maxZoom)
        let k = new / zoom
        let c = CGPoint(x: p.x - area.width / 2, y: p.y - area.height / 2)
        offset = CGSize(width: c.x - (c.x - offset.width) * k, height: c.y - (c.y - offset.height) * k)
        zoom = new
        userZoomed = true
        clamp()
    }

    private func pan(by d: CGSize, in area: CGSize) {
        offset = CGSize(width: offset.width + d.width, height: offset.height + d.height)
        userZoomed = true
        clamp()
    }

    private func toggle(at p: CGPoint, in area: CGSize) {
        guard let img = image else { return }
        let f = fitScale(img, area)
        if abs(zoom - 1) < 0.01 { fit() } else if abs(zoom - f) < 0.01 || zoom < 1 { zoomBy(1 / zoom, at: p, in: area) } else { fit() }
    }

    /// Keeps the image from leaving the area: centred while it is smaller, edge to edge while larger.
    private func clamp() {
        guard let img = image else { return }
        let sw = img.size.width * zoom, sh = img.size.height * zoom
        let mx = max(0, (sw - canvas.width) / 2), my = max(0, (sh - canvas.height) / 2)
        offset = CGSize(width: min(max(offset.width, -mx), mx), height: min(max(offset.height, -my), my))
    }

    // MARK: keys

    private static let left = Character(UnicodeScalar(0xF702)!), right = Character(UnicodeScalar(0xF703)!)
    private static let keys: [Character] = ["+", "=", "-", "0", left, right]

    private func installKeys() {
        let r = KeyRouter.shared, id = state.id
        r.setLetter("+", owner: id) { zoomStep(1.25) }
        r.setLetter("=", owner: id) { zoomStep(1.25) }
        r.setLetter("-", owner: id) { zoomStep(1 / 1.25) }
        r.setLetter("0", owner: id) { fit() }
        r.setLetter(Self.left, owner: id) { state.step(-1) }
        r.setLetter(Self.right, owner: id) { state.step(1) }
    }
}

private extension View {
    /// The dark rounded plate the viewer's controls sit on.
    func glass() -> some View {
        background(Color(white: 0.17).opacity(0.94), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.white.opacity(0.1)))
            .shadow(color: .black.opacity(0.4), radius: 8, y: 2)
    }
}

/// Draws a vector image (a PDF) at `zoom` around the centre, shifted by `offset`, re-drawn sharp at every zoom.
/// Only the visible area is ever backed by pixels, however far in you zoom.
private struct VectorImageSurface: NSViewRepresentable {
    let image: NSImage
    let zoom: CGFloat
    let offset: CGSize

    func makeNSView(context: Context) -> DrawView { DrawView() }
    func updateNSView(_ v: DrawView, context: Context) {
        v.image = image; v.zoom = zoom; v.offset = offset
        v.needsDisplay = true
    }

    final class DrawView: NSView {
        var image: NSImage?
        var zoom: CGFloat = 1
        var offset: CGSize = .zero
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func draw(_ dirtyRect: NSRect) {
            guard let image else { return }
            let w = image.size.width * zoom, h = image.size.height * zoom
            let rect = NSRect(x: bounds.midX - w / 2 + offset.width, y: bounds.midY - h / 2 + offset.height, width: w, height: h)
            NSGraphicsContext.current?.imageInterpolation = .high
            image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }
}

/// Catches the pinch, scroll wheel and drag over the image. Points are in the view, top-left origin.
private struct ZoomSurface: NSViewRepresentable {
    var onZoom: (CGFloat, CGPoint) -> Void
    var onPan: (CGSize) -> Void
    var onDoubleClick: (CGPoint) -> Void

    func makeNSView(context: Context) -> SurfaceView { SurfaceView() }
    func updateNSView(_ v: SurfaceView, context: Context) {
        v.onZoom = onZoom; v.onPan = onPan; v.onDoubleClick = onDoubleClick
    }

    final class SurfaceView: NSView {
        var onZoom: ((CGFloat, CGPoint) -> Void)?
        var onPan: ((CGSize) -> Void)?
        var onDoubleClick: ((CGPoint) -> Void)?
        override var isFlipped: Bool { true }
        override var acceptsFirstResponder: Bool { false }

        private func point(_ e: NSEvent) -> CGPoint { convert(e.locationInWindow, from: nil) }

        override func magnify(with e: NSEvent) { onZoom?(1 + e.magnification, point(e)) }

        override func scrollWheel(with e: NSEvent) {
            if e.modifierFlags.contains(.command) || !e.hasPreciseScrollingDeltas {
                // A wheel or ⌘-scroll zooms; a trackpad's two-finger scroll pans.
                onZoom?(exp(e.scrollingDeltaY * (e.hasPreciseScrollingDeltas ? 0.01 : 0.05)), point(e))
            } else {
                onPan?(CGSize(width: e.scrollingDeltaX, height: e.scrollingDeltaY))
            }
        }

        override func mouseDown(with e: NSEvent) {
            if e.clickCount == 2 { onDoubleClick?(point(e)) }
        }
        override func mouseDragged(with e: NSEvent) { onPan?(CGSize(width: e.deltaX, height: e.deltaY)) }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    }
}
