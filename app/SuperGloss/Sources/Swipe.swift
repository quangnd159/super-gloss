import AppKit
import SwiftUI

/// Back and forward by swiping, as Safari does it: two fingers across a trackpad (one across a
/// Magic Mouse), or three where System Settings says so. The page moves with the fingers and
/// uncovers the word it leads to. Let go past the turn, or flick, and the page carries on off
/// the edge at the fingers' speed while the new one is laid out beneath; short of it, it springs
/// back. With nowhere to go, the page resists.
@MainActor @Observable
final class Swipe {
    static let shared = Swipe()

    /// How far the page has moved, in points: positive to the right, towards Back.
    fileprivate(set) var offset: CGFloat = 0
    /// The word the swipe leads to, and whether it is Back.
    fileprivate(set) var destination: (word: String, back: Bool)?
    /// Letting go now turns the page.
    fileprivate(set) var armed = false
    /// A picture of the page being left, carried off the edge.
    fileprivate(set) var leaving: NSImage?
    fileprivate(set) var leavingOffset: CGFloat = 0
    /// The new page is still being laid out: the destination shows in its place meanwhile.
    fileprivate(set) var waiting = false

    private init() {}

    /// The page on screen is the new one, ready.
    func pageRevealed() {
        guard waiting else { return }
        waiting = false
        if leaving == nil { settle() }
    }

    fileprivate func settle() {
        destination = nil
        armed = false
    }
}

/// Moves what it holds with a swipe and shows what lies beneath: the page under the search line.
struct SwipeStage<Content: View>: View {
    let model: AppModel
    @ViewBuilder let content: Content
    private let swipe = Swipe.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack(alignment: .topLeading) {
            if !reduceMotion { SwipeDestination() }
            ZStack(alignment: .topLeading) { content }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(Color.paper)
                .opacity(swipe.waiting ? 0 : 1)
                // The page's edge casts a soft shadow on what it uncovers.
                .overlay(alignment: swipe.offset > 0 ? .leading : .trailing) {
                    if swipe.offset != 0 && !reduceMotion { edgeShadow(towardsRight: swipe.offset < 0) }
                }
                .offset(x: reduceMotion ? 0 : swipe.offset)
            if let page = swipe.leaving {
                Image(nsImage: page)
                    .overlay(alignment: swipe.leavingOffset > 0 ? .leading : .trailing) {
                        edgeShadow(towardsRight: swipe.leavingOffset < 0)
                    }
                    .offset(x: swipe.leavingOffset)
                    .allowsHitTesting(false)
            }
            // Reduce Motion: the page stays still; where it leads fades in over it instead.
            if reduceMotion { SwipeDestination().opacity(min(abs(swipe.offset) / 110, 1)) }
        }
        .clipped()
        .background { SwipeArea(model: model) }
    }

    private func edgeShadow(towardsRight: Bool) -> some View {
        let ink = Color.black.opacity(colorScheme == .dark ? 0.4 : 0.1)
        return LinearGradient(colors: [ink, .clear], startPoint: towardsRight ? .leading : .trailing,
                              endPoint: towardsRight ? .trailing : .leading)
            .frame(width: 16)
            .offset(x: towardsRight ? 16 : -16)
            .allowsHitTesting(false)
    }
}

/// What a swipe uncovers: the word it leads to, on paper that starts a shade dim, as a page
/// lying beneath does, and lightens as it comes into view. The word drifts in from a little
/// way off, reaching its place as letting go would turn the page; quiet until then, after in ink.
private struct SwipeDestination: View {
    private let swipe = Swipe.shared
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if let d = swipe.destination {
            let full = swipe.armed || swipe.waiting
            let reached = swipe.waiting ? 1 : min(abs(swipe.offset) / 110, 1)
            ZStack {
                Color.black.opacity((colorScheme == .dark ? 0.25 : 0.05) * (1 - reached))
                HStack(spacing: 8) {
                    if d.back { chevron(d.back) }
                    Text(d.word)
                        .font(SearchField.font)
                        .lineLimit(1)
                    if !d.back { chevron(d.back) }
                }
                .foregroundStyle(full ? Color.primary : Color.secondary)
                .padding(.horizontal, 28)
                .offset(x: (d.back ? -1 : 1) * 28 * (1 - reached))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: d.back ? .leading : .trailing)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private func chevron(_ back: Bool) -> some View {
        Image(systemName: back ? "chevron.backward" : "chevron.forward")
            .font(.system(size: 18, weight: .medium))
    }
}

/// Reads swipes over the area it backs, without taking part in hit testing.
struct SwipeArea: NSViewRepresentable {
    let model: AppModel

