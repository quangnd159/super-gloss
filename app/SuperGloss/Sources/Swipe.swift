import AppKit
import SwiftUI

/// Back and forward by swiping sideways, as in Finder: two fingers across a trackpad (one across
/// a Magic Mouse), or three where System Settings says so. The page changes the moment the
/// swipe is clear, as with ⌘[ and ⌘], with nothing drawn in between.
struct SwipeArea: NSViewRepresentable {
    let model: AppModel

    func makeNSView(context: Context) -> SwipeView {
        let view = SwipeView()
        view.model = model
        return view
    }

    func updateNSView(_ nsView: SwipeView, context: Context) {}

    /// Reads swipes over the area it backs (the page under the search line), without taking
    /// part in hit testing.
    final class SwipeView: NSView {
        var model: AppModel?
        private var monitor: Any?

        private enum State {
            /// No gesture, or one let through untouched.
            case idle
            /// A gesture began here; its first movement says whether it goes sideways.
            case undecided(x: CGFloat, y: CGFloat)
            /// A sideways swipe, not yet far enough to turn the page.
            case swiping(x: CGFloat)
            /// The page turned; the rest of the gesture, and its momentum, are spent.
            case done
        }

        private var state = State.idle
        /// Sideways travel, in points, that turns the page.
        private static let distance: CGFloat = 60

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

        /// Back (positive) or Forward (negative) has somewhere to go.
        private func canGo(_ direction: CGFloat) -> Bool {
            guard let model else { return false }
            return direction > 0 ? !model.backStack.isEmpty : !model.forwardStack.isEmpty
        }

        private func turn(_ direction: CGFloat) {
            guard let model else { return }
            if direction > 0 { model.goBack() } else { model.goForward() }
        }

        /// Whether the event belongs to a swipe, and is kept from the page.
        private func takes(_ event: NSEvent) -> Bool {
            if event.type == .swipe {
                // Three fingers: one event per swipe, already decided; a positive deltaX is Back.
                guard event.deltaX != 0, covers(event), model?.overWide == false, canGo(event.deltaX)
                else { return false }
                turn(event.deltaX)
                return true
            }
            if !event.momentumPhase.isEmpty {
                guard case .done = state else { return false }
                if event.momentumPhase == .ended || event.momentumPhase == .cancelled { state = .idle }
                return true
            }
            // A wheel's clicks are no gesture.
            if event.phase.isEmpty { return false }
            if event.phase == .began {
                state = .idle
                // An entry that scrolls sideways (a wide table) keeps the gesture for itself.
                guard NSEvent.isSwipeTrackingFromScrollEventsEnabled, covers(event), model?.overWide == false
                else { return false }
                state = .undecided(x: 0, y: 0)
                return false
            }
            // Natural scrolling or not, fingers moving right go Back, as in Safari.
            let across = event.isDirectionInvertedFromDevice ? event.scrollingDeltaX : -event.scrollingDeltaX
            let ending = event.phase == .ended || event.phase == .cancelled
            switch state {
            case .idle:
                return false
            case let .undecided(x, y):
                let x = x + across, y = y + abs(event.scrollingDeltaY)
                if ending {
                    state = .idle
                } else if hypot(x, y) < 8 {
                    state = .undecided(x: x, y: y)
                } else if abs(x) > y * 1.5, canGo(x) {
                    state = .swiping(x: x)
                    return true
                } else {
                    state = .idle // scrolling the page, or nowhere to go that way
                }
                return false
            case let .swiping(x):
                let x = x + across
                if ending {
                    state = .idle
                } else if abs(x) >= Self.distance, canGo(x) {
                    turn(x)
                    state = .done
                } else {
                    state = .swiping(x: x)
                }
                return true
            case .done:
                // The rest of the gesture, then its momentum, are swallowed; the next one resets.
                return true
            }
        }
    }
}
