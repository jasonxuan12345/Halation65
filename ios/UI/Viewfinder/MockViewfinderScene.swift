import SwiftUI

/// Offline artwork for exercising UI composition. It is deliberately bundled as
/// drawing code: no camera, remote images, or photo-library permission is needed.
struct MockViewfinderScene: View {
    var body: some View {
        Canvas { context, size in
            let w = size.width
            let h = size.height
            func rectangle(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ color: Color) {
                context.fill(Path(CGRect(x: x * w, y: y * h, width: width * w, height: height * h)), with: .color(color))
            }
            rectangle(0, 0, 1, 1, Color(hex: 0x656B68))
            rectangle(0, 0.18, 0.30, 0.58, Color(hex: 0x343B35))
            rectangle(0.04, 0.10, 0.18, 0.61, Color(hex: 0x77715F))
            rectangle(0.72, 0.06, 0.28, 0.70, Color(hex: 0x414139))
            rectangle(0.32, 0.34, 0.40, 0.42, Color(hex: 0x8A7960))
            rectangle(0.35, 0.47, 0.34, 0.05, Color(hex: 0xB09872))
            rectangle(0.36, 0.53, 0.30, 0.22, Color(hex: 0x252D27))
            rectangle(0.38, 0.55, 0.09, 0.18, Color(hex: 0xD9AA6C))
            rectangle(0.49, 0.55, 0.07, 0.18, Color(hex: 0x7D6848))
            rectangle(0.58, 0.55, 0.06, 0.18, Color(hex: 0xD6AE78))
            for row in 0..<4 {
                for column in 0..<2 {
                    rectangle(0.075 + CGFloat(column) * 0.075, 0.17 + CGFloat(row) * 0.115,
                              0.04, 0.065, (row + column).isMultiple(of: 3) ? Color(hex: 0xC8A87B) : Color(hex: 0x434A40))
                    rectangle(0.77 + CGFloat(column) * 0.12, 0.15 + CGFloat(row) * 0.13,
                              0.055, 0.075, Color(hex: 0x727567))
                }
            }
            var street = Path()
            street.move(to: CGPoint(x: 0, y: h)); street.addLine(to: CGPoint(x: w * 0.34, y: h * 0.73))
            street.addLine(to: CGPoint(x: w * 0.69, y: h * 0.73)); street.addLine(to: CGPoint(x: w, y: h))
            street.closeSubpath()
            context.fill(street, with: .color(Color(hex: 0x4F5148)))
            var curb = Path()
            curb.move(to: CGPoint(x: 0, y: h * 0.96)); curb.addLine(to: CGPoint(x: w * 0.35, y: h * 0.73))
            curb.move(to: CGPoint(x: w, y: h * 0.96)); curb.addLine(to: CGPoint(x: w * 0.68, y: h * 0.73))
            context.stroke(curb, with: .color(Color(hex: 0x97957D)), lineWidth: 2)
            rectangle(0.25, 0.40, 0.008, 0.43, Color(hex: 0x282F29))
            rectangle(0.23, 0.38, 0.07, 0.018, Color(hex: 0xD7BE8C))
            rectangle(0.67, 0.67, 0.015, 0.13, Color(hex: 0x252C25))
            rectangle(0.65, 0.65, 0.055, 0.04, Color(hex: 0x454E38))
            context.draw(Text("EVENING").font(.system(size: max(8, w * 0.024), weight: .medium, design: .monospaced))
                .foregroundColor(Color(hex: 0xECE0C0)), at: CGPoint(x: w * 0.51, y: h * 0.493))
        }.accessibilityLabel("傍晚街景演示画面")
    }
}
