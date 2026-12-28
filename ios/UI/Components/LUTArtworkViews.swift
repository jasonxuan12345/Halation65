import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

#if canImport(UIKit)
private enum LUTIconAssets {
    static func cameraName(for entry: LUTEntry) -> String? {
        if entry.isImported {
            if let iconID = entry.cameraIconID, CameraIconCatalog.isValid(id: iconID) {
                return CameraIconCatalog.assetName(for: iconID)
            }
            return nil
        }
        return "camera-\(entry.id)"
    }

    static func filmName(for entry: LUTEntry) -> String? {
        entry.isImported ? nil : "film-\(entry.id)"
    }

    static func lensName(for profile: OpticalLensProfile) -> String? {
        profile == .none ? nil : profile.rawValue
    }

    static func image(named name: String) -> UIImage? {
        if let asset = UIImage(named: name) { return asset }
        for subdirectory in [nil as String?, "LUTIcons", "Resources/LUTIcons"] {
            if let url = Bundle.main.url(forResource: name, withExtension: "png", subdirectory: subdirectory),
               let data = try? Data(contentsOf: url),
               let image = UIImage(data: data) {
                return image
            }
        }
        return nil
    }
}
#endif

struct CameraBodyArtworkView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let entry: LUTEntry
    var isSelected: Bool = false
    var size: CGSize = CGSize(width: 64, height: 56)
    var showBadges: Bool = true

    private static let bodyTone = Color(hex: 0x1C1E1A)
  private static let stroke = Color(hex: 0x48484E)

    var body: some View {
        ZStack {
            artwork
                .scaleEffect(isSelected && !reduceMotion ? 1.04 : 1)
                .animation(reduceMotion ? CameraUITheme.reducedMotionFade : CameraUITheme.selectionAnimation, value: isSelected)
            if isSelected {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(CameraUITheme.record, lineWidth: 1.5)
                    .padding(-4)
            }
        }
        .frame(width: size.width + 8, height: size.height)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var artwork: some View {
#if canImport(UIKit)
        if let name = LUTIconAssets.cameraName(for: entry),
           let uiImage = LUTIconAssets.image(named: name) {
            Image(uiImage: uiImage)
                .resizable()
                .scaledToFit()
                .frame(width: size.width * 0.9, height: size.height * 0.92)
        } else {
            vectorArtwork
        }
#else
        vectorArtwork
#endif
    }

    @ViewBuilder
    private var vectorArtwork: some View {
        let scale = size.width / 64
        Group {
            switch style {
            case .arriRig: arriRigBody
            case .fujiRF: fujiRFBody
            case .leicaM: leicaMBody
            case .hasselblad: hasselbladBody
            case .olympus: olympusBody
            case .lumix, .oliveRF: compactRFBody
            }
        }
        .scaleEffect(scale, anchor: .center)
        .frame(width: size.width, height: size.height)
    }

    private var style: CameraArtworkStyle { .forEntry(entry) }
    private var finish: Color { style.finishColor }

    // MARK: - ARRI cinema rig

    private var arriRigBody: some View {
        Canvas { context, size in
            let s = size.width / 64
            func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ color: Color, radius: CGFloat = 0) {
                let r = CGRect(x: x * s, y: y * s, width: w * s, height: h * s)
                if radius > 0 {
                    context.fill(Path(roundedRect: r, cornerRadius: radius * s), with: .color(color))
                } else {
                    context.fill(Path(r), with: .color(color))
                }
            }
            rect(20, 3, 24, 4, Color(hex: 0x2A2D27), radius: 1)
            rect(24, 7, 3, 4, CameraUITheme.elevated)
            rect(37, 7, 3, 4, CameraUITheme.elevated)
            rect(11, 11, 42, 33, finish, radius: 2.5)
            rect(14, 14, 12, 10, Color(hex: 0x141513), radius: 1)
            rect(44, 15, 5, 2, Color(hex: 0xC9A84C))
            rect(44, 19, 5, 2, Color(hex: 0x4D7A9E))
            let lens = CGRect(x: 21.5 * s, y: 18.5 * s, width: 21 * s, height: 21 * s)
            context.fill(Path(ellipseIn: lens), with: .color(Color(hex: 0x121311)))
            context.stroke(Path(ellipseIn: lens.insetBy(dx: 0.4 * s, dy: 0.4 * s)), with: .color(Color(hex: 0x6E7266)), lineWidth: 1.3 * s)
            let inner = lens.insetBy(dx: 3.5 * s, dy: 3.5 * s)
            context.fill(Path(ellipseIn: inner), with: .color(Color(hex: 0x1A1C19)))
            let pupil = inner.insetBy(dx: 3.2 * s, dy: 3.2 * s)
            context.fill(Path(ellipseIn: pupil), with: .color(Color(hex: 0x08080A)))
        }
        .frame(width: 64, height: 48)
    }

    private var fujiRFBody: some View {
        compactRangefinderShell(topPlate: finish, prism: Color(hex: 0x9B9D95), dialMid: CameraUITheme.elevated, dialRight: Color(hex: 0xC6C7BF))
    }

    private var leicaMBody: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 4.5 * 48 / 64, style: .continuous)
                .fill(finish)
                .frame(width: 46 * 48 / 64, height: 32.5 * 48 / 64)
                .offset(y: 4 * 48 / 64)
            Rectangle().fill(CameraUITheme.elevated).frame(width: 46 * 48 / 64, height: 0.8).offset(y: -2)
            Circle().fill(Color(hex: 0xB83B33)).frame(width: 4, height: 4).offset(x: 12, y: -8)
            lensStack(centerX: 0, centerY: 6, outer: Color.black)
        }
        .frame(width: 64, height: 46)
    }

    private var hasselbladBody: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(finish)
                .frame(width: 40, height: 34)
                .offset(y: 4)
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(Color(hex: 0x141513))
                .frame(width: 18, height: 10)
                .offset(y: -14)
            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                .stroke(Self.stroke, lineWidth: 0.8)
                .frame(width: 40, height: 34)
                .offset(y: 4)
            lensStack(centerX: 0, centerY: 5, outer: Color(hex: 0x121311), scale: 0.85)
        }
        .frame(width: 64, height: 48)
    }

    private var olympusBody: some View {
        ZStack {
            Path { path in
                path.move(to: CGPoint(x: 22, y: 8))
                path.addLine(to: CGPoint(x: 42, y: 8))
                path.addLine(to: CGPoint(x: 38, y: 16))
                path.addLine(to: CGPoint(x: 26, y: 16))
                path.closeSubpath()
            }
            .fill(Color(hex: 0x2A2D27))
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(Self.bodyTone)
                .frame(width: 44, height: 30)
                .offset(y: 6)
            Path { path in
                path.move(to: CGPoint(x: 10, y: 14))
                path.addLine(to: CGPoint(x: 54, y: 14))
                path.addLine(to: CGPoint(x: 52, y: 18))
                path.addLine(to: CGPoint(x: 12, y: 18))
                path.closeSubpath()
            }
            .fill(finish)
            .offset(y: 2)
            RoundedRectangle(cornerRadius: 1, style: .continuous)
                .fill(Color.black)
                .frame(width: 8, height: 5)
                .offset(x: -14, y: -4)
            lensStack(centerX: 0, centerY: 8, outer: Color.black)
        }
        .frame(width: 64, height: 46)
    }

    private var compactRFBody: some View {
        let top = finish
        return compactRangefinderShell(topPlate: top, prism: Self.stroke, dialMid: Self.stroke, dialRight: Color(hex: 0x686C5E))
    }

    private func compactRangefinderShell(topPlate: Color, prism: Color, dialMid: Color, dialRight: Color) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(Self.bodyTone)
                .frame(width: 46, height: 32.5)
                .offset(y: 4)
            Path { path in
                path.move(to: CGPoint(x: 9.5, y: 14.5))
                path.addCurve(to: CGPoint(x: 14, y: 10.5), control1: CGPoint(x: 9.5, y: 12), control2: CGPoint(x: 11.5, y: 10.5))
                path.addLine(to: CGPoint(x: 50, y: 10.5))
                path.addCurve(to: CGPoint(x: 54.5, y: 14.5), control1: CGPoint(x: 52.5, y: 10.5), control2: CGPoint(x: 54.5, y: 12))
                path.addLine(to: CGPoint(x: 54.5, y: 19))
                path.addLine(to: CGPoint(x: 9.5, y: 19))
                path.closeSubpath()
            }
            .fill(topPlate)
            .frame(width: 64, height: 46)
            RoundedRectangle(cornerRadius: 0.8, style: .continuous)
                .fill(prism)
                .frame(width: 7, height: 3.5)
                .offset(x: -13, y: -14)
            RoundedRectangle(cornerRadius: 0.8, style: .continuous)
                .fill(dialMid)
                .frame(width: 9, height: 4.5)
                .offset(x: -1, y: -15)
            RoundedRectangle(cornerRadius: 0.8, style: .continuous)
                .fill(dialRight)
                .frame(width: 6, height: 3.5)
                .offset(x: 14, y: -14)
            RoundedRectangle(cornerRadius: 0.8, style: .continuous)
                .stroke(Self.stroke.opacity(0.7), lineWidth: 0.7)
                .frame(width: 8, height: 4.5)
                .offset(x: -16, y: -10)
            lensStack(centerX: style == .oliveRF ? 1 : 2, centerY: 7, outer: Color.black)
        }
        .frame(width: 64, height: 46)
    }

    private func lensStack(centerX: CGFloat, centerY: CGFloat, outer: Color, scale: CGFloat = 1) -> some View {
        ZStack {
            Circle().fill(outer).frame(width: 20 * scale, height: 20 * scale)
            Circle().stroke(Color(hex: 0x767A6E), lineWidth: 1.3 * scale).frame(width: 20 * scale, height: 20 * scale)
            Circle().fill(Color(hex: 0x1E201C)).frame(width: 13.6 * scale, height: 13.6 * scale)
            Circle().fill(Color(hex: 0x0A0B09)).frame(width: 7.2 * scale, height: 7.2 * scale)
            Circle().fill(Color.white.opacity(0.35)).frame(width: 2.2 * scale, height: 2.2 * scale).offset(x: -1.5, y: -1.5)
        }
        .offset(x: centerX, y: centerY)
    }
}

