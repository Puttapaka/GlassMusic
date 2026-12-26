import SwiftUI

/// Sets the window's close, minimise and zoom buttons inside the glass rail instead of on its rim.
/// macOS puts them back whenever it lays out the title bar, so they are moved again after each.
struct TrafficLights: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Mover() }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class Mover: NSView {
        private static let origin = CGPoint(x: 24, y: 24)

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            guard let window else { return }
            for name in [NSWindow.didResizeNotification, NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
                         NSWindow.didExitFullScreenNotification, NSWindow.didBecomeMainNotification] {
                NotificationCenter.default.addObserver(self, selector: #selector(self.move), name: name, object: window)
            }
            // The title bar lays itself out once more after the window appears.
            for delay in [0, 0.1, 0.6] { DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.move() } }
        }

        @objc private func move() {
            guard let window, !window.styleMask.contains(.fullScreen) else { return }
            for (index, kind) in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].enumerated() {
                guard let button = window.standardWindowButton(kind), let bar = button.superview else { continue }
                let y = bar.isFlipped ? Self.origin.y - button.frame.height / 2 : bar.bounds.height - Self.origin.y - button.frame.height / 2
                button.setFrameOrigin(CGPoint(x: Self.origin.x + CGFloat(index) * 21, y: y))
            }
        }
    }
}
