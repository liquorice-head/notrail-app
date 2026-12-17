import SwiftUI
#if os(iOS)
import UIKit

struct MeetingHoldTarget: Equatable {
    static let diameter: CGFloat = 50
    let microphone: CGRect

    let opensUpward: Bool

    var center: CGPoint { CGPoint(x: microphone.midX, y: microphone.midY + (opensUpward ? -66 : 66)) }

    func reached(from previous: CGPoint, to point: CGPoint) -> Bool {
        let radius = Self.diameter / 2
        let dx = point.x - center.x
        let dy = point.y - center.y
        if dx * dx + dy * dy <= radius * radius { return true }

        // A fast drag can cross the target between touch updates.
        let crossesTarget = opensUpward ? previous.y > center.y && point.y <= center.y
            : previous.y < center.y && point.y >= center.y
        guard crossesTarget else { return false }
        let fraction = (previous.y - center.y) / (previous.y - point.y)
        let crossingX = previous.x + (point.x - previous.x) * fraction
        return abs(crossingX - center.x) <= radius
    }
}

struct MeetingHoldMicrophone: UIViewRepresentable {
    let onDictate: () -> Void
    let onReveal: (MeetingHoldTarget) -> Void
    let onCancel: () -> Void
    let onMeeting: () -> Void

    func makeUIView(context: Context) -> MeetingMicrophoneButton {
        MeetingMicrophoneButton(frame: .zero)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: MeetingMicrophoneButton, context: Context) -> CGSize? {
        CGSize(width: 44, height: 44)
    }

    func updateUIView(_ button: MeetingMicrophoneButton, context: Context) {
        button.isEnabled = context.environment.isEnabled
        button.isAccessibilityElement = true
        button.accessibilityLabel = String(localized: "Voice Input", locale: context.environment.locale)
        button.accessibilityHint = String(localized: "Hold and slide toward the waveform to record a meeting", locale: context.environment.locale)
        button.accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: String(localized: "Start Meeting Recording", locale: context.environment.locale)) {
                [weak button] _ in button?.startAccessibleMeeting() ?? false
            }
        ]
        button.onDictate = onDictate
        button.onReveal = onReveal
        button.onCancel = onCancel
        button.onMeeting = onMeeting
    }
}

final class MeetingMicrophoneButton: UIButton {
    var onDictate: (() -> Void)?
    var onReveal: ((MeetingHoldTarget) -> Void)?
    var onCancel: (() -> Void)?
    var onMeeting: (() -> Void)?

    private var activeHold: (target: MeetingHoldTarget, lastPoint: CGPoint)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        let symbol = UIImage.SymbolConfiguration(pointSize: 19, weight: .medium)
        setImage(UIImage(systemName: "mic", withConfiguration: symbol), for: .normal)
        tintColor = .label
        accessibilityIdentifier = "capture-voice"
        accessibilityTraits = .button

        let hold = UILongPressGestureRecognizer(target: self, action: #selector(held(_:)))
        hold.minimumPressDuration = 0.42
        hold.allowableMovement = 14
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        tap.require(toFail: hold)
        addGestureRecognizer(hold)
        addGestureRecognizer(tap)
    }

    required init?(coder: NSCoder) { nil }

    override func accessibilityActivate() -> Bool {
        guard isEnabled, let onDictate else { return false }
        onDictate()
        return true
    }

    func startAccessibleMeeting() -> Bool {
        guard isEnabled, let onMeeting else { return false }
        onMeeting()
        return true
    }

    @objc private func tapped() {
        if isEnabled { onDictate?() }
    }

    @objc private func held(_ gesture: UILongPressGestureRecognizer) {
        switch gesture.state {
        case .began:
            guard isEnabled, let window, !bounds.isEmpty else { return }
            let frame = convert(bounds, to: window)
            let target = MeetingHoldTarget(microphone: frame, opensUpward: frame.midY - 92 >= window.safeAreaInsets.top)
            let point = gesture.location(in: window)
            activeHold = (target, point)
            AppHaptics.play(.selection)
            onReveal?(target)
        case .changed:
            guard let window, let current = activeHold else { return }
            let point = gesture.location(in: window)
            if current.target.reached(from: current.lastPoint, to: point) {
                activeHold = nil
                onMeeting?()
            } else {
                activeHold?.lastPoint = point
            }
        case .ended, .cancelled, .failed:
            guard activeHold != nil else { return }
            activeHold = nil
            onCancel?()
        default:
            break
        }
    }
}

struct MeetingHoldOverlay: View {
    let target: MeetingHoldTarget

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false
    @State private var pulseStarted: Date?

    var body: some View {
        GeometryReader { proxy in
            let origin = proxy.frame(in: .global).origin
            let center = appeared ? target.center : CGPoint(x: target.microphone.midX, y: target.microphone.midY)
            waveform
                .frame(width: MeetingHoldTarget.diameter, height: MeetingHoldTarget.diameter)
                .glassEffect(.regular.tint(Color.accentColor.opacity(0.22)), in: .circle)
                .scaleEffect(appeared ? 1 : 0.48)
                .opacity(appeared ? 1 : 0)
                .position(x: center.x - origin.x, y: center.y - origin.y)
                .accessibilityLabel("Meeting Recording")
                .accessibilityIdentifier("meeting-hold-record")
        }
        .allowsHitTesting(false)
        .task {
            if reduceMotion {
                appeared = true
                return
            }
            // Mount over the microphone before animating toward the target.
            try? await Task.sleep(for: .milliseconds(35))
            guard !Task.isCancelled else { return }
            withAnimation(.spring(response: 0.45, dampingFraction: 0.83)) { appeared = true }
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled else { return }
            pulseStarted = .now
            try? await Task.sleep(for: .milliseconds(660))
            pulseStarted = nil
        }
    }

    private var waveform: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: pulseStarted == nil)) { timeline in
            let fraction = pulseFraction(at: timeline.date)
            ZStack {
                if let fraction {
                    Circle()
                        .strokeBorder(Color.accentColor.opacity(0.66 * (1 - fraction)), lineWidth: 1.5)
                        .scaleEffect(1 + fraction * 0.32)
                }
                Image(systemName: "waveform")
                    .font(.system(size: 23, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .scaleEffect(1 + 0.16 * (1 - (fraction ?? 1)))
            }
        }
    }

    private func pulseFraction(at date: Date) -> CGFloat? {
        guard let pulseStarted else { return nil }
        let time = date.timeIntervalSince(pulseStarted)
        let interval = 0.22
        guard time >= 0, time < interval * 3 else { return nil }
        return CGFloat(time.truncatingRemainder(dividingBy: interval) / interval)
    }
}
#endif