struct FilmCartridgeArtworkView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let entry: LUTEntry
    var isSelected: Bool = false
    var size: CGSize = CGSize(width: 62, height: 64)
    var appearanceOverride: CartridgeAppearance? = nil
    var coverDirectory: URL? = nil
    var showBadges: Bool = true

    private var resolvedAppearance: CartridgeAppearance {
        appearanceOverride ?? entry.cartridgeAppearance ?? CartridgeAppearance.automatic(for: entry)
    }

    private var labelTitle: String {
        if let short = resolvedAppearance.shortTitle, !short.isEmpty { return short }
        return String(entry.name.prefix(14)).uppercased()
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            cartridgeBody
                .scaleEffect(isSelected && !reduceMotion ? 1.04 : 1)
                .animation(reduceMotion ? CameraUITheme.reducedMotionFade : CameraUITheme.selectionAnimation, value: isSelected)
            if showBadges, entry.isImported {
                Image(systemName: "pencil")
                    .font(.system(size: 7, weight: .bold))
                    .foregroundStyle(CameraUITheme.record)
                    .padding(3)
                    .background(CameraUITheme.panel.opacity(0.92), in: RoundedRectangle(cornerRadius: 4))
                    .offset(x: 2, y: -4)
            }
            if isSelected {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(CameraUITheme.record, lineWidth: 1.5)
                    .padding(-4)
            }
        }
        .frame(width: size.width, height: size.height)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var cartridgeBody: some View {
        Group {
#if canImport(UIKit)
            if !entry.isImported, appearanceOverride == nil,
               let name = LUTIconAssets.filmName(for: entry),
               let uiImage = LUTIconAssets.image(named: name) {
                Image(uiImage: uiImage)
                    .resizable()
                    .scaledToFit()
                    .frame(width: size.width * 0.92, height: size.height * 0.92)
            } else {
                Skeuomorphic135CartridgeView(
                    appearance: resolvedAppearance,
                    labelTitle: labelTitle,
                    coverDirectory: coverDirectory,
                    size: size
                )
            }
#else
            Skeuomorphic135CartridgeView(
                appearance: resolvedAppearance,
                labelTitle: labelTitle,
                coverDirectory: coverDirectory,
                size: size
            )
#endif
        }
        .overlay(groundShadow)
    }

    private var groundShadow: some View {
        Ellipse()
            .fill(.black.opacity(0.72))
            .frame(width: size.width * 0.96, height: 4)
            .blur(radius: 2)
            .offset(y: size.height * 0.42)
    }

}