    func makeNSView(context: Context) -> SwipeView {
        let view = SwipeView()
        view.model = model
        return view
    }

    func updateNSView(_ nsView: SwipeView, context: Context) {}

    final class SwipeView: NSView {
        var model: AppModel?
        private var monitor: Any?

        private enum State {
            /// No gesture, or one let through untouched.
            case idle
            /// A gesture began here; its first movement says which way it goes.
            case undecided(x: CGFloat, y: CGFloat)
            /// The gesture is a swipe: its movement is the page's, sideways.
            case swiping(travel: CGFloat)
            /// The fingers lifted from a swipe; the momentum that follows is swallowed too.
            case coasting
        }

        private var state = State.idle
        /// Recent travel, for the speed at release.
        private var samples: [(time: TimeInterval, travel: CGFloat)] = []
        /// A picture of the page, taken as a swipe starts, to carry off the edge if it turns.
        private var picture: NSImage?
        private var gesture = 0
        /// Finger travel, in points, past which letting go turns the page.
        private static let distance: CGFloat = 110

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .swipe]) { [weak self] event in
                let took = MainActor.assumeIsolated { self?.takes(event) ?? false }
                return took ? nil : event
            }
        }

        private func covers(_ event: NSEvent) -> Bool {
            guard let window, event.windowNumber == window.windowNumber else { return false }
            return bounds.contains(convert(event.locationInWindow, from: nil))
        }

        /// The word Back (positive) or Forward (negative) leads to, if there is one.
        private func word(_ direction: CGFloat) -> String? {
            guard let model else { return nil }
            return direction > 0 ? model.backStack.last?.word : model.forwardStack.last?.word
        }

        /// Whether the event is the swipe's, kept from the page.
        private func takes(_ event: NSEvent) -> Bool {
            if event.type == .swipe {
                // Three fingers: one event per swipe, already decided; a positive deltaX is Back.
                guard event.deltaX != 0, covers(event), model?.overWide == false, word(event.deltaX) != nil
                else { return false }
                turnAtOnce(event.deltaX)
                return true
            }
            if !event.momentumPhase.isEmpty {
                guard case .coasting = state else { return false }
                if event.momentumPhase == .ended || event.momentumPhase == .cancelled { state = .idle }
                return true
            }
            if event.phase == .began {
                state = .idle
                // An entry that scrolls sideways (a wide table) keeps the gesture for itself.
                guard NSEvent.isSwipeTrackingFromScrollEventsEnabled, covers(event),
                      model?.overWide == false, !Swipe.shared.waiting
                else { return false }
                state = .undecided(x: 0, y: 0)
                return false
            }
            // Natural scrolling or not, fingers moving right go Back, as in Safari.
            let across = event.isDirectionInvertedFromDevice ? event.scrollingDeltaX : -event.scrollingDeltaX
            switch state {
            case .idle, .coasting:
                if event.phase == .ended || event.phase == .cancelled { state = .idle }
                return false
            case let .undecided(x, y):
                guard event.phase == .changed else {
                    state = .idle
                    return false
                }
                let x = x + across, y = y + abs(event.scrollingDeltaY)
                if hypot(x, y) < 6 {
                    state = .undecided(x: x, y: y)
                    return false
                }
                guard abs(x) > y * 1.5 else {
                    state = .idle
                    return false
                }
                begin()
                move(to: x, at: event.timestamp)
                return true
            case let .swiping(travel):
                switch event.phase {
                case .changed:
                    move(to: travel + across, at: event.timestamp)
                    return true
                case .ended:
                    release(travel, at: event.timestamp)
                    state = .coasting
                    // The page saw the gesture begin; it sees it end, with no movement.
                    return false
                default:
                    springBack(from: Swipe.shared.offset, speed: 0)
                    state = .idle
                    return false
                }
            }
        }

        private func begin() {
            samples.removeAll(keepingCapacity: true)
            picture = nil
            gesture &+= 1
            let id = gesture
            // Only an entry page can be pictured; a swipe from home just changes over.
            guard let model, !model.query.isEmpty, !model.noResults,
                  !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
            model.article?.snapshot { [weak self] image in
                guard let self, self.gesture == id else { return }
                self.picture = image
            }
        }

        /// The page follows the fingers one to one where there is somewhere to go, and resists
        /// more the further it is pulled where there isn't.
        private func move(to travel: CGFloat, at time: TimeInterval) {
            let width = max(bounds.width, 1)
            let open = word(travel) != nil
            let travel = open ? min(max(travel, -width), width) : travel
            state = .swiping(travel: travel)
            samples.append((time, travel))
            if samples.count > 8 { samples.removeFirst() }

            let swipe = Swipe.shared
            swipe.offset = open ? travel : Self.rubberBand(travel, width)
            swipe.destination = word(travel).map { ($0, travel > 0) }
            let armed = open && abs(travel) >= Self.distance
            if armed != swipe.armed {
                // A tap of the trackpad as the turn is reached, or given up.
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
                swipe.armed = armed
            }
        }

        /// Turns the page if it has passed the turn or is flicked there, judged by where its
        /// speed would carry it (Apple's projection, at scrolling's deceleration); else back.
        private func release(_ travel: CGFloat, at time: TimeInterval) {
            let speed = velocity(at: time)
            let sign: CGFloat = travel >= 0 ? 1 : -1
            let projected = travel + speed * 0.998 / (1 - 0.998) / 1000
            if word(travel) != nil, projected * sign >= Self.distance, speed * sign > -100 {
                turn(sign, from: Swipe.shared.offset, speed: speed)
            } else {
                springBack(from: Swipe.shared.offset, speed: speed)
            }
        }

        /// Points per second over the tenth of a second before `time`: none for fingers that
        /// came to rest before lifting.
        private func velocity(at time: TimeInterval) -> CGFloat {
            let recent = samples.filter { time - $0.time < 0.1 }
            guard let last = recent.last else { return 0 }
            guard let first = recent.first, last.time - first.time > 0.005 else { return 0 }
            return (last.travel - first.travel) / CGFloat(last.time - first.time)
        }

        private func turn(_ sign: CGFloat, from offset: CGFloat, speed: CGFloat) {
            guard let model else { return }
            let swipe = Swipe.shared
            if let picture {
                // The picture of the old page goes on from where the fingers left it, at their
                // speed, while the page itself shows the new word as soon as it is ready.
                let target = sign * bounds.width
                swipe.leaving = picture
                swipe.leavingOffset = offset
                swipe.waiting = true
                swipe.offset = 0
                swipe.armed = true
                withAnimation(.interpolatingSpring(duration: 0.3, bounce: 0, initialVelocity: Self.relative(speed, offset, target))) {
                    swipe.leavingOffset = target
                } completion: {
                    swipe.leaving = nil
                    if !swipe.waiting { swipe.settle() }
                }
                // A page that never says it is ready is shown anyway.
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(400))
                    swipe.pageRevealed()
                }
            } else {
                swipe.offset = 0
                swipe.settle()
            }
            picture = nil
            if sign > 0 { model.goBack() } else { model.goForward() }
        }

        private func turnAtOnce(_ sign: CGFloat) {
            guard let model else { return }
            if sign > 0 { model.goBack() } else { model.goForward() }
        }

        private func springBack(from offset: CGFloat, speed: CGFloat) {
            let swipe = Swipe.shared
            picture = nil
            swipe.armed = false
            withAnimation(.interpolatingSpring(duration: 0.3, bounce: 0, initialVelocity: Self.relative(speed, offset, 0))) {
                swipe.offset = 0
            } completion: {
                if swipe.offset == 0, swipe.leaving == nil { swipe.destination = nil }
            }
        }

        /// A speed in points per second as a spring's initial velocity: a share of the distance
        /// left to go, per second.
        private static func relative(_ speed: CGFloat, _ from: CGFloat, _ to: CGFloat) -> Double {
            let span = to - from
            guard abs(span) > 1 else { return 0 }
            return Double(min(max(speed / span, -30), 30))
        }

        /// Apple's rubber band: the further past the edge, the less the page follows.
        private static func rubberBand(_ x: CGFloat, _ dimension: CGFloat) -> CGFloat {
            let c: CGFloat = 0.55
            return (x * dimension * c) / (dimension + c * abs(x))
        }
    }
}
