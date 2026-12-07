import AppKit
import OSLog
import UniformTypeIdentifiers
import WebKit

/// The sizes a card comes in, the ones the feeds and stories of social apps are made for.
/// All are 1080 pixels wide, so a passage keeps its measure at every size.
enum CardSize: String, CaseIterable, Sendable {
    case portrait, square, story

    var name: String {
        switch self {
        case .portrait: "Portrait"
        case .square: "Square"
        case .story: "Story"
        }
    }

    var pixels: (width: Int, height: Int) {
        switch self {
        case .portrait: (1080, 1350)
        case .square: (1080, 1080)
        case .story: (1080, 1920)
        }
    }
}

/// A card's paper: what the reader posts is chosen apart from the theme they read in.
enum CardTheme: String, CaseIterable, Sendable {
    case light, dark

    var name: String { self == .light ? "Light" : "Dark" }
}

/// Share as Image: the reader's selection set on a card (Web/card) in a web view that is never
/// on screen, captured at each size in sRGB and written to PNGs for the preview. The entry
/// loads once; each size is a new layout of the same page. The view is made when a card is first
/// wanted and let go, with the cards, once sharing has rested a while.
@MainActor
final class ShareCard: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    struct Selection: Hashable {
        let dict: String
        let entries: [Int]
        let word: String
        /// The dictionary's short name, the card's byline.
        let name: String
        /// Where the selection lies in the entry and what it reads (frame.js).
        let start: String
        let end: String
        let text: String
        let dark: Bool