struct LensBarrelArtworkView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let profile: OpticalLensProfile
    var isSelected: Bool = false
    var compact: Bool = false

    private var size: CGSize {
        compact ? CGSize(width: 56, height: 56) : CGSize(width: 72, height: 72)
    }

    var body: some View {
        ZStack {
            artwork
                .scaleEffect(isSelected && !reduceMotion ? 1.04 : 1)
                .animation(reduceMotion ? CameraUITheme.reducedMotionFade : CameraUITheme.selectionAnimation, value: isSelected)
            if isSelected {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(CameraUITheme.record, lineWidth: 1.5)
                    .padding(-4)
            }
        }
        .frame(width: size.width + 8, height: size.height)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var artwork: some View {
#if canImport(UIKit)
        if let name = LUTIconAssets.lensName(for: profile),
           let uiImage = LUTIconAssets.image(named: name) {
            Image(uiImage: uiImage)
                .resizable()
                .scaledToFit()
                .frame(width: size.width * 0.92, height: size.height * 0.92)
        } else {
            vectorArtwork
        }
#else
        vectorArtwork
#endif
    }

    private var vectorArtwork: some View {
        Canvas { context, canvasSize in
            let side = min(canvasSize.width, canvasSize.height)
            let origin = CGPoint(x: (canvasSize.width - side) / 2, y: (canvasSize.height - side) / 2)
            let rect = CGRect(origin: origin, size: CGSize(width: side, height: side))
            drawBarrel(context: &context, in: rect)
        }
        .frame(width: size.width, height: size.height)
        .shadow(color: .black.opacity(0.45), radius: 4, y: 3)
    }

    private func drawBarrel(context: inout GraphicsContext, in rect: CGRect) {
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let r = rect.width * 0.48
        switch profile {
        case .none:
            drawNative(context: &context, center: c, radius: r)
        case .noct50:
            drawNoct(context: &context, center: c, radius: r)
        case .classic35:
            drawClassic(context: &context, center: c, radius: r)
        case .anamorphic40:
            drawAnamorphic(context: &context, center: c, radius: r)
        case .helios58:
            drawHelios(context: &context, center: c, radius: r)
        }
    }

    private func fillCircle(_ context: inout GraphicsContext, center: CGPoint, radius: CGFloat, color: Color) {
        let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        context.fill(Path(ellipseIn: rect), with: .color(color))
    }

    private func strokeCircle(_ context: inout GraphicsContext, center: CGPoint, radius: CGFloat, color: Color, width: CGFloat) {
        let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        context.stroke(Path(ellipseIn: rect), with: .color(color), lineWidth: width)
    }

    private func drawNative(context: inout GraphicsContext, center: CGPoint, radius: CGFloat) {
        fillCircle(&context, center: center, radius: radius, color: Color(hex: 0x1A1C19))
        strokeCircle(&context, center: center, radius: radius * 0.96, color: Color(hex: 0x5A5E54), width: radius * 0.06)
        fillCircle(&context, center: center, radius: radius * 0.62, color: Color(hex: 0x0C0D0B))
        fillCircle(&context, center: center, radius: radius * 0.28, color: Color(hex: 0x151714))
        fillCircle(&context, center: CGPoint(x: center.x - radius * 0.12, y: center.y - radius * 0.12),
                   radius: radius * 0.07, color: Color.white.opacity(0.28))
    }

    private func drawNoct(context: inout GraphicsContext, center: CGPoint, radius: CGFloat) {
        fillCircle(&context, center: center, radius: radius, color: Color(hex: 0x121311))
        strokeCircle(&context, center: center, radius: radius * 0.97, color: Color(hex: 0x3A3C38), width: radius * 0.05)
        for i in 0..<36 {
            let a = CGFloat(i) / 36 * .pi * 2
            let inner = radius * 0.90
            let outer = radius * 0.97
            var tick = Path()
            tick.move(to: CGPoint(x: center.x + cos(a) * inner, y: center.y + sin(a) * inner))
            tick.addLine(to: CGPoint(x: center.x + cos(a) * outer, y: center.y + sin(a) * outer))
            context.stroke(tick, with: .color(Color.white.opacity(i % 3 == 0 ? 0.55 : 0.22)), lineWidth: radius * 0.018)
        }
        fillCircle(&context, center: center, radius: radius * 0.78, color: Color(hex: 0x0A0B0A))
        fillCircle(&context, center: center, radius: radius * 0.70, color: Color(hex: 0x16181A))
        context.fill(
            Path(ellipseIn: CGRect(x: center.x - radius * 0.62, y: center.y - radius * 0.62,
                                   width: radius * 1.24, height: radius * 1.24)),
            with: .radialGradient(
                Gradient(colors: [
                    Color(hex: 0x6B3FA0).opacity(0.55),
                    Color(hex: 0x1F8A62).opacity(0.35),
                    Color(hex: 0x0A0C10)
                ]),
                center: CGPoint(x: center.x - radius * 0.12, y: center.y - radius * 0.16),
                startRadius: 0,
                endRadius: radius * 0.70
            )
        )
        fillCircle(&context, center: center, radius: radius * 0.22, color: Color(hex: 0x050506))
        fillCircle(&context, center: CGPoint(x: center.x - radius * 0.18, y: center.y - radius * 0.20),
                   radius: radius * 0.08, color: Color.white.opacity(0.42))
        fillCircle(&context, center: CGPoint(x: center.x + radius * 0.62, y: center.y - radius * 0.58),
                   radius: radius * 0.07, color: Color(hex: 0xC62828))
    }

    private func drawClassic(context: inout GraphicsContext, center: CGPoint, radius: CGFloat) {
        fillCircle(&context, center: center, radius: radius, color: Color(hex: 0xC5C7C2))
        for i in 0..<48 {
            let a = CGFloat(i) / 48 * .pi * 2
            var knurl = Path()
            knurl.move(to: CGPoint(x: center.x + cos(a) * radius * 0.86, y: center.y + sin(a) * radius * 0.86))
            knurl.addLine(to: CGPoint(x: center.x + cos(a) * radius * 0.99, y: center.y + sin(a) * radius * 0.99))
            context.stroke(knurl, with: .color(Color(hex: 0x8E918A).opacity(0.85)), lineWidth: radius * 0.028)
        }
        strokeCircle(&context, center: center, radius: radius * 0.84, color: Color(hex: 0xE8EAE4), width: radius * 0.03)
        fillCircle(&context, center: center, radius: radius * 0.78, color: Color(hex: 0x2A2C28))
        context.fill(
            Path(ellipseIn: CGRect(x: center.x - radius * 0.58, y: center.y - radius * 0.58,
                                   width: radius * 1.16, height: radius * 1.16)),
            with: .radialGradient(
                Gradient(colors: [
                    Color(hex: 0xD4A24A).opacity(0.45),
                    Color(hex: 0x3A8A86).opacity(0.40),
                    Color(hex: 0x101210)
                ]),
                center: CGPoint(x: center.x + radius * 0.10, y: center.y - radius * 0.12),
                startRadius: 0,
                endRadius: radius * 0.62
            )
        )
        fillCircle(&context, center: center, radius: radius * 0.20, color: Color(hex: 0x070808))
        fillCircle(&context, center: CGPoint(x: center.x - radius * 0.14, y: center.y - radius * 0.16),
                   radius: radius * 0.06, color: Color.white.opacity(0.38))
        var lever = Path()
        lever.addRoundedRect(
            in: CGRect(x: center.x - radius * 0.16, y: center.y + radius * 0.78,
                       width: radius * 0.32, height: radius * 0.16),
            cornerSize: CGSize(width: radius * 0.08, height: radius * 0.08)
        )
        context.fill(lever, with: .color(Color(hex: 0xB8BBB4)))
        context.stroke(lever, with: .color(Color(hex: 0x6E726A)), lineWidth: radius * 0.02)
    }

    private func drawAnamorphic(context: inout GraphicsContext, center: CGPoint, radius: CGFloat) {
        fillCircle(&context, center: center, radius: radius, color: Color(hex: 0x161714))
        for i in 0..<28 {
            let a = CGFloat(i) / 28 * .pi * 2
            var tooth = Path()
            let inner = radius * 0.88
            let outer = radius * 0.99
            tooth.move(to: CGPoint(x: center.x + cos(a) * inner, y: center.y + sin(a) * inner))
            tooth.addLine(to: CGPoint(x: center.x + cos(a + 0.04) * outer, y: center.y + sin(a + 0.04) * outer))
            tooth.addLine(to: CGPoint(x: center.x + cos(a + 0.10) * inner, y: center.y + sin(a + 0.10) * inner))
            context.fill(tooth, with: .color(Color(hex: 0x2C2E2A)))
        }
        strokeCircle(&context, center: center, radius: radius * 0.86, color: Color(hex: 0x4A4E48), width: radius * 0.04)
        fillCircle(&context, center: center, radius: radius * 0.78, color: Color(hex: 0x0C0D0C))
        let oval = CGRect(x: center.x - radius * 0.34, y: center.y - radius * 0.62,
                          width: radius * 0.68, height: radius * 1.24)
        context.fill(Path(ellipseIn: oval), with: .color(Color(hex: 0x101418)))
        context.fill(
            Path(ellipseIn: oval.insetBy(dx: radius * 0.04, dy: radius * 0.06)),
            with: .radialGradient(
                Gradient(colors: [
                    Color(hex: 0x3EC8FF).opacity(0.55),
                    Color(hex: 0x1A4A78).opacity(0.45),
                    Color(hex: 0x07090C)
                ]),
                center: CGPoint(x: center.x, y: center.y - radius * 0.08),
                startRadius: 0,
                endRadius: radius * 0.62
            )
        )
        var flare = Path()
        flare.addRect(CGRect(x: center.x - radius * 0.62, y: center.y - radius * 0.035,
                             width: radius * 1.24, height: radius * 0.07))
        context.fill(flare, with: .color(Color(hex: 0x5AD8FF).opacity(0.55)))
        fillCircle(&context, center: CGPoint(x: center.x - radius * 0.08, y: center.y - radius * 0.18),
                   radius: radius * 0.06, color: Color.white.opacity(0.40))
    }

    private func drawHelios(context: inout GraphicsContext, center: CGPoint, radius: CGFloat) {
        fillCircle(&context, center: center, radius: radius, color: Color(hex: 0x1A1A1A))
        for i in 0..<18 {
            let a0 = CGFloat(i) / 18 * .pi * 2
            let a1 = a0 + .pi / 18
            var wave = Path()
            wave.move(to: CGPoint(x: center.x + cos(a0) * radius * 0.78, y: center.y + sin(a0) * radius * 0.78))
            wave.addLine(to: CGPoint(x: center.x + cos(a0) * radius * 0.98, y: center.y + sin(a0) * radius * 0.98))
            wave.addLine(to: CGPoint(x: center.x + cos(a1) * radius * 0.98, y: center.y + sin(a1) * radius * 0.98))
            wave.addLine(to: CGPoint(x: center.x + cos(a1) * radius * 0.78, y: center.y + sin(a1) * radius * 0.78))
            wave.closeSubpath()
            context.fill(wave, with: .color(i.isMultiple(of: 2) ? Color(hex: 0xE8E6E0) : Color(hex: 0x1C1C1C)))
        }
        strokeCircle(&context, center: center, radius: radius * 0.76, color: Color(hex: 0x3A3A3A), width: radius * 0.04)
        fillCircle(&context, center: center, radius: radius * 0.70, color: Color(hex: 0x12100C))
        context.fill(
            Path(ellipseIn: CGRect(x: center.x - radius * 0.54, y: center.y - radius * 0.54,
                                   width: radius * 1.08, height: radius * 1.08)),
            with: .radialGradient(
                Gradient(colors: [
                    Color(hex: 0xE0B85A).opacity(0.50),
                    Color(hex: 0x8A6230).opacity(0.35),
                    Color(hex: 0x0C0A08)
                ]),
                center: CGPoint(x: center.x - radius * 0.08, y: center.y - radius * 0.10),
                startRadius: 0,
                endRadius: radius * 0.56
            )
        )
        fillCircle(&context, center: center, radius: radius * 0.18, color: Color(hex: 0x080706))
        fillCircle(&context, center: CGPoint(x: center.x - radius * 0.12, y: center.y - radius * 0.14),
                   radius: radius * 0.055, color: Color(hex: 0xF0D48A).opacity(0.55))
    }
}

