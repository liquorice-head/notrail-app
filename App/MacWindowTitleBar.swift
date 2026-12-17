#if os(macOS)
import AppKit
import SwiftUI

struct MacWindowTitleBar: NSViewRepresentable {
    var onWindow: (NSWindow) -> Void = { _ in }

    func makeNSView(context: Context) -> ClickView {
        let view = ClickView()
        view.onWindow = onWindow
        return view
    }
    func updateNSView(_ view: ClickView, context: Context) {}

    static func dismantleNSView(_ view: ClickView, coordinator: ()) {
        view.stopMonitoring()
    }

    final class ClickView: NSView {
        var onWindow: (NSWindow) -> Void = { _ in }
        private var monitor: Any?
        private var frameBeforeFill: NSRect?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopMonitoring()
            frameBeforeFill = nil
            guard let window else { return }
            onWindow(window)
            monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { [weak self] event in
                guard let self, let window = self.window, event.window === window, event.clickCount == 2,
                      !event.modifierFlags.contains(.control), window.attachedSheet == nil,
                      !window.styleMask.contains(.fullScreen),
                      isTitleBarBackground(event.locationInWindow, in: window) else { return event }

                return performTitleBarAction(in: window) ? nil : event
            }
        }

        func stopMonitoring() {
            guard let monitor else { return }
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }

        private func isTitleBarBackground(_ point: NSPoint, in window: NSWindow) -> Bool {
            guard point.y >= window.contentLayoutRect.maxY,
                  let zoomButton = window.standardWindowButton(.zoomButton),
                  point.x >= zoomButton.convert(zoomButton.bounds, to: nil).maxX + 6 else { return false }

            // Ignore the controls themselves, including SwiftUI views hosted by toolbar items.
            for item in window.toolbar?.visibleItems ?? [] {
                if let view = item.view, !view.isHiddenOrHasHiddenAncestor,
                   view.bounds.contains(view.convert(point, from: nil)) {
                    return false
                }
            }
            var hit = window.contentView?.superview?.hitTest(point)
            while let view = hit {
                if view is NSControl { return false }
                hit = view.superview
            }
            return true
        }

        private func performTitleBarAction(in window: NSWindow) -> Bool {
            switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
            case "Minimize":
                window.performMiniaturize(nil)
            case "Maximize":
                window.performZoom(nil)
            case nil, "Fill":
                guard window.styleMask.contains(.resizable), let screen = window.screen else { return false }
                let visibleFrame = screen.visibleFrame
                let targetFrame: NSRect
                if window.frame.integral == visibleFrame.integral {
                    guard let frameBeforeFill else { return false }
                    targetFrame = frameBeforeFill
                    self.frameBeforeFill = nil
                } else {
                    frameBeforeFill = window.frame
                    targetFrame = visibleFrame
                }
                window.setFrame(targetFrame, display: true,
                                animate: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
            default:
                return false
            }
            return true
        }
    }
}
#endif