        /// The same passage on a card of the other theme.
        var flipped: Selection {
            Selection(dict: dict, entries: entries, word: word, name: name, start: start, end: end, text: text, dark: !dark)
        }
    }

    struct Card {
        let size: CardSize
        let theme: CardTheme
        let file: URL
        /// Exactly what the file holds, for showing without reading it back.
        let image: CGImage
    }

    enum Outcome {
        case card(Card)
        /// Too long to fit: a card is never cut.
        case tooLong
        case failed

        /// Still good to hand out: its file is where it was written.
        var stands: Bool {
            if case let .card(c) = self { FileManager.default.fileExists(atPath: c.file.path) } else { true }
        }
    }

    private static let log = Logger(subsystem: "app.supergloss.SuperGloss", category: "share")
    /// The view in CSS px, as wide as a card and as tall as the tallest (card.js lays each out
    /// from its top-left corner); captured at 2x.
    private static let size = CGSize(width: 540, height: 960)
    /// A card is waited for this long at most.
    private static let patience = Duration.seconds(6)
    /// After this long unused, the view and the cards go: nothing stays resident for a share that isn't coming.
    private static let rest = Duration.seconds(180)

    typealias Each = (CardSize, Outcome) -> Void

    private struct Job {
        let selection: Selection
        let url: URL
        var waiting: [Each]
        let since: ContinuousClock.Instant
        /// Sizes still to lay out, the one being laid out first.
        var queue: [CardSize]
        var made: [(CardSize, Outcome)] = []
    }

    /// Asked for next, after the job at hand.
    private struct Pending {
        let selection: Selection
        let first: CardSize
        var waiting: [Each]
    }

    private let schemes: any WKURLSchemeHandler
    private let store: WKWebsiteDataStore
    private var view: WKWebView?
    private var job: Job?
    private var pending: [Pending] = []
    /// The cards last made, the newest last: both themes of the passage being shared.
    private var kept: [(selection: Selection, made: [(CardSize, Outcome)])] = []
    private var deadline: Task<Void, Never>?
    private var idle: Task<Void, Never>?

    /// Served as the reading page is (`schemes`, the entries' origins), sharing its data store.
    init(schemes: any WKURLSchemeHandler, store: WKWebsiteDataStore) {
        self.schemes = schemes
        self.store = store
    }

    /// Calls `each` with the card for `s` at every size, `first` first and the rest as they are
    /// made: at once for those already made. Cards for another selection give way to it, or, `after`,
    /// it waits its turn behind them (the other theme, made while nobody is waiting on it).
    func render(_ s: Selection, first: CardSize, after: Bool = false, each: @escaping Each) {
        if let k = kept.first(where: { $0.selection == s }), k.made.allSatisfy(\.1.stands) {
            return k.made.sorted { $0.0 == first && $1.0 != first }.forEach(each)
        }
        if job?.selection == s {
            job?.made.forEach(each)
            job?.waiting.append(each)
            return
        }
        if let i = pending.firstIndex(where: { $0.selection == s }) {
            pending[i].waiting.append(each)
            return
        }
        if after, job != nil { return pending.append(Pending(selection: s, first: first, waiting: [each])) }
        pending.removeAll()
        start(Pending(selection: s, first: first, waiting: [each]))
    }

    private func start(_ p: Pending) {
        let s = p.selection, first = p.first
        let web = view ?? makeView()
        var c = URLComponents()
        c.scheme = "sgloss"
        c.host = s.dict
        c.path = "/__card/card.html"
        c.queryItems = [
            .init(name: "e", value: s.entries.map(String.init).joined(separator: ",")),
            .init(name: "word", value: s.word), .init(name: "name", value: s.name),
            .init(name: "start", value: s.start), .init(name: "end", value: s.end), .init(name: "text", value: s.text),
            .init(name: "size", value: first.rawValue),
        ]
        // URLSearchParams reads "+" as a space.
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = c.url else {
            for size in CardSize.allCases { p.waiting.forEach { $0(size, .failed) } }
            return next()
        }
        job = Job(selection: s, url: url, waiting: p.waiting, since: .now, queue: [first] + CardSize.allCases.filter { $0 != first })
        kept.removeAll { $0.selection == s }
        idle?.cancel()
        web.appearance = NSAppearance(named: s.dark ? .darkAqua : .aqua)
        web.load(URLRequest(url: url))
        wait()
    }

    private func makeView() -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = store
        config.setURLSchemeHandler(schemes, forURLScheme: "sgloss")
        config.userContentController.add(WeakMessageHandler(self), name: "card")
        let web = WKWebView(frame: CGRect(origin: .zero, size: Self.size), configuration: config)
        web.navigationDelegate = self
        web.setValue(false, forKey: "drawsBackground")
        view = web
        return web
    }

    /// Gives the size being laid out `patience` to come.
    private func wait() {
        deadline?.cancel()
        deadline = Task { [weak self] in
            try? await Task.sleep(for: Self.patience)
            guard !Task.isCancelled else { return }
            // A page that hangs is left behind with its view: the next card gets a new one.
            self?.view = nil
            self?.fail("timed out")
        }
    }

    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        // Only the card itself, not the entries it holds (they share its origin).
        guard let j = job, message.frameInfo.isMainFrame, message.frameInfo.request.url == j.url,
              let body = message.body as? [String: Any], let state = body["state"] as? String,
              (body["size"] as? String).flatMap(CardSize.init) == j.queue.first else { return }
        switch state {
        case "ready": capture()
        case "too-long": made(.tooLong, "too long")
        default: fail("\(state): \(body["reason"] ?? "")")
        }
    }

    private func capture() {
        guard let web = view, let j = job, let size = j.queue.first else { return }
        let px = size.pixels
        let cfg = WKSnapshotConfiguration()
        cfg.rect = CGRect(x: 0, y: 0, width: Self.size.width, height: Self.size.width * CGFloat(px.height) / CGFloat(px.width))
        // In points, painted at the scale WebKit gives a view in no window, the main screen's:
        // this many points come out 1080 pixels wide.
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        cfg.snapshotWidth = NSNumber(value: Double(px.width) / scale)
        cfg.afterScreenUpdates = true
        let file = Self.file(for: j.selection)
        web.takeSnapshot(with: cfg) { [weak self] image, error in
            // A card for another selection may have taken its place meanwhile.
            guard let image = image?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                if self?.job?.selection == j.selection { self?.fail("snapshot: \(error?.localizedDescription ?? "no image")") }
                return
            }
            Task { [weak self] in
                let out = await Task.detached(priority: .userInitiated) { Self.writePNG(image, size: size, to: file) }.value
                guard let self, self.job?.selection == j.selection, self.job?.queue.first == size else { return }
                if let out { self.made(.card(Card(size: size, theme: j.selection.dark ? .dark : .light, file: file, image: out)), "\(image.width)×\(image.height) px snapshot") }
                else { self.fail("PNG not written") }
            }
        }
    }

    /// The size being laid out is done: on to the next, or the job is.
    private func made(_ outcome: Outcome, _ note: String) {
        guard var j = job, let size = j.queue.first else { return }
        j.queue.removeFirst()
        j.made.append((size, outcome))
        job = j
        Self.log.debug("\(size.rawValue, privacy: .public) card in \(Int((ContinuousClock.now - j.since) / .milliseconds(1))) ms, \(note, privacy: .public)")
        for each in j.waiting { each(size, outcome) }
        // `each` may have asked for another card meanwhile.
        guard job?.selection == j.selection else { return }
        if let next = j.queue.first {
            wait()
            view?.evaluateJavaScript("layoutCard('\(next.rawValue)')")
        } else {
            finish()
        }
    }

    /// Every size not yet made fails with the one being laid out.
    private func fail(_ note: String) {
        guard let j = job else { return }
        Self.log.error("card failed after \(Int((ContinuousClock.now - j.since) / .milliseconds(1))) ms, \(note, privacy: .public)")
        job = nil
        deadline?.cancel()
        for size in j.queue { for each in j.waiting { each(size, .failed) } }
        next()
    }

    private func finish() {
        deadline?.cancel()
        if let j = job {
            kept.append((j.selection, j.made))
            kept = kept.suffix(2)
            job = nil
        }
        next()
    }

    /// On to what waits its turn, or to rest.
    private func next() {
        guard job == nil else { return }
        if !pending.isEmpty { return start(pending.removeFirst()) }
        // The entries' scripts stop with their frames. The page stays: the next card loads in the
        // same web process, where a page of its own (about:blank) would cost a new one, ~40 ms.
        view?.evaluateJavaScript("document.body.replaceChildren()")
        idle?.cancel()
        idle = Task { [weak self] in
            try? await Task.sleep(for: Self.rest)
            guard !Task.isCancelled else { return }
            self?.view = nil
            self?.kept = []
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        // Nothing on the card leaves it: no sounds, links or pages from the web.
        decisionHandler(["sgloss", "about"].contains(action.request.url?.scheme?.lowercased() ?? "") ? .allow : .cancel)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        view = nil
        fail("web content process ended")
    }

    // MARK: the file

    nonisolated private static let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Share as Image", isDirectory: true)

    /// Named for what it shows, which is the name the picker and whoever receives it see, in a
    /// folder of its own: the next card of the same word never replaces one already handed out
    /// (copied, or waiting in a message not yet sent).
    private static func file(for s: Selection) -> URL {
        let name = "\(s.word) – \(s.name)".replacingOccurrences(of: "[/:]", with: "-", options: .regularExpression)
        return folder.appendingPathComponent(UUID().uuidString, isDirectory: true).appendingPathComponent(name).appendingPathExtension("png")
    }

    /// Cards a day old go as the next is written: long past being pasted or sent.
    nonisolated private static func sweep() {
        let fm = FileManager.default, old = Date(timeIntervalSinceNow: -86_400)
        for dir in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey])) ?? []
        where ((try? dir.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantFuture) < old {
            try? fm.removeItem(at: dir)
        }
    }

    /// Exactly the card's pixels, in sRGB, opaque; nil if it couldn't be written.
    nonisolated private static func writePNG(_ image: CGImage, size: CardSize, to url: URL) -> CGImage? {
        sweep()
        let px = size.pixels
        guard (try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)) != nil,
              let srgb = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: px.width, height: px.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: srgb, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.interpolationQuality = image.width == px.width ? .none : .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: px.width, height: px.height))
        guard let out = ctx.makeImage(),
              let dst = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return nil }
        // Unfiltered rows suit a card's flat colours: a quarter of the default's time, and smaller.
        CGImageDestinationAddImage(dst, out, [kCGImagePropertyPNGDictionary: [kCGImagePropertyPNGCompressionFilter: IMAGEIO_PNG_FILTER_NONE]] as CFDictionary)
        return CGImageDestinationFinalize(dst) ? out : nil
    }

    /// The card as a drag out of the preview hands it on: the PNG and its file URL, and nothing
    /// else. `NSItemProvider(contentsOf:)` adds `public.url` too, which some apps take as items of
    /// their own: a browser pasted a card three times that way.
    nonisolated static func item(for file: URL) -> NSItemProvider {
        let item = NSItemProvider()
        item.suggestedName = file.deletingPathExtension().lastPathComponent
        item.registerFileRepresentation(forTypeIdentifier: UTType.png.identifier, fileOptions: [], visibility: .all) {
            $0(file, false, nil)
            return nil
        }
        item.registerDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier, visibility: .all) {
            $0(file.dataRepresentation, nil)
            return nil
        }
        return item
    }
}