/// 135 暗盒：512×512 黑盖素坯分层合成
private struct Skeuomorphic135CartridgeView: View {
    let appearance: CartridgeAppearance
    let labelTitle: String
    let coverDirectory: URL?
    let size: CGSize

    private static let labelMinX: CGFloat = 0.2695
    private static let labelMaxX: CGFloat = 0.7422
    private static let labelMinY: CGFloat = 0.2500
    private static let labelMaxY: CGFloat = 0.8320

    private var labelBg: Color { cartridgeColor(appearance.labelBgHex) }
    private var accent: Color { cartridgeColor(appearance.accentHex) }
    private var ink: Color {
        cartridgePaperIsDark(appearance.labelBgHex)
            ? Color(hex: 0xF2EDE4)
            : Color(hex: 0x252724)
    }

    var body: some View {
        ZStack {
            squareStack
        }
        .frame(width: size.width, height: size.height)
    }

    @ViewBuilder
    private var squareStack: some View {
#if canImport(UIKit)
        let shell = LUTIconAssets.image(named: "film-custom-shell")
        let labelMask = LUTIconAssets.image(named: "film-custom-label-mask")
        let labelShading = LUTIconAssets.image(named: "film-custom-label-shading")
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            let offsetX = (geo.size.width - side) / 2
            let offsetY = (geo.size.height - side) / 2
            ZStack {
                if let shell {
                    Image(uiImage: shell)
                        .resizable()
                        .scaledToFit()
                        .frame(width: side, height: side)
                        .position(x: geo.size.width / 2, y: geo.size.height / 2)
                }
                labelComposite(side: side, offsetX: offsetX, offsetY: offsetY)
                    .frame(width: side, height: side)
                    .position(x: geo.size.width / 2, y: geo.size.height / 2)
                    .mask {
                        if let labelMask {
                            Image(uiImage: labelMask)
                                .resizable()
                                .scaledToFit()
                        }
                    }
                if let labelShading {
                    Image(uiImage: labelShading)
                        .resizable()
                        .scaledToFit()
                        .frame(width: side, height: side)
                        .blendMode(.multiply)
                        .position(x: geo.size.width / 2, y: geo.size.height / 2)
                }
                if cartridgePaperIsDark(appearance.labelBgHex), labelMask != nil {
                    LinearGradient(
                        colors: [.white.opacity(0.10), .clear],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: side * 0.22, height: side)
                    .offset(x: -side * 0.18)
                    .frame(width: side, height: side)
                    .position(x: geo.size.width / 2, y: geo.size.height / 2)
                    .mask {
                        if let labelMask {
                            Image(uiImage: labelMask)
                                .resizable()
                                .scaledToFit()
                        }
                    }
                }
            }
        }
#else
        Color.gray.opacity(0.35)
#endif
    }

    private func labelComposite(side: CGFloat, offsetX: CGFloat, offsetY: CGFloat) -> some View {
        let rect = labelFrame(side: side, offsetX: offsetX, offsetY: offsetY)
        return ZStack(alignment: .topLeading) {
#if canImport(UIKit)
            if appearance.motif == .customImage, let cover = customCoverImage {
                Image(uiImage: cover)
                    .resizable()
                    .scaledToFill()
                    .frame(width: rect.width, height: rect.height)
                    .clipped()
                    .overlay(alignment: .bottom) {
                        LinearGradient(
                            colors: [.clear, .black.opacity(0.45)],
                            startPoint: .center,
                            endPoint: .bottom
                        )
                        .frame(height: rect.height * 0.42)
                    }
            } else {
                labelPaperStack(width: rect.width, height: rect.height)
            }
#else
            labelPaperStack(width: rect.width, height: rect.height)
#endif
            labelTypography(width: rect.width, height: rect.height)
        }
        .frame(width: side, height: side, alignment: .topLeading)
        .offset(x: rect.minX - offsetX, y: rect.minY - offsetY)
    }

    private func labelPaperStack(width: CGFloat, height: CGFloat) -> some View {
        ZStack {
            labelBg.frame(width: width, height: height)
            stripeLayer(width: width, height: height)
        }
    }

    private func labelFrame(side: CGFloat, offsetX: CGFloat, offsetY: CGFloat) -> CGRect {
        CGRect(
            x: offsetX + side * Self.labelMinX,
            y: offsetY + side * Self.labelMinY,
            width: side * (Self.labelMaxX - Self.labelMinX),
            height: side * (Self.labelMaxY - Self.labelMinY)
        )
    }

    @ViewBuilder
    private func stripeLayer(width: CGFloat, height: CGFloat) -> some View {
        switch appearance.stripe {
        case .none:
            EmptyView()
        case .single:
            VStack {
                Spacer()
                Rectangle()
                    .fill(accent)
                    .frame(height: max(2, height * 0.055))
            }
            .frame(width: width, height: height)
        case .double:
            VStack {
                Rectangle()
                    .fill(accent.opacity(0.92))
                    .frame(height: max(2, height * 0.042))
                Spacer()
                Rectangle()
                    .fill(accent.opacity(0.88))
                    .frame(height: max(2, height * 0.042))
            }
            .frame(width: width, height: height)
            .padding(.vertical, height * 0.08)
        case .diagonal:
            GeometryReader { geo in
                ZStack {
                    Path { path in
                        path.move(to: CGPoint(x: 0, y: geo.size.height * 0.62))
                        path.addLine(to: CGPoint(x: geo.size.width, y: geo.size.height * 0.18))
                        path.addLine(to: CGPoint(x: geo.size.width, y: geo.size.height * 0.26))
                        path.addLine(to: CGPoint(x: 0, y: geo.size.height * 0.70))
                        path.closeSubpath()
                    }
                    .fill(accent.opacity(0.92))
                    Path { path in
                        path.move(to: CGPoint(x: geo.size.width * 0.08, y: geo.size.height * 0.66))
                        path.addLine(to: CGPoint(x: geo.size.width * 0.92, y: geo.size.height * 0.22))
                    }
                    .stroke(.white.opacity(0.35), lineWidth: max(0.6, geo.size.width * 0.012))
                }
            }
            .frame(width: width, height: height)
        }
    }

    @ViewBuilder
    private func labelTypography(width: CGFloat, height: CGFloat) -> some View {
        let titleSize = max(7, width * 0.16)
        let subSize = max(5, width * 0.09)
        ZStack(alignment: .bottomLeading) {
            VStack(spacing: height * 0.02) {
                Spacer(minLength: height * 0.22)
                switch appearance.textAlign {
                case .center:
                    Text(labelTitle)
                        .font(.system(size: titleSize, weight: .heavy, design: .default))
                        .foregroundStyle(ink)
                        .minimumScaleFactor(0.5)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: width * 0.88)
                case .left:
                    Text(labelTitle)
                        .font(.system(size: titleSize, weight: .heavy, design: .default))
                        .foregroundStyle(ink)
                        .minimumScaleFactor(0.5)
                        .lineLimit(2)
                        .frame(maxWidth: width * 0.88, alignment: .leading)
                case .vertical:
                    Text(String(labelTitle.prefix(12)))
                        .font(.system(size: titleSize * 0.82, weight: .heavy, design: .default))
                        .foregroundStyle(ink)
                        .rotationEffect(.degrees(-90))
                        .frame(width: height * 0.5, height: width * 0.7)
                }
                if !appearance.subtext.isEmpty {
                    Text(appearance.subtext)
                        .font(.system(size: subSize, weight: .semibold))
                        .foregroundStyle(ink.opacity(0.72))
                }
                Spacer(minLength: height * 0.08)
            }
            .frame(width: width, height: height)
            Text("DX")
                .font(.system(size: subSize * 0.95, weight: .bold))
                .foregroundStyle(ink.opacity(0.55))
                .rotationEffect(.degrees(-90))
                .padding(.leading, width * 0.06)
                .padding(.bottom, height * 0.12)
        }
        .frame(width: width, height: height, alignment: .bottomLeading)
    }

