import Cocoa
import Combine
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    private let controller = SplitController()
    private lazy var windows = WindowCoordinator(controller: controller)
    private var stateObservation: AnyCancellable?

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.target = self
        statusItem.button?.action = #selector(togglePopover)
        statusItem.button?.toolTip = "NetFork · 双网分流"

        let view = MenuPopoverView(
            model: controller.model,
            onToggle: { [weak self] in self?.controller.setEnabled($0) },
            onReconnect: { [weak self] in self?.controller.refreshRoutes() },
            onChangePolicy: { [weak self] in self?.controller.updatePolicy(primary: $0, proxy: $1) },
            onEditRouteList: { [weak self] in self?.popover.performClose(nil); self?.windows.openRoutes(for: $0) },
            onEditProxySettings: { [weak self] in self?.popover.performClose(nil); self?.windows.openProxySettings() },
            onEditProxyOnly: { [weak self] in self?.popover.performClose(nil); self?.windows.openProxyOnly() },
            onOpenLog: { [weak self] in self?.popover.performClose(nil); self?.windows.openLog() },
            onQuit: { [weak self] in self?.popover.performClose(nil); self?.controller.quit() }
        )
        let hosting = NSHostingController(rootView: view)
        hosting.sizingOptions = .preferredContentSize
        popover.behavior = .transient
        popover.contentViewController = hosting
        stateObservation = controller.model.$state.removeDuplicates().sink { [weak self] in self?.updateIcon($0) }
        controller.onUpdate = { [weak self] in self?.windows.synchronize() }
        controller.startMonitoring()
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller.monitor.stop()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showPopover()
        return true
    }

    @objc private func togglePopover() {
        if popover.isShown { popover.performClose(nil) }
        else { showPopover() }
    }

    private func showPopover() {
        guard let button = statusItem.button, !popover.isShown else { return }
        controller.refreshConfiguration()
        if let content = popover.contentViewController?.view {
            content.layoutSubtreeIfNeeded()
            popover.contentSize = NSSize(width: 318, height: content.fittingSize.height)
        }
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        WindowCoordinator.activate()
        popover.contentViewController?.view.window?.makeKeyAndOrderFront(nil)
    }

    private func updateIcon(_ state: SplitState) {
        if case .busy = state {
            let image = NSImage(systemSymbolName: "arrow.triangle.2.circlepath", accessibilityDescription: "NetFork")?
                .withSymbolConfiguration(.init(pointSize: 13.5, weight: .medium))
            image?.isTemplate = true
            statusItem.button?.image = image
            statusItem.button?.appearsDisabled = false
            return
        }
        let image = Self.drawMenuBarForkIcon(warning: state == .routeWarning)
        statusItem.button?.image = image
        statusItem.button?.appearsDisabled = state == .idle
    }

    private static func drawMenuBarForkIcon(warning: Bool) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { _ in
            NSColor.labelColor.setStroke()
            NSColor.labelColor.setFill()

            let path = NSBezierPath()
            path.lineWidth = 2.0
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            path.move(to: NSPoint(x: 9, y: 2))
            path.line(to: NSPoint(x: 9, y: 6))
            for side: CGFloat in [-1, 1] {
                func point(_ dx: CGFloat, _ y: CGFloat) -> NSPoint {
                    NSPoint(x: 9 + side * dx, y: y)
                }
                path.move(to: point(0, 6))
                path.curve(to: point(2.5, 11), controlPoint1: point(0, 8), controlPoint2: point(1, 9.5))
                path.line(to: point(6.5, 15))
                path.move(to: point(2.5, 15))
                path.line(to: point(6.5, 15))
                path.line(to: point(6.5, 11))
            }
            path.stroke()

            if warning {
                let mark = NSBezierPath()
                mark.lineWidth = 1.8
                mark.lineCapStyle = .round
                mark.move(to: NSPoint(x: 14.5, y: 7.5))
                mark.line(to: NSPoint(x: 14.5, y: 4.8))
                mark.stroke()
                NSBezierPath(ovalIn: NSRect(x: 13.5, y: 1, width: 2, height: 2)).fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
