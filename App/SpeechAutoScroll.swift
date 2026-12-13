import SwiftUI

struct SpeechAutoScroll: ViewModifier {
    @Binding private var isEnabled: Bool
    private let isPaused: Bool
    private let speed: Int
    private let onOffsetChange: (CGFloat) -> Void

    @State private var position = ScrollPosition()
    @State private var extent: ScrollExtent?
    @State private var userIsScrolling = false

    init(isEnabled: Binding<Bool>, isPaused: Bool, speed: Int, onOffsetChange: @escaping (CGFloat) -> Void) {
        _isEnabled = isEnabled
        self.isPaused = isPaused
        self.speed = speed
        self.onOffsetChange = onOffsetChange
    }

    private struct ScrollExtent: Equatable {
        let offset: CGFloat
        let end: CGFloat

        init(_ geometry: ScrollGeometry) {
            // ScrollPosition measures y from the top content edge, outside the bottom safe-area inset.
            end = max(0, geometry.contentSize.height - geometry.containerSize.height)
            offset = min(end, max(0, geometry.contentOffset.y + geometry.contentInsets.top))
        }
    }

    private var runningSpeed: Int? {
        guard isEnabled, !isPaused, !userIsScrolling, extent != nil else { return nil }
        return min(8, max(1, speed))
    }

    func body(content: Content) -> some View {
        content
            .scrollPosition($position)
            .onScrollGeometryChange(for: ScrollExtent.self, of: ScrollExtent.init) { _, updated in
                extent = updated
                onOffsetChange(updated.offset)
            }
            .onScrollPhaseChange { _, phase, context in
                extent = ScrollExtent(context.geometry)
                userIsScrolling = phase == .tracking || phase == .interacting || phase == .decelerating
            }
            .task(id: runningSpeed) {
                guard let runningSpeed else { return }
                await scroll(at: runningSpeed)
            }
    }

    @MainActor
    private func scroll(at speed: Int) async {
        let clock = ContinuousClock()
        let pointsPerSecond = CGFloat(speed) * 4
        var lastTick = clock.now
        var target: CGFloat?

        while !Task.isCancelled {
            do { try await clock.sleep(for: .milliseconds(16)) }
            catch { return }
            guard !Task.isCancelled, runningSpeed == speed, let extent else { return }

            if extent.end - extent.offset <= 0.5 {
                isEnabled = false
                return
            }

            let now = clock.now
            let elapsed = lastTick.duration(to: now).components
            let seconds = min(0.05, Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18)
            lastTick = now

            // Keep fractional motion between ticks even when layout rounds to screen pixels.
            let start = position.isPositionedByUser ? extent.offset : max(extent.offset, target ?? extent.offset)
            let next = min(extent.end, start + pointsPerSecond * seconds)
            target = next
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                position.scrollTo(y: next)
            }
        }
    }
}