#if canImport(UIKit)
    private var customCoverImage: UIImage? {
        guard let name = appearance.customImageFileName,
              let directory = coverDirectory,
              name == URL(fileURLWithPath: name).lastPathComponent,
              let data = try? Data(contentsOf: directory.appendingPathComponent(name)) else { return nil }
        return UIImage(data: data)
    }
#endif
}

private func cartridgePaperIsDark(_ hex: String) -> Bool {
    var body = hex.trimmingCharacters(in: .whitespacesAndNewlines)
    if body.hasPrefix("#") { body.removeFirst() }
    let value = UInt32(body, radix: 16) ?? 0x808080
    let r = Double((value >> 16) & 0xFF) / 255
    let g = Double((value >> 8) & 0xFF) / 255
    let b = Double(value & 0xFF) / 255
    let luma = r * 0.299 + g * 0.587 + b * 0.114
    return luma < 0.38 || body.uppercased() == "262523"
}

private func cartridgeColor(_ hex: String) -> Color {
    var body = hex.trimmingCharacters(in: .whitespacesAndNewlines)
    if body.hasPrefix("#") { body.removeFirst() }
    let value = UInt32(body, radix: 16) ?? 0x808080
    return Color(hex: value)
}

private enum CameraArtworkStyle {
    case arriRig, fujiRF, leicaM, hasselblad, olympus, lumix, oliveRF

