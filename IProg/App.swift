import AppKit
import SwiftUI

@main
@MainActor
enum IProgApp {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate(model: MonitorModel(), events: MacSystemEvents())
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let model: MonitorModel
    private let events: SystemEventSource
    let popover = NSPopover()
    private(set) var statusItem: NSStatusItem?
    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?

    init(model: MonitorModel, events: SystemEventSource) {
        self.model = model
        self.events = events
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem = item
        item.button?.image = StatusIcon.image()
        item.button?.setAccessibilityLabel("IProg")
        item.button?.toolTip = "IProg"
        item.button?.target = self
        item.button?.action = #selector(togglePanel(_:))

        popover.behavior = .transient
        popover.delegate = self
        let host = NSHostingController(rootView: Panel(model: model))
        host.sizingOptions = [.intrinsicContentSize, .preferredContentSize]
        popover.contentViewController = host
        popover.contentSize = host.view.fittingSize

        events.start(onNetworkChange: model.networkChanged, onWake: model.refresh)
        model.refresh()
    }

    @objc private func togglePanel(_ sender: NSStatusBarButton) {
        if popover.isShown {
            popover.performClose(sender)
        } else {
            NSApp.activate()
            popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
        }
    }

    func popoverWillShow(_ notification: Notification) {
        model.didOpen()
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] event in
            guard let self, self.popover.isShown else { return }
            // AppKit reports global mouse events in screen coordinates, including menu bar clicks.
            let point = event.window?.convertPoint(toScreen: event.locationInWindow) ?? event.locationInWindow
            if let button = self.statusItem?.button, let window = button.window,
               window.convertToScreen(button.convert(button.bounds, to: nil)).contains(point) { return }
            if self.popover.contentViewController?.view.window?.frame.contains(point) == true { return }
            self.popover.performClose(nil)
        }
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self] event in
            if let self, self.popover.isShown,
               event.window !== self.popover.contentViewController?.view.window,
               event.window !== self.statusItem?.button?.window {
                self.popover.performClose(nil)
            }
            return event
        }
    }

    func popoverWillClose(_ notification: Notification) {
        if let globalMouseMonitor { NSEvent.removeMonitor(globalMouseMonitor) }
        if let localMouseMonitor { NSEvent.removeMonitor(localMouseMonitor) }
        globalMouseMonitor = nil
        localMouseMonitor = nil
    }

    func applicationWillTerminate(_ notification: Notification) {
        events.stop()
    }
}

private enum StatusIcon {
    static func image() -> NSImage {
        let image = NSImage(size: NSSize(width: 20, height: 16), flipped: true) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.saveGState()
            defer { context.restoreGState() }
            context.scaleBy(x: rect.width / 20, y: rect.height / 16)
            context.setStrokeColor(NSColor.black.cgColor)
            context.setLineWidth(1.25)
            context.setLineCap(.round)
            context.setLineJoin(.round)

            // Half frog head side-profile outer contour aligned with AppIcon
            context.move(to: CGPoint(x: 1.0, y: 4.55))
            context.addCurve(to: CGPoint(x: 3.55, y: 2.8), control1: CGPoint(x: 1.95, y: 4.45), control2: CGPoint(x: 2.35, y: 2.8))
            context.addCurve(to: CGPoint(x: 5.55, y: 4.75), control1: CGPoint(x: 4.75, y: 2.8), control2: CGPoint(x: 5.1, y: 4.05))
            context.addCurve(to: CGPoint(x: 9.0, y: 7.2), control1: CGPoint(x: 6.7, y: 5.1), control2: CGPoint(x: 9.0, y: 5.95))
            context.addCurve(to: CGPoint(x: 8.15, y: 8.15), control1: CGPoint(x: 9.0, y: 7.75), control2: CGPoint(x: 8.5, y: 7.95))
            context.addCurve(to: CGPoint(x: 8.75, y: 9.15), control1: CGPoint(x: 8.55, y: 8.4), control2: CGPoint(x: 8.9, y: 8.75))
            context.addCurve(to: CGPoint(x: 1.0, y: 13.5), control1: CGPoint(x: 8.35, y: 10.1), control2: CGPoint(x: 4.9, y: 13.1))
            context.strokePath()

            // Single-line tongue extending out with a light curl
            context.move(to: CGPoint(x: 10.75, y: 8.2))
            context.addCurve(to: CGPoint(x: 16.9, y: 9.2), control1: CGPoint(x: 13.1, y: 8.2), control2: CGPoint(x: 15.1, y: 9.35))
            context.addCurve(to: CGPoint(x: 18.85, y: 7.45), control1: CGPoint(x: 18.1, y: 9.1), control2: CGPoint(x: 18.95, y: 8.3))
            context.addCurve(to: CGPoint(x: 17.25, y: 6.45), control1: CGPoint(x: 18.75, y: 6.65), control2: CGPoint(x: 17.85, y: 6.35))
            context.addCurve(to: CGPoint(x: 16.85, y: 7.35), control1: CGPoint(x: 16.9, y: 6.55), control2: CGPoint(x: 16.75, y: 6.95))
            context.strokePath()
            return true
        }
        image.isTemplate = true
        return image
    }
}
