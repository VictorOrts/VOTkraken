import AppKit
import SwiftUI

/// Trackpad and mouse input for a pannable canvas: two-finger scroll, drag, pinch, hover and click.
struct PanZoomArea: NSViewRepresentable {
    let onPan: (CGSize) -> Void
    /// Zoom factor and the point that must stay still.
    let onZoom: (CGFloat, CGPoint) -> Void
    let onHover: (CGPoint?) -> Void
    /// The point and the number of clicks so far.
    let onClick: (CGPoint, Int) -> Void

    func makeNSView(context: Context) -> InputView { InputView() }
    func updateNSView(_ view: InputView, context: Context) { view.area = self }

    final class InputView: NSView {
        var area: PanZoomArea?
        private var isDragging = false
        private var travelled = CGSize.zero

        override var isFlipped: Bool { true }

        private func point(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                           owner: self))
        }

        override func scrollWheel(with event: NSEvent) {
            if event.modifierFlags.contains(.command) {
                area?.onZoom(exp(event.scrollingDeltaY * 0.01), point(event))
            } else {
                let step: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 12
                area?.onPan(CGSize(width: event.scrollingDeltaX * step, height: event.scrollingDeltaY * step))
            }
        }

        override func magnify(with event: NSEvent) { area?.onZoom(1 + event.magnification, point(event)) }
        override func mouseMoved(with event: NSEvent) { area?.onHover(point(event)) }
        override func mouseExited(with event: NSEvent) { area?.onHover(nil) }
        override func mouseDown(with event: NSEvent) { (isDragging, travelled) = (false, .zero) }

        override func mouseDragged(with event: NSEvent) {
            travelled.width += event.deltaX
            travelled.height += event.deltaY
            // A hand that shakes a little is still clicking.
            guard isDragging || hypot(travelled.width, travelled.height) > 3 else { return }
            isDragging = true
            area?.onPan(travelled)
            travelled = .zero
        }

        override func mouseUp(with event: NSEvent) {
            if !isDragging { area?.onClick(point(event), event.clickCount) }
        }
    }
}
