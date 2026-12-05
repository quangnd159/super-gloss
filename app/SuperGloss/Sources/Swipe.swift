import AppKit
import SwiftUI

/// Back and forward by swiping, as in Safari: two fingers across a trackpad (one across a
/// Magic Mouse), or three where System Settings says so. An arrow at the window's edge follows
/// the fingers and fills once letting go will turn the page; the page turns as they lift.
@MainActor @Observable
final class Swipe {
    static let shared = Swipe()

    /// How far the fingers have gone, as a share of the distance that turns the page: positive
    /// towards Back, negative towards Forward, 0 with no swipe under way. Only the arrow reads
    /// it, so a swipe redraws nothing else.
    fileprivate(set) var progress: CGFloat = 0

    private init() {}
}

/// Watches swipes over the area it backs (the page under the search line), without taking
/// part in hit testing.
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
            /// No gesture, or one this view lets through untouched.
            case idle
            /// A gesture began here; its first movement says which way it goes.
            case undecided(x: CGFloat, y: CGFloat)
            /// The gesture is a swipe: its movement is the arrow's, not the page's.
            case swiping(travel: CGFloat)
            /// The fingers lifted from a swipe; the momentum that follows is swallowed too.
            case coasting
        }

        private var state = State.idle
        /// Finger travel, in scroll points, that turns the page.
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

        /// Back (1) or Forward (-1) has somewhere to go, and the pointer isn't over an entry
        /// that scrolls sideways (a wide table), which keeps the gesture for itself.
        private func canGo(_ direction: CGFloat) -> Bool {
            guard let model, !model.overWide else { return false }
            return direction > 0 ? !model.backStack.isEmpty : !model.forwardStack.isEmpty
        }

        /// Whether the event is the swipe's, kept from the page.
        private func takes(_ event: NSEvent) -> Bool {
            if event.type == .swipe {
                // Three fingers: one event per swipe, already decided; a positive deltaX is Back.
                guard event.deltaX != 0, covers(event), canGo(event.deltaX) else { return false }
                turn(event.deltaX)
                return true
            }
            if !event.momentumPhase.isEmpty {
                guard case .coasting = state else { return false }
                if event.momentumPhase == .ended || event.momentumPhase == .cancelled { state = .idle }
                return true
            }
            if event.phase == .began {
                state = .idle
                guard NSEvent.isSwipeTrackingFromScrollEventsEnabled, covers(event),
                      model?.backStack.isEmpty == false || model?.forwardStack.isEmpty == false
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
                if hypot(x, y) < 4 {
                    state = .undecided(x: x, y: y)
                    return false
                }
                guard abs(x) > y * 1.5, canGo(x) else {
                    state = .idle
                    return false
                }
                move(to: x)
                return true
            case let .swiping(travel):
                switch event.phase {
                case .changed:
                    move(to: travel + across)
                    return true
                case .ended:
                    let p = Swipe.shared.progress
                    if abs(p) >= 1 {
                        turn(p)
                    } else {
                        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                        withAnimation(reduce ? nil : .easeOut(duration: 0.15)) { Swipe.shared.progress = 0 }
                    }
                    state = .coasting
                    // The page saw the gesture begin; it sees it end, with no movement.
                    return false
                default:
                    Swipe.shared.progress = 0
                    state = .idle
                    return false
                }
            }
        }

        /// Follows the fingers, kept to the directions that have somewhere to go, with a tap
        /// of the trackpad as the arrow fills or empties.
        private func move(to travel: CGFloat) {
            let low: CGFloat = canGo(-1) ? -Self.distance * 1.5 : 0
            let high: CGFloat = canGo(1) ? Self.distance * 1.5 : 0
            let travel = min(max(travel, low), high)
            state = .swiping(travel: travel)
            let before = Swipe.shared.progress
            let p = travel / Self.distance
            if (abs(before) >= 1) != (abs(p) >= 1) {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            }
            Swipe.shared.progress = p
        }

        private func turn(_ direction: CGFloat) {
            Swipe.shared.progress = 0
            guard let model else { return }
            if direction > 0 { model.goBack() } else { model.goForward() }
        }
    }
}

/// The arrow at the edge a swipe comes from.
struct SwipeArrow: View {
    private let swipe = Swipe.shared

    var body: some View {
        let p = swipe.progress
        let ready = abs(p) >= 1
        ZStack {
            if p != 0 {
                Image(systemName: p > 0 ? "chevron.backward" : "chevron.forward")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(ready ? Color.paper : Color.secondary)
                    .frame(width: 36, height: 36)
                    .background {
                        Circle()
                            .fill(ready ? Color.ink : Color.paper)
                            .shadow(color: .black.opacity(0.18), radius: 6, y: 1)
                    }
                    // From just past the edge to 16pt inside it, as the fingers reach the turn.
                    .offset(x: (p > 0 ? 1 : -1) * (-44 + 60 * min(abs(p), 1)))
                    .opacity(min(abs(p) * 3, 1))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: p > 0 ? .leading : .trailing)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