    static func forEntry(_ entry: LUTEntry) -> Self {
        if entry.isImported { return .oliveRF }
        switch entry.id {
        case "arri-classic-709": return .arriRig
        case "fuji-classic-neg": return .fujiRF
        case "leica-classic": return .leicaM
        case "hasselblad-standard": return .hasselblad
        case "olympus-om": return .olympus
        case "lumix-standard": return .lumix
        default: return .oliveRF
        }
    }

    var finishColor: Color {
        switch self {
        case .arriRig: return Color(hex: 0x252724)
        case .fujiRF: return Color(hex: 0xB8B9B2)
        case .leicaM: return Color(hex: 0x1D1E1C)
        case .hasselblad: return Color(hex: 0x3D4037)
        case .olympus: return Color(hex: 0x3A3E36)
        case .lumix: return Color(hex: 0x3A3E36)
        case .oliveRF: return Color(hex: 0x4F5644)
        }
    }
}

private struct CartridgePalette {
    let labelBg: Color
    let accent: Color
    let trim: Color?
    let motif: CartridgeMotif
    let labelTitle: String
    let subtitle: String?

    static func forEntry(_ entry: LUTEntry) -> Self {
        if !entry.isImported {
            switch entry.id {
            case "fuji-astia":
                return Self(labelBg: Color(hex: 0xE6DDD0), accent: Color(hex: 0xD8A2AD), trim: Color(hex: 0xC6A45B),
                            motif: .sakura, labelTitle: "ASTIA", subtitle: "100F")
            case "fuji-classic-chrome":
                return Self(labelBg: Color(hex: 0x3D5266), accent: Color(hex: 0xD8DCE2), trim: Color(hex: 0x8E939C),
                            motif: .band, labelTitle: "CLASSIC", subtitle: "CHROME")
            case "fuji-classic-neg":
                return Self(labelBg: Color(hex: 0x275947), accent: Color(hex: 0xEAE4D2), trim: Color(hex: 0xB83B33),
                            motif: .skyline, labelTitle: "CLASSIC", subtitle: "NEG.")
            case "fuji-eterna":
                return Self(labelBg: Color(hex: 0x3A2C23), accent: Color(hex: 0xB89B5E), trim: Color(hex: 0x8A6D3B),
                            motif: .ribbon, labelTitle: "ETERNA", subtitle: "250D")
            case "fuji-pro-neg-std":
                return Self(labelBg: Color(hex: 0xD6A15C), accent: Color(hex: 0x1A1A1A), trim: Color(hex: 0xF2E8D4),
                            motif: .band, labelTitle: "PRO Neg", subtitle: "Std")
            case "fuji-velvia":
                return Self(labelBg: Color(hex: 0x8E2454), accent: Color(hex: 0xE8F0EA), trim: Color(hex: 0x1F4A32),
                            motif: .skyline, labelTitle: "VELVIA", subtitle: "100F")
            case "kodak-portra-400":
                return Self(labelBg: Color(hex: 0xE8DED0), accent: Color(hex: 0x5C4030), trim: Color(hex: 0xC4A882),
                            motif: .ribbon, labelTitle: "PORTRA", subtitle: "400")
            case "kodak-portra-160":
                return Self(labelBg: Color(hex: 0xEDE6DA), accent: Color(hex: 0x4A3828), trim: Color(hex: 0xBFA888),
                            motif: .ribbon, labelTitle: "PORTRA", subtitle: "160")
            case "kodak-gold-200":
                return Self(labelBg: Color(hex: 0xD9B84A), accent: Color(hex: 0x2D2418), trim: Color(hex: 0xF2E4B8),
                            motif: .band, labelTitle: "GOLD", subtitle: "200")
            case "kodak-ektar-100":
                return Self(labelBg: Color(hex: 0xC6283A), accent: Color(hex: 0xF5E6D8), trim: Color(hex: 0x1C1C1C),
                            motif: .band, labelTitle: "EKTAR", subtitle: "100")
            case "kodachrome-64":
                return Self(labelBg: Color(hex: 0xB83232), accent: Color(hex: 0xF0E6C8), trim: Color(hex: 0x1A3A5C),
                            motif: .band, labelTitle: "KODA-", subtitle: "CHROME")
            case "kodak-trix-400":
                return Self(labelBg: Color(hex: 0x2A2A2A), accent: Color(hex: 0xE8E8E8), trim: Color(hex: 0x6A6A6A),
                            motif: .band, labelTitle: "TRI-X", subtitle: "400")
            default:
                break
            }
        }
        let hash = stableHash(entry.id)
        let palettes: [(Color, Color, Color?, CartridgeMotif)] = [
            (Color(hex: 0x1C2A44), Color(hex: 0xC6A45B), nil, .skyline),
            (Color(hex: 0xE6DDD0), Color(hex: 0xD8A2AD), Color(hex: 0xC6A45B), .sakura),
            (Color(hex: 0xEAE6DC), Color(hex: 0x9E3D52), nil, .ribbon),
            (Color(hex: 0x3D5266), Color(hex: 0xB8BAB4), nil, .band),
            (Color(hex: 0x275947), Color(hex: 0xEAE4D2), nil, .band),
            (Color(hex: 0x3A2C23), Color(hex: 0xB89B5E), nil, .band),
            (Color(hex: 0xD6A15C), Color(hex: 0x3B2D20), nil, .band),
            (Color(hex: 0x2F664A), Color(hex: 0xC98F3A), nil, .band),
        ]
        let item = palettes[Int(hash % UInt32(palettes.count))]
        let title = String(entry.name.prefix(10)).uppercased()
        return Self(labelBg: item.0, accent: item.1, trim: item.2, motif: item.3, labelTitle: title, subtitle: nil)
    }
}

private enum CartridgeMotif { case skyline, sakura, ribbon, band }

private func stableHash(_ value: String) -> UInt32 {
    var hash: UInt32 = 2166136261
    for byte in value.utf8 {
        hash ^= UInt32(byte)
        hash = hash &* 16777619
    }
    return hash
}