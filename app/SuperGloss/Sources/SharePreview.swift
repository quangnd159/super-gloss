import AppKit
import Carbon.HIToolbox
import SwiftUI

/// Share as Image's preview: the card at the size and theme the reader last chose, the others made
/// behind it, so changing either is instant. It opens once its first card is made.
@MainActor @Observable
final class SharePreview {
    struct Key: Hashable {
        let theme: CardTheme
        let size: CardSize
    }

    let word: String
    private(set) var cards: [Key: ShareCard.Card] = [:]
    /// Cards that can't be made: the passage is too long for their size, or the card failed.
    private(set) var tooLong: Set<Key> = []
    private(set) var failed: Set<Key> = []
    /// The size and theme chosen.
    private(set) var size: CardSize
    private(set) var theme: CardTheme
    /// The card on screen: the chosen one once it is made, the one before until then.
    private(set) var shownKey: Key
    /// Opened, or told it can't be; never again either way.
    @ObservationIgnored var settledOpen = false
    /// What had the keyboard when the preview took it, to have it back when the preview closes.
    @ObservationIgnored weak var returnTo: NSResponder?

    init(word: String, size: CardSize, theme: CardTheme) {
        self.word = word
        self.size = size
        self.theme = theme
        shownKey = Key(theme: theme, size: size)
    }

    var chosen: Key { Key(theme: theme, size: size) }
    var shown: ShareCard.Card? { cards[shownKey] }
    func available(_ s: CardSize) -> Bool {
        let k = Key(theme: theme, size: s)
        return !tooLong.contains(k) && !failed.contains(k)
    }
    /// Every size of `t` is made or can't be.
    func allMade(_ t: CardTheme) -> Bool {
        CardSize.allCases.allSatisfy { s in
            let k = Key(theme: t, size: s)
            return cards[k] != nil || tooLong.contains(k) || failed.contains(k)
        }
    }

    func take(_ k: Key, _ outcome: ShareCard.Outcome) {
        switch outcome {
        case let .card(c): cards[k] = c
        case .tooLong: tooLong.insert(k)
        case .failed: failed.insert(k)
        }
        if !available(size) {
            // Chosen before it turned out too long: back to the card on screen.
            if settledOpen { size = shownKey.size }
            // Too long for the size last used, it opens at the first that fits (the next taller one).
            else if k.theme == theme, cards[k] != nil { size = k.size }
        }
        if cards[chosen] != nil { shownKey = chosen }
    }

    func select(_ s: CardSize) {
        guard available(s) else { return }
        size = s
        if cards[chosen] != nil { shownKey = chosen }
    }

    func select(_ t: CardTheme) {
        theme = t
        if !available(size) { size = shownKey.size }
        if cards[chosen] != nil { shownKey = chosen }
    }

    /// The next size along (`by` is ±1) that makes a card, if any.
    func neighbour(_ by: Int) -> CardSize? {
        let all = CardSize.allCases
        var i = all.firstIndex(of: size)! + by
        while all.indices.contains(i) {
            if available(all[i]) { return all[i] }
            i += by
        }
        return nil
    }
}

// MARK: - The view

/// Over the whole window: the page recedes under a veil of paper, the card stands in the middle,
/// and a capsule under it holds the sizes, the themes, Save and Copy.
/// Keys (KeyTarget): ←→ change size, ↑↓ light or dark, Return or ⌘C copies, ⌘S saves to Downloads, Esc closes. The mouse: the
/// sizes, the buttons, the ✕ or a click beside the card to close, and the card can be dragged out.
struct ShareLayer: View {
    let model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Paper over the page in light; in dark, a shade below the card's paper, so the card stands
    /// above it rather than in it.
    private static let veil = Color(nsColor: NSColor(name: "shareVeil") { a in
        a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0x12 / 255, green: 0x12 / 255, blue: 0x12 / 255, alpha: 0.78)
            : NSColor(white: 1, alpha: 0.6)
    })

    var body: some View {
        ZStack {
            if let preview = model.sharing {
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .overlay(Self.veil)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { model.endShare() }
                    .accessibilityHidden(true)
                    .transition(.asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.2)),
                                            removal: .opacity.animation(.easeOut(duration: 0.16))))
                SharePanel(preview: preview, model: model)
                    .id(ObjectIdentifier(preview))
                    .transition(reduceMotion ? .opacity : .asymmetric(
                        insertion: .scale(scale: 0.96).combined(with: .opacity)
                            .animation(.spring(duration: 0.34, bounce: 0.14)),
                        removal: .scale(scale: 0.98).combined(with: .opacity)
                            .animation(.easeOut(duration: 0.16))))
            }
        }
        .animation(.easeOut(duration: 0.16), value: model.sharing.map(ObjectIdentifier.init))
    }
}

private struct SharePanel: View {
    let preview: SharePreview
    let model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Copy says it's done where the reader is looking, a moment before the preview goes.
    @State private var copied = false

    /// Room around the card: the title bar's above, the capsule's below.
    private let top: CGFloat = 52, gap: CGFloat = 24, bar: CGFloat = 44, bottom: CGFloat = 22, side: CGFloat = 40

    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                if let card = preview.shown {
                    cardView(card, fitting: CGSize(width: geo.size.width - 2 * side,
                                                   height: geo.size.height - top - gap - bar - bottom))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                // In a window too narrow for the capsule, the sizes keep their shapes and lose their names,
                // as a toolbar's items do.
                ViewThatFits(in: .horizontal) {
                    controls(compact: false)
                    controls(compact: true)
                }
                .padding(.horizontal, 16)
                .padding(.top, gap)
            }
            .padding(.top, top)
            .padding(.bottom, bottom)
        }
        .background(KeyTarget(key: key, copy: copy) { preview.returnTo = $0 })
    }

    /// The preview's keys; false lets the window have the key.
    private func key(_ e: NSEvent) -> Bool {
        let mods = e.modifierFlags.intersection([.command, .control, .option, .shift])
        if mods == .command, e.charactersIgnoringModifiers == "s" {
            if !e.isARepeat { save() }
            return true
        }
        guard mods.subtracting(.shift).isEmpty else { return false }
        switch Int(e.keyCode) {
        case kVK_LeftArrow, kVK_RightArrow:
            if let s = preview.neighbour(Int(e.keyCode) == kVK_RightArrow ? 1 : -1) { choose(s, glide: false) }
        case kVK_UpArrow, kVK_DownArrow:
            choose(Int(e.keyCode) == kVK_UpArrow ? .light : .dark, glide: false)
        case kVK_Return, kVK_ANSI_KeypadEnter:
            if !e.isARepeat { copy() }
        case kVK_Escape:
            model.endShare()
        default:
            return false
        }
        return true
    }

    /// Return, ⌘C or Edit › Copy: the card on screen on the pasteboard as one item, the PNG and its
    /// file URL (a browser pastes one image, a Finder window the file); then the preview is done.
    private func copy() {
        guard let card = preview.shown, let png = try? Data(contentsOf: card.file) else { return NSSound.beep() }
        let item = NSPasteboardItem()
        item.setData(png, forType: .png)
        item.setString(card.file.absoluteString, forType: .fileURL)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([item])
        AccessibilityNotification.Announcement("Copied").post()
        guard !copied else { return }
        withAnimation(reduceMotion ? .easeOut(duration: 0.12) : .spring(duration: 0.3, bounce: 0.1)) { copied = true }
        Task { [model, preview] in
            try? await Task.sleep(for: .milliseconds(750))
            if model.sharing === preview { model.endShare() }
        }
    }

    /// ⌘S: the card on screen into Downloads, named for what it shows, as screenshots go straight to
    /// their folder; the notice says where, with the way to it. Anywhere else, the card is dragged.
    private func save() {
        guard let card = preview.shown else { return NSSound.beep() }
        model.endShare()
        Task { [model] in
            // Off the main thread: the first write to Downloads waits on macOS asking the reader.
            let saved = await Task.detached(priority: .userInitiated) { Self.saveToDownloads(card.file) }.value
            switch saved {
            case let .success(url):
                model.tell("Saved to Downloads", action: .init(title: "Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                })
            case let .failure(error):
                let denied = (error as? CocoaError)?.code == .fileWriteNoPermission
                model.tell(denied ? "Super Gloss isn't allowed to save to Downloads" : "The image couldn't be saved to Downloads")
            }
        }
    }

    /// As Finder names a copy: "light – Oxford.png", then "light – Oxford 2.png", never replacing one.
    nonisolated private static func saveToDownloads(_ file: URL) -> Result<URL, Error> {
        let fm = FileManager.default
        let name = file.deletingPathExtension().lastPathComponent
        do {
            let png = try Data(contentsOf: file)
            let downloads = try fm.url(for: .downloadsDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
            var n = 1
            while true {
                let url = downloads.appendingPathComponent(n == 1 ? name : "\(name) \(n)").appendingPathExtension("png")
                do {
                    try png.write(to: url, options: .withoutOverwriting)
                    return .success(url)
                } catch CocoaError.fileWriteFileExists {
                    n += 1
                }
            }
        } catch {
            return .failure(error)
        }
    }

    private func cardView(_ card: ShareCard.Card, fitting room: CGSize) -> some View {
        let px = card.size.pixels
        // Never past the card's own CSS size: half its pixels, sharp on a Retina screen.
        let k = max(0, min(room.width / CGFloat(px.width), room.height / CGFloat(px.height), 0.5))
        let w = (CGFloat(px.width) * k).rounded(), h = (CGFloat(px.height) * k).rounded()
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return ZStack {
            // Changing size, one card gives way to the next as the frame takes the new shape.
            Image(decorative: card.image, scale: 1)
                .resizable()
                .interpolation(.high)
                .scaledToFill()
                .frame(width: w, height: h)
                .id(SharePreview.Key(theme: card.theme, size: card.size))
                .transition(.opacity)
        }
        .frame(width: w, height: h)
        .clipShape(shape)
        .overlay(shape.strokeBorder(.primary.opacity(0.1), lineWidth: 0.5))
        .background(shape.fill(Color.paper)
            .shadow(color: .black.opacity(0.06), radius: 1.5, y: 1)
            .shadow(color: .black.opacity(0.16), radius: 30, y: 16))
        .onDrag { ShareCard.item(for: card.file) }
        .pointerStyle(.grabIdle)
        .accessibilityElement()
        .accessibilityLabel("\(preview.word), \(card.theme.name.lowercased()) \(card.size.name.lowercased()) card")
        .accessibilityAddTraits(.isImage)
    }

    private func controls(compact: Bool) -> some View {
        HStack(spacing: 0) {
            Segments(items: CardSize.allCases, selected: preview.size, inset: compact ? 10 : 12, available: preview.available) { s in
                let named = compact ? "\(s.name), " : ""
                return preview.available(s) ? "\(named)\(s.pixels.width) × \(s.pixels.height) (← →)" : "Select less to fit this size"
            } label: { $0.name } choose: { choose($0, glide: true) } content: { s in
                HStack(spacing: 7) {
                    SizeGlyph(size: s)
                    if !compact { Text(s.name) }
                }
            }
            Divider()
                .frame(height: 20)
                .padding(.horizontal, 8)
            Segments(items: CardTheme.allCases, selected: preview.theme, inset: 9, available: { _ in true }) {
                "\($0.name) card (↑ ↓)"
            } label: { $0.name } choose: { choose($0, glide: true) } content: { Swatch(theme: $0) }
            Divider()
                .frame(height: 20)
                .padding(.horizontal, 8)
            HStack(spacing: 4) {
                CapsuleButton(prominent: false, help: "Save to Downloads (⌘S)", action: save) { Text("Save") }
                CapsuleButton(prominent: true, help: "Copy (Return)", action: copy) {
                    // As wide as it will be once it says it's done, so nothing beside it moves.
                    ZStack {
                        Label("Copied", systemImage: "checkmark").hidden()
                        if copied {
                            Label("Copied", systemImage: "checkmark")
                                .transition(reduceMotion ? AnyTransition.opacity : AnyTransition(.blurReplace))
                        } else {
                            Text("Copy")
                                .transition(reduceMotion ? AnyTransition.opacity : AnyTransition(.blurReplace))
                        }
                    }
                    .labelStyle(CopiedLabel())
                }
            }
            CloseButton { model.endShare() }
                .help("Close (Esc)")
                .padding(.leading, 6)
        }
        .font(.system(size: 13, weight: .medium))
        .padding(.leading, 6)
        .padding(.trailing, 9)
        .frame(height: bar)
        .modifier(PillSurface(tint: .gray))
    }

    /// A click glides to the new size; a key is answered at once.
    private func choose(_ s: CardSize, glide: Bool) {
        guard s != preview.size else { return }
        let motion: Animation? = glide ? (reduceMotion ? .easeOut(duration: 0.15) : .spring(duration: 0.32, bounce: 0.1)) : nil
        withAnimation(motion) { preview.select(s) }
        model.cardSize = s
    }

    /// A click crossfades to the other paper; a key is answered at once.
    private func choose(_ t: CardTheme, glide: Bool) {
        guard t != preview.theme else { return }
        withAnimation(glide ? .easeOut(duration: 0.18) : nil) { preview.select(t) }
        model.cardTheme = t
    }
}

/// A row of choices with one highlight that slides to the chosen one (a click glides it; a key, set
/// without animation, moves it at once).
private struct Segments<Item: Hashable, Content: View>: View {
    let items: [Item]
    let selected: Item
    /// Room either side of a chip's content.
    let inset: CGFloat
    let available: (Item) -> Bool
    let help: (Item) -> String
    let label: (Item) -> String
    let choose: (Item) -> Void
    @ViewBuilder let content: (Item) -> Content
    /// Where each chip lies in the row.
    @State private var frames: [Item: CGRect] = [:]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(items, id: \.self) { item in
                SegmentChip(selected: item == selected, available: available(item), inset: inset,
                            help: help(item), label: label(item)) { choose(item) } content: { content(item) }
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("segments")) } action: { frames[item] = $0 }
            }
        }
        .coordinateSpace(.named("segments"))
        .background(alignment: .topLeading) {
            if let f = frames[selected] {
                Capsule()
                    .fill(.primary.opacity(0.09))
                    .frame(width: f.width, height: 30)
                    .offset(x: f.minX, y: f.midY - 15)
            }
        }
    }
}

private struct SegmentChip<Content: View>: View {
    let selected: Bool
    let available: Bool
    let inset: CGFloat
    let help: String
    let label: String
    let action: () -> Void
    @ViewBuilder let content: Content
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            content
                .foregroundStyle(selected ? Color.primary : Color.secondary.opacity(available ? 1 : 0.4))
                .padding(.horizontal, inset)
                .frame(height: 30)
                // The chosen one's highlight is the row's (Segments); this is only the pointer's.
                .background(Capsule().fill(.primary.opacity(hover && available && !selected ? 0.045 : 0)))
                // The capsule's whole height takes the click.
                .frame(height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(Pressable())
        .disabled(!available)
        .onHover { hover = $0 }
        .help(help)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A size's shape, drawn small.
private struct SizeGlyph: View {
    let size: CardSize

    var body: some View {
        let px = size.pixels, tall: CGFloat = 13, long = CGFloat(max(px.width, px.height))
        RoundedRectangle(cornerRadius: 2.5, style: .continuous)
            .strokeBorder(lineWidth: 1.3)
            .frame(width: (tall * CGFloat(px.width) / long).rounded(), height: (tall * CGFloat(px.height) / long).rounded())
            .frame(width: tall, height: tall)
    }
}

/// The card's own paper (card.css's --bg), ringed so white shows on light glass and dark on dark.
private struct Swatch: View {
    let theme: CardTheme

    var body: some View {
        Circle()
            .fill(theme == .light ? Color.white : Color(.sRGB, red: 0x1e / 255, green: 0x1e / 255, blue: 0x1e / 255))
            .overlay(Circle().strokeBorder(.primary.opacity(0.28), lineWidth: 1))
            .frame(width: 15, height: 15)
    }
}

/// Copy in the card's one colour, the ink, as the thing the preview is for; Save beside it in grey.
private struct CapsuleButton<Title: View>: View {
    let prominent: Bool
    let help: String
    let action: () -> Void
    @ViewBuilder let title: Title
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            title
                .foregroundStyle(prominent ? Color.ink : Color.primary)
                .padding(.horizontal, 14)
                .frame(height: 30)
                .background((prominent ? Color.ink : Color.primary).opacity(prominent ? (hover ? 0.2 : 0.13) : (hover ? 0.09 : 0.05)),
                            in: Capsule())
                .frame(height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(Pressable())
        .onHover { hover = $0 }
        .help(help)
    }
}

/// The checkmark set close to its word, at the word's weight.
private struct CopiedLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.icon.font(.system(size: 11, weight: .bold))
            configuration.title
        }
    }
}

/// The preview's place in AppKit's responder chain: it takes the keyboard while the preview is up,
/// so its keys go nowhere else, and answers Edit › Copy.
private struct KeyTarget: NSViewRepresentable {
    let key: (NSEvent) -> Bool
    let copy: () -> Void
    /// What had the keyboard before.
    let took: (NSResponder?) -> Void

    final class Target: NSView {
        var key: ((NSEvent) -> Bool)?
        var copy: (() -> Void)?
        var took: ((NSResponder?) -> Void)?

        override var acceptsFirstResponder: Bool { true }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            took?(window.firstResponder)
            window.makeFirstResponder(self)
        }

        override func keyDown(with e: NSEvent) {
            if key?(e) != true { super.keyDown(with: e) }
        }

        @objc func copy(_ sender: Any?) { copy?() }
    }

    func makeNSView(context: Context) -> Target {
        let v = Target()
        v.took = took
        return v
    }

    func updateNSView(_ v: Target, context: Context) {
        v.key = key
        v.copy = copy
        v.took = took
    }
}
