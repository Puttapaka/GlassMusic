import AppKit
import Observation
import SwiftUI

@MainActor
@Observable
final class NotchIslandController {
    static let shared = NotchIslandController()

    private(set) var isExpanded = false
    private(set) var isVisible = false

    private var panel: NSPanel?
    private var hostingView: NSHostingView<AnyView>?
    private weak var playerService: PlayerService?
    private var hoverTask: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []

    let compactWidth: CGFloat = 272
    let expandedWidth: CGFloat = 396

    var notchHeight: CGFloat {
        let screen = NSScreen.main ?? NSScreen.screens.first
        let topInset = screen?.safeAreaInsets.top ?? 0
        return topInset > 0 ? topInset : 36
    }

    var expandedHeight: CGFloat {
        self.notchHeight + 140
    }

    private init() {}

    func configure(playerService: PlayerService) {
        self.playerService = playerService
        guard self.observers.isEmpty else { return }

        let center = NotificationCenter.default
        let minObs = center.addObserver(
            forName: NSWindow.didMiniaturizeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.show()
            }
        }
        let restoreObs = center.addObserver(
            forName: NSWindow.didDeminiaturizeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.hide()
            }
        }
        self.observers = [minObs, restoreObs]
    }

    func show() {
        self.ensurePanel()
        self.isVisible = true
        self.updatePanelFrame(expanded: self.isExpanded)
        self.panel?.orderFrontRegardless()
    }

    func hide() {
        self.hoverTask?.cancel()
        self.isExpanded = false
        self.isVisible = false
        self.panel?.orderOut(nil)
    }

    func minimizeMainWindowAndShow() {
        self.show()
        for window in NSApp.windows where window !== self.panel && window.styleMask.contains(.miniaturizable) && !window.isMiniaturized {
            window.miniaturize(nil)
            break
        }
    }

    func restoreMainWindow() {
        self.hide()
        for window in NSApp.windows where window !== self.panel && window.styleMask.contains(.miniaturizable) {
            if window.isMiniaturized {
                window.deminiaturize(nil)
            }
            window.makeKeyAndOrderFront(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    func handleHover(_ hovering: Bool) {
        self.hoverTask?.cancel()
        if hovering {
            guard !self.isExpanded else { return }
            self.updatePanelFrame(expanded: true)
            self.hoverTask = Task { @MainActor in
                await Task.yield()
                guard !Task.isCancelled else { return }
                withAnimation(.spring(response: 0.48, dampingFraction: 0.82)) {
                    self.isExpanded = true
                }
            }
        } else {
            self.hoverTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(220))
                guard !Task.isCancelled else { return }
                withAnimation(.spring(response: 0.46, dampingFraction: 0.86)) {
                    self.isExpanded = false
                }
                try? await Task.sleep(for: .milliseconds(520))
                guard !Task.isCancelled, !self.isExpanded else { return }
                self.updatePanelFrame(expanded: false)
            }
        }
    }

    private func ensurePanel() {
        if self.panel != nil { return }

        let panel = NSPanel(
            contentRect: self.targetRect(expanded: false),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) + 3)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = false
        panel.hidesOnDeactivate = false

        self.panel = panel
        self.mountRootView()
    }

    private func mountRootView() {
        guard let playerService, let panel, self.hostingView == nil else { return }
        let rootView = AnyView(
            NotchIslandView()
                .environment(playerService)
        )
        let hosting = NSHostingView(rootView: rootView)
        hosting.frame = panel.contentView?.bounds ?? .zero
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting
        self.hostingView = hosting
    }

    private func updatePanelFrame(expanded: Bool) {
        self.panel?.setFrame(self.targetRect(expanded: expanded), display: true, animate: false)
    }

    private func targetRect(expanded: Bool) -> NSRect {
        let size = expanded
            ? NSSize(width: self.expandedWidth + 24, height: self.expandedHeight + 24)
            : NSSize(width: self.compactWidth, height: self.notchHeight)
        let screen = NSScreen.main ?? NSScreen.screens.first
        guard let screenFrame = screen?.frame else {
            return NSRect(origin: .zero, size: size)
        }
        let x = screenFrame.midX - size.width / 2.0
        let y = screenFrame.maxY - size.height
        return NSRect(x: x, y: y, width: size.width, height: size.height)
    }
}
