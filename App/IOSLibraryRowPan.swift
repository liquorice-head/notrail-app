#if os(iOS)
import SwiftUI
import UIKit

/// Recognizes horizontal row gestures without taking over vertical scrolling or taps.
struct IOSLibraryRowPan: UIViewRepresentable {
    var enabled: Bool
    var canSwipeLeading: Bool
    var canSwipeTrailing: Bool
    var onBegan: () -> Void
    var onChanged: (CGFloat) -> Void
    var onEnded: (CGFloat, CGFloat) -> Void
    var onCancelled: () -> Void
    var onOutsidePress: (() -> Void)? = nil

    func makeUIView(context: Context) -> Anchor { Anchor() }

    func updateUIView(_ view: Anchor, context: Context) {
        view.configuration = self
        view.attach()
    }

    static func dismantleUIView(_ view: Anchor, coordinator: ()) { view.detach() }

    final class OutsidePressObserver: UIGestureRecognizer {
        private let observe: (CGPoint) -> Void
        init(observe: @escaping (CGPoint) -> Void) {
            self.observe = observe
            super.init(target: nil, action: nil)
            cancelsTouchesInView = false
            delaysTouchesBegan = false
            delaysTouchesEnded = false
        }
        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            if let touch = touches.first, let view { observe(touch.location(in: view)) }
            state = .failed
        }
    }

    final class Anchor: UIView, UIGestureRecognizerDelegate {
        var configuration: IOSLibraryRowPan?
        private lazy var outsideObserver = OutsidePressObserver { [weak self] point in
            guard let self, let window = self.window,
                  !self.convert(self.bounds, to: window).contains(point),
                  let action = self.configuration?.onOutsidePress else { return }
            DispatchQueue.main.async { action() }
        }
        private lazy var pan: UIPanGestureRecognizer = {
            let recognizer = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
            recognizer.delegate = self
            recognizer.cancelsTouchesInView = true
            recognizer.maximumNumberOfTouches = 1
            recognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
            recognizer.allowedScrollTypesMask = []
            return recognizer
        }()

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            isAccessibilityElement = false
        }

        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            attach()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            attach()
        }

        func attach() {
            var ancestor = superview
            while ancestor != nil && !(ancestor is UICollectionViewCell) && !(ancestor is UITableViewCell) {
                ancestor = ancestor?.superview
            }
            guard window != nil, let cell = ancestor, let configuration, configuration.enabled else {
                detach()
                return
            }
            let host: UIView = (cell as? UICollectionViewCell)?.contentView ?? (cell as? UITableViewCell)?.contentView ?? cell
            if pan.view !== host {
                detach()
                host.addGestureRecognizer(pan)
            }
            if configuration.onOutsidePress != nil {
                if outsideObserver.view !== window { outsideObserver.view?.removeGestureRecognizer(outsideObserver); window?.addGestureRecognizer(outsideObserver) }
            } else {
                outsideObserver.view?.removeGestureRecognizer(outsideObserver)
            }
        }

        func detach() {
            if pan.state == .began || pan.state == .changed { configuration?.onCancelled() }
            pan.view?.removeGestureRecognizer(pan)
            outsideObserver.view?.removeGestureRecognizer(outsideObserver)
        }

        override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let configuration, configuration.enabled, let window else { return false }
            let velocity = pan.velocity(in: pan.view)
            guard abs(velocity.x) > abs(velocity.y) * 1.4, abs(velocity.x) > 0 else { return false }
            guard velocity.x > 0 ? configuration.canSwipeLeading : configuration.canSwipeTrailing else { return false }
            // Leave the leading screen edge to the navigation controller's interactive back gesture.
            let location = pan.location(in: window)
            let startX = location.x - pan.translation(in: window).x
            let isRTL = effectiveUserInterfaceLayoutDirection == .rightToLeft
            let leadingDistance = isRTL ? window.bounds.maxX - startX : startX - window.bounds.minX
            if leadingDistance < 24 && (isRTL ? velocity.x < 0 : velocity.x > 0) { return false }
            return true
        }

        @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
            guard let configuration else { return }
            let translation = recognizer.translation(in: recognizer.view).x
            switch recognizer.state {
            case .began:
                configuration.onBegan()
                configuration.onChanged(translation)
            case .changed:
                configuration.onChanged(translation)
            case .ended:
                configuration.onEnded(translation, recognizer.velocity(in: recognizer.view).x)
            case .cancelled, .failed:
                configuration.onCancelled()
            default:
                break
            }
        }
    }
}
#endif
