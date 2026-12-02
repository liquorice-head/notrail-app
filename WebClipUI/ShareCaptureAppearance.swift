import SwiftUI

extension View {
    func shareCaptureField() -> some View {
        let shape = RoundedRectangle(cornerRadius: AppLayout.cornerRadius)
        return textFieldStyle(.plain)
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .background(.quaternary.opacity(0.32), in: shape)
            .overlay { shape.strokeBorder(.primary.opacity(0.08)) }
    }
}

struct ShareCaptureButtonStyle: ButtonStyle {
    var prominent = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .fontWeight(prominent ? .semibold : .regular)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .frame(minHeight: 32)
            .foregroundStyle(prominent ? Color.white : Color.primary)
            .background {
                let shape = RoundedRectangle(cornerRadius: AppLayout.cornerRadius)
                if prominent {
                    shape.fill(.tint)
                } else {
                    shape.fill(.quaternary)
                }
            }
            .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.45)
    }
}
