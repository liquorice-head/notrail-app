#if os(iOS)
import ActivityKit
import Foundation
import SwiftUI
import WidgetKit

struct MeetingRecordingLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: MeetingRecordingActivityAttributes.self) { context in
            let presentation = MeetingRecordingPresentation(context: context)
            let colors = context.state.palette?.colors(for: .light)
            HStack(spacing: 12) {
                presentation.lockBadge
                VStack(alignment: .leading, spacing: 3) {
                    presentation.title
                        .font(.headline.weight(.semibold))
                    presentation.statusLabel
                        .font(.subheadline)
                        .foregroundStyle(colors?.secondary ?? .white.opacity(0.75))
                }
                .lineLimit(1)
                .minimumScaleFactor(0.72)
                .layoutPriority(1)
                .accessibilityElement(children: .combine)
                Spacer(minLength: 4)
                presentation.timer
                    .font(.system(.title, design: .monospaced, weight: .semibold))
                    .frame(width: 90, alignment: .trailing)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 13)
            .foregroundStyle(colors?.text ?? .white)
            .activityBackgroundTint(colors?.background ?? Color(red: 0.13, green: 0.11, blue: 0.18))
            .activitySystemActionForegroundColor(colors?.text ?? .white)
            .widgetURL(MeetingRecordingActivityAttributes.openURL)
        } dynamicIsland: { context in
            let presentation = MeetingRecordingPresentation(context: context, island: true)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.bottom) {
                    HStack(spacing: 9) {
                        presentation.wave(width: 30, height: 18)
                            .accessibilityHidden(true)
                        presentation.statusLabel
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.72)
                            .layoutPriority(1)
                        Spacer(minLength: 4)
                        presentation.timer
                            .font(.system(.title3, design: .monospaced, weight: .semibold))
                            .frame(width: 65, alignment: .trailing)
                    }
                    .padding(.horizontal, 7)
                    .padding(.bottom, 7)
                }
            } compactLeading: {
                presentation.wave(width: 20, height: 14)
            } compactTrailing: {
                presentation.timer
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .frame(width: 48, alignment: .trailing)
            } minimal: {
                presentation.wave(width: 17, height: 12)
            }
            .widgetURL(MeetingRecordingActivityAttributes.openURL)
        }
    }
}

private struct MeetingRecordingPresentation {
    let context: ActivityViewContext<MeetingRecordingActivityAttributes>

    var island = false
    private var isPaused: Bool { context.state.pausedDuration != nil }
    private var tint: Color {
        context.state.palette?.colors(for: .light, island: island).accent
            ?? (isPaused ? .orange : Color(red: 0.92, green: 0.83, blue: 1))
    }
    private var locale: Locale { Locale(identifier: context.attributes.language.rawValue) }

    private var status: String {
        text(isPaused ? "Recording paused" : "Recording in progress")
    }

    var title: Text { Text(verbatim: text("Meeting recording")) }
    var statusLabel: Text { Text(verbatim: status) }

    var lockBadge: some View {
        wave(width: 24, height: 19)
            .frame(width: 37, height: 37)
            .background(tint.opacity(0.14), in: Circle())
            .accessibilityHidden(true)
    }

    func wave(width: CGFloat, height: CGFloat) -> some View {
        Group {
            if isPaused {
                Image(systemName: "pause.fill")
                    .font(.system(size: height * 0.73, weight: .semibold))
                    .foregroundStyle(tint)
            } else {
                RecordingActivityWave(step: context.state.waveStep, width: width, height: height)
            }
        }
        .frame(width: width, height: height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: status))
    }

    var timer: some View {
        elapsedText
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.68)
            .multilineTextAlignment(.trailing)
            .foregroundStyle(tint)
            .accessibilityLabel(Text(verbatim: text("Recording duration")))
            .accessibilityValue(elapsedText)
    }

    private var elapsedText: Text {
        if let pausedDuration = context.state.pausedDuration {
            let pattern: Duration.TimeFormatStyle.Pattern = pausedDuration >= 3_600 ? .hourMinuteSecond : .minuteSecond
            return Text(verbatim: Duration.seconds(pausedDuration).formatted(.time(pattern: pattern).locale(locale)))
        }
        return Text(context.state.timerOrigin, style: .timer)
    }

    private func text(_ resource: LocalizedStringResource) -> String {
        var resource = resource
        resource.locale = locale
        return String(localized: resource)
    }
}

private struct RecordingActivityWave: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let step: Int
    let width: CGFloat
    let height: CGFloat

    private let envelope: [Double] = [0.50, 0.75, 1.00, 0.75, 0.50]
    private var amplitude: Double { reduceMotion ? 1 : Double(min(12, max(0, step))) / 12 }
    private var phase: Double { amplitude * .pi }

    var body: some View {
        let barWidth = width / 8
        HStack(spacing: barWidth * 0.66) {
            ForEach(envelope.indices, id: \.self) { index in
                let highlight = (1 + cos(phase - Double(index) * 1.08)) * 0.5
                Capsule()
                    .fill(Color(hue: 0.61 + 0.21 * highlight, saturation: 0.64 - 0.18 * highlight, brightness: 0.94 + 0.06 * highlight))
                    .frame(width: barWidth, height: height)
                    .scaleEffect(x: 1, y: 0.23 + amplitude * envelope[index] * (0.23 + 0.51 * highlight))
            }
        }
        .frame(width: width, height: height)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.65), value: step)
        .accessibilityHidden(true)
    }
}
#endif
