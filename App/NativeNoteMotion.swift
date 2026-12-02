import QuartzCore

#if os(macOS)
import AppKit
#else
import UIKit
#endif

@MainActor
enum NativeNoteMotion {
    private static let checklistReveal = "notrail.checklist.reveal"
    private static let headingRotation = "notrail.heading.rotation"

    static var isEnabled: Bool {
        #if os(macOS)
        !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        #else
        !UIAccessibility.isReduceMotionEnabled && UIView.areAnimationsEnabled
        #endif
    }

    static func disclose(_ layer: CALayer, expanding: Bool) {
        guard isEnabled else { return }
        let rotation = CABasicAnimation(keyPath: "transform.rotation.z")
        #if os(macOS)
        let offset = expanding ? Double.pi / 2 : -Double.pi / 2
        #else
        let offset = expanding ? -Double.pi / 2 : Double.pi / 2
        #endif
        let current = (layer.presentation()?.value(forKeyPath: "transform.rotation.z") as? NSNumber)?.doubleValue ?? 0
        rotation.fromValue = offset + current
        rotation.toValue = 0
        rotation.duration = 0.23
        rotation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer.add(rotation, forKey: headingRotation)
    }

    static func reflow(_ layer: CALayer, scale: CGFloat) {
        guard isEnabled, !layer.bounds.isEmpty else { return }
        let scale = max(1, scale)
        // Crossfading keeps the native editor and scroll anchor in place. Bound
        // the compositor snapshot because the editor can span an entire note.
        let pixels = layer.bounds.width * layer.bounds.height * scale * scale
        guard pixels <= 1_500_000 else { return }
        let transition = CATransition()
        transition.type = .fade
        transition.duration = 0.23
        transition.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer.add(transition, forKey: "notrail.editor.reflow")
    }

    static func noteRangeRects(
        _ range: NSRange, layout: NSLayoutManager, container: NSTextContainer, origin: CGPoint
    ) -> [CGRect] {
        guard range.location != NSNotFound, range.length > 0,
              let length = layout.textStorage?.length, NSMaxRange(range) <= length else { return [] }
        layout.ensureLayout(for: container)
        let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        var rects: [CGRect] = []
        layout.enumerateEnclosingRects(forGlyphRange: glyphs,
                                      withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
                                      in: container) { rect, _ in
            rects.append(rect.offsetBy(dx: origin.x, dy: origin.y))
        }
        return rects
    }

    static func highlight(_ rects: [CGRect], in layer: CALayer, color: CGColor) {
        guard !rects.isEmpty else { return }
        layer.sublayers?.first { $0.name == "notrail.editor.destination" }?.removeFromSuperlayer()
        let highlight = CAShapeLayer()
        highlight.name = "notrail.editor.destination"
        highlight.frame = layer.bounds
        let path = CGMutablePath()
        for rect in rects where rect.width > 0 {
            let frame = rect.insetBy(dx: -3, dy: 1)
            let radius = min(AppLayout.cornerRadius, frame.width / 2, frame.height / 2)
            path.addRoundedRect(in: frame, cornerWidth: radius, cornerHeight: radius)
        }
        highlight.path = path
        highlight.fillColor = color
        layer.addSublayer(highlight)
        remove(highlight, after: isEnabled ? 0.64 : 0.45, fading: isEnabled ? 0.33 : 0)
    }

    static func resetCompletedButton(_ layer: CALayer) {
        layer.removeAnimation(forKey: checklistReveal)
    }

    static func revealCompletedButton(_ layer: CALayer) {
        let visibility = CAKeyframeAnimation(keyPath: "opacity")
        visibility.values = [0, 0, 1]
        visibility.keyTimes = [0, 0.72, 1]
        visibility.duration = 0.32
        layer.add(visibility, forKey: checklistReveal)
    }

    static func checkmark(
        from oldFrame: CGRect, to newFrame: CGRect?, in layer: CALayer, accent: CGColor, ink: CGColor
    ) {
        guard isEnabled, !oldFrame.isEmpty else { return }
        let size: CGFloat = 16
        let center = CGPoint(x: oldFrame.midX, y: oldFrame.midY)
        let badge = CAShapeLayer()
        badge.name = "notrail.checklist.badge"
        layer.sublayers?.first { $0.name == badge.name }?.removeFromSuperlayer()
        badge.bounds = CGRect(x: 0, y: 0, width: size, height: size)
        badge.position = center
        badge.path = CGPath(ellipseIn: badge.bounds, transform: nil)
        badge.fillColor = accent
        badge.opacity = 0
        layer.addSublayer(badge)

        let stroke = CAShapeLayer()
        stroke.frame = badge.bounds
        let path = CGMutablePath()
        #if os(macOS)
        path.move(to: CGPoint(x: 4.1, y: 7.7))
        path.addLine(to: CGPoint(x: 7, y: 5.1))
        path.addLine(to: CGPoint(x: 12, y: 11))
        #else
        path.move(to: CGPoint(x: 4.1, y: 8.3))
        path.addLine(to: CGPoint(x: 7, y: 10.9))
        path.addLine(to: CGPoint(x: 12, y: 5))
        #endif
        stroke.path = path
        stroke.strokeColor = ink
        stroke.fillColor = nil
        stroke.lineWidth = 1.55
        stroke.lineCap = .round
        stroke.lineJoin = .round
        stroke.strokeEnd = 1
        badge.addSublayer(stroke)

        let draw = CABasicAnimation(keyPath: "strokeEnd")
        draw.fromValue = 0
        draw.toValue = 1
        draw.duration = 0.15
        draw.timingFunction = CAMediaTimingFunction(name: .easeOut)
        stroke.add(draw, forKey: "notrail.checklist.stroke")

        let scale = CAKeyframeAnimation(keyPath: "transform.scale")
        scale.values = [0.84, 1.08, 1.0]
        scale.keyTimes = [0, 0.68, 1]
        scale.duration = 0.25

        let move = CAKeyframeAnimation(keyPath: "position")
        let end = newFrame.map { CGPoint(x: $0.midX, y: $0.midY) } ?? center
        #if os(macOS)
        move.values = [center, center, end].map { NSValue(point: $0) }
        #else
        move.values = [center, center, end].map { NSValue(cgPoint: $0) }
        #endif
        move.keyTimes = [0, 0.28, 1]
        move.duration = 0.30
        move.timingFunctions = [.init(name: .linear), .init(name: .easeInEaseOut)]

        let visibility = CAKeyframeAnimation(keyPath: "opacity")
        visibility.values = [1, 1, 0]
        visibility.keyTimes = [0, NSNumber(value: newFrame == nil ? 0.50 : 0.74), 1]
        visibility.duration = 0.32

        let group = CAAnimationGroup()
        group.animations = [scale, move, visibility]
        group.duration = 0.32
        badge.add(group, forKey: "notrail.checklist.completion")
        remove(badge, after: 0.33, fading: 0)
    }

    private static func remove(_ layer: CALayer, after delay: TimeInterval, fading duration: TimeInterval) {
        if duration > 0 {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1
            fade.toValue = 0
            fade.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) + delay - duration
            fade.duration = duration
            fade.fillMode = .forwards
            fade.isRemovedOnCompletion = false
            layer.add(fade, forKey: "notrail.opacity")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak layer] in layer?.removeFromSuperlayer() }
    }
}
