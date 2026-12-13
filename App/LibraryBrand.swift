import SwiftUI

struct LibraryWordmark: View {
    var size: CGFloat

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 1) {
            LibraryBrandMark()
                .frame(width: size * 0.88, height: size * 0.88)
                .alignmentGuide(.firstTextBaseline) { $0[.bottom] - size * 0.10 }
            Text(verbatim: "otrail")
                .font(.system(size: size, weight: .bold))
                .foregroundStyle(.primary)
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "Notrail"))
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("library-wordmark")
    }
}

struct LibraryBrandMark: View {
    var body: some View {
        LibraryBrandInitial()
            .fill(Color(red: 0.83, green: 0.12, blue: 0.04), style: FillStyle(eoFill: true))
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }
}

// The rounded N and fountain-pen nib follow the existing app icon.
private struct LibraryBrandInitial: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: 240, y: 679))
        path.addLine(to: CGPoint(x: 240, y: 385))
        path.addCurve(to: CGPoint(x: 429, y: 306), control1: CGPoint(x: 240, y: 266), control2: CGPoint(x: 351, y: 218))
        path.addLine(to: CGPoint(x: 600, y: 518))
        path.addCurve(to: CGPoint(x: 631, y: 515), control1: CGPoint(x: 620, y: 543), control2: CGPoint(x: 631, y: 530))
        path.addLine(to: CGPoint(x: 631, y: 284))
        path.addCurve(to: CGPoint(x: 758, y: 284), control1: CGPoint(x: 631, y: 200), control2: CGPoint(x: 758, y: 200))
        path.addLine(to: CGPoint(x: 758, y: 574))
        path.addCurve(to: CGPoint(x: 781, y: 673), control1: CGPoint(x: 750, y: 632), control2: CGPoint(x: 798, y: 642))
        path.addCurve(to: CGPoint(x: 734, y: 763), control1: CGPoint(x: 758, y: 703), control2: CGPoint(x: 744, y: 738))
        path.addLine(to: CGPoint(x: 733, y: 682))
        path.addCurve(to: CGPoint(x: 725, y: 682), control1: CGPoint(x: 756, y: 674), control2: CGPoint(x: 730, y: 639))
        path.addCurve(to: CGPoint(x: 725, y: 682), control1: CGPoint(x: 704, y: 674), control2: CGPoint(x: 717, y: 651))
        path.addLine(to: CGPoint(x: 725, y: 763))
        path.addCurve(to: CGPoint(x: 673, y: 674), control1: CGPoint(x: 707, y: 721), control2: CGPoint(x: 692, y: 697))
        path.addLine(to: CGPoint(x: 688, y: 625))
        path.addCurve(to: CGPoint(x: 565, y: 622), control1: CGPoint(x: 649, y: 671), control2: CGPoint(x: 598, y: 660))
        path.addLine(to: CGPoint(x: 379, y: 385))
        path.addCurve(to: CGPoint(x: 343, y: 392), control1: CGPoint(x: 360, y: 360), control2: CGPoint(x: 343, y: 376))
        path.addLine(to: CGPoint(x: 343, y: 679))
        path.addCurve(to: CGPoint(x: 240, y: 679), control1: CGPoint(x: 343, y: 749), control2: CGPoint(x: 240, y: 749))
        path.closeSubpath()
        return path.applying(CGAffineTransform(translationX: -240, y: -220))
            .applying(CGAffineTransform(scaleX: rect.width / 543, y: rect.height / 543))
            .applying(CGAffineTransform(translationX: rect.minX, y: rect.minY))
    }
}
