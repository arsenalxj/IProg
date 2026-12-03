import AppKit
import SwiftUI
import XCTest
@testable import IProg

@MainActor
final class MenuBarTests: XCTestCase {
    private func sendMenuAction(_ button: NSStatusBarButton) throws {
        let action = try XCTUnwrap(button.action)
        XCTAssertTrue(NSApp.sendAction(action, to: button.target, from: button))
    }

    private func postClick(in window: NSWindow, at point: NSPoint) throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            NSApp.postEvent(event, atStart: false)
        }
    }

    func testStatusItemReopensPopoverAndStartsAnotherDetection() async throws {
        let app = try XCTUnwrap(NSApp.delegate as? AppDelegate)
        let button = try XCTUnwrap(app.statusItem?.button)
        XCTAssertTrue(button.image?.isTemplate == true)
        let popover = app.popover
        // At process launch SystemUIServer has not necessarily positioned the status item yet.
        let positioned = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            MainActor.assumeIsolated {
                guard let window = button.window, window.isVisible else { return false }
                let frame = window.convertToScreen(button.convert(button.bounds, to: nil))
                return NSScreen.screens.contains { $0.frame.intersects(frame) }
            }
        }, object: nil)
        await fulfillment(of: [positioned], timeout: 5)
        if popover.isShown { popover.performClose(nil) }
        let show = expectation(forNotification: NSPopover.didShowNotification, object: popover)
        try sendMenuAction(button)
        await fulfillment(of: [show], timeout: 4)
        defer { popover.performClose(nil) }
        XCTAssertTrue(popover.isShown)
        let host = try XCTUnwrap(popover.contentViewController as? NSHostingController<Panel>)
        let model = host.rootView.model
        let opened = model.openCount
        XCTAssertGreaterThan(opened, 0)
        let panelWindow = try XCTUnwrap(host.view.window)
        // Click the panel's refresh button while the popover stays open.
        let size = host.view.bounds.size
        let topY = host.view.isFlipped ? 20 : size.height - 20
        let point = host.view.convert(NSPoint(x: size.width - 24, y: topY), to: nil)
        let previousQuery = model.currentQuery
        try postClick(in: panelWindow, at: point)
        let refreshed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            MainActor.assumeIsolated { model.currentQuery != previousQuery && model.isRefreshing }
        }, object: nil)
        await fulfillment(of: [refreshed], timeout: 4)
        XCTAssertTrue(popover.isShown)

        let outside = NSWindow(contentRect: NSRect(x: 50, y: 50, width: 120, height: 90),
                               styleMask: [.borderless], backing: .buffered, defer: false)
        outside.orderBack(nil)
        defer { outside.orderOut(nil) }
        let closed = expectation(forNotification: NSPopover.didCloseNotification, object: popover)
        try postClick(in: outside, at: NSPoint(x: 60, y: 45))
        await fulfillment(of: [closed], timeout: 3)
        let reopen = expectation(forNotification: NSPopover.didShowNotification, object: popover)
        try sendMenuAction(button)
        await fulfillment(of: [reopen], timeout: 4)
        XCTAssertEqual(model.openCount, opened + 1)
        XCTAssertTrue(popover.isShown)

        await model.currentQuery?.value
        // Capture the real hosting view, without screen recording or Accessibility permission.
        let view = host.view
        view.layoutSubtreeIfNeeded()
        let image = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: image)
        let attachment = XCTAttachment(data: try XCTUnwrap(image.representation(using: .png, properties: [:])), uniformTypeIdentifier: "public.png")
        attachment.name = "IProg 面板"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
