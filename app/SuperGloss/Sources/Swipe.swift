import AppKit
import SwiftUI

/// Back and forward by swiping sideways, as in Apple's own apps: two fingers across a trackpad
/// (one across a Magic Mouse), or three where System Settings says so. AppKit's swipe tracking
/// decides when a swipe counts, by the system's own distance and speed; the page then changes
/// at once, as with ⌘[ and ⌘], with nothing drawn in between.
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
        /// The gesture under way has been judged: a swipe being tracked, or a scroll left alone.
        private var judged = false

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

        private func turn(_ direction: CGFloat) {
            guard let model else { return }
            if direction > 0 { model.goBack() } else { model.goForward() }
        }

        /// Whether the event starts a swipe, and is kept from the page.
        private func takes(_ event: NSEvent) -> Bool {
            guard let model, covers(event), !model.overWide else { return false }
            let back = !model.backStack.isEmpty, forward = !model.forwardStack.isEmpty
            if event.type == .swipe {
                // Three fingers: one event per swipe, already decided; a positive deltaX is Back.
                guard event.deltaX > 0 ? back : event.deltaX < 0 && forward else { return false }
                turn(event.deltaX)
                return true
            }
            if event.phase == .began { judged = false }
            // A wheel's clicks, momentum, and a gesture already judged are no new swipe.
            guard event.phase == .began || event.phase == .changed, !judged,
                  event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0
            else { return false }
            judged = true
            // Mostly up and down is scrolling. An entry that scrolls sideways (a wide table)
            // keeps the gesture for itself, so the pointer mustn't be over one (`overWide`).
            guard NSEvent.isSwipeTrackingFromScrollEventsEnabled, back || forward,
                  abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
            else { return false }
            event.trackSwipeEvent(options: [.lockDirection, .clampGestureAmount],
                                  dampenAmountThresholdMin: forward ? -1 : 0,
                                  max: back ? 1 : 0) { [weak self] amount, phase, _, _ in
                // Ended is a swipe the system counts; cancelled, one given up.
                guard phase == .ended, amount != 0 else { return }
                MainActor.assumeIsolated { self?.turn(amount) }
            }
            return true
        }
    }
}
