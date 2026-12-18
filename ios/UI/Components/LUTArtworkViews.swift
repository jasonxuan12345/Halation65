import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

#if canImport(UIKit)
private enum LUTIconAssets {
    static func cameraName(for entry: LUTEntry) -> String? {
        entry.isImported ? nil : "camera-\(entry.id)"
    }

    static func filmName(for entry: LUTEntry) -> String? {
        entry.isImported ? nil : "film-\(entry.id)"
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
    let entry: LUTEntry
    var isSelected: Bool = false
    var size: CGSize = CGSize(width: 64, height: 56)

    private static let bodyTone = Color(hex: 0x1C1E1A)
  private static let stroke = Color(hex: 0x48484E)

    var body: some View {
        ZStack {
            artwork
                .scaleEffect(isSelected ? 1.04 : 1)
                .animation(CameraUITheme.drawerAnimation, value: isSelected)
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
    let entry: LUTEntry
    var isSelected: Bool = false
    var size: CGSize = CGSize(width: 62, height: 64)

    var body: some View {
        let palette = CartridgePalette.forEntry(entry)
        ZStack(alignment: .topTrailing) {
            cartridgeBody(palette: palette)
                .scaleEffect(isSelected ? 1.04 : 1)
                .animation(CameraUITheme.drawerAnimation, value: isSelected)
            if entry.isImported {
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
    private func cartridgeBody(palette: CartridgePalette) -> some View {
        Group {
#if canImport(UIKit)
            if let name = LUTIconAssets.filmName(for: entry),
               let uiImage = LUTIconAssets.image(named: name) {
                Image(uiImage: uiImage)
                    .resizable()
                    .scaledToFit()
                    .frame(width: size.width * 0.92, height: size.height * 0.92)
            } else {
                Skeuomorphic135CartridgeView(palette: palette, size: size)
            }
#else
            Skeuomorphic135CartridgeView(palette: palette, size: size)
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

/// 135 暗盒拟物自绘（viewBox 116×144，随 `size` 等比缩放）
private struct Skeuomorphic135CartridgeView: View {
    let palette: CartridgePalette
    let size: CGSize

    private var unit: CGFloat { size.width / 116 }

    var body: some View {
        ZStack {
            cartridgeCanvas
            labelStack
                .offset(x: -10 * unit, y: 4 * unit)
        }
        .frame(width: size.width, height: size.height)
    }

    private var labelStack: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 1.2 * unit, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            palette.labelBg.opacity(0.98),
                            palette.labelBg,
                            palette.labelBg.opacity(0.82),
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .overlay {
                    LinearGradient(
                        colors: [.white.opacity(0.14), .clear, .black.opacity(0.16)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 1.2 * unit, style: .continuous))
                }
                .frame(width: 30 * unit, height: 58 * unit)
            CartridgeMotifLayer(palette: palette)
                .scaleEffect(unit)
                .frame(width: 22 * unit, height: 18 * unit)
                .offset(y: -4 * unit)
            VStack(spacing: 0.5 * unit) {
                Text(palette.labelTitle)
                    .font(.system(size: 6.2 * unit, weight: .heavy))
                    .foregroundStyle(palette.accent)
                    .minimumScaleFactor(0.55)
                    .lineLimit(1)
                if let subtitle = palette.subtitle {
                    Text(subtitle)
                        .font(.system(size: 5 * unit, weight: .semibold, design: .serif))
                        .foregroundStyle(palette.accent.opacity(0.9))
                        .minimumScaleFactor(0.55)
                        .lineLimit(1)
                }
            }
            .frame(width: 28 * unit)
            .offset(y: 12 * unit)
        }
    }

    private var cartridgeCanvas: some View {
        Canvas { context, _ in
            let u = unit
            func fill(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ color: Color, radius: CGFloat = 0) {
                let rect = CGRect(x: x * u, y: y * u, width: w * u, height: h * u)
                if radius > 0 {
                    context.fill(Path(roundedRect: rect, cornerRadius: radius * u), with: .color(color))
                } else {
                    context.fill(Path(rect), with: .color(color))
                }
            }
            func stroke(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ color: Color, width: CGFloat) {
                let rect = CGRect(x: x * u, y: y * u, width: w * u, height: h * u)
                context.stroke(Path(rect), with: .color(color), lineWidth: width * u)
            }
            func ellipse(_ cx: CGFloat, _ cy: CGFloat, _ rx: CGFloat, _ ry: CGFloat, _ color: Color) {
                let rect = CGRect(x: (cx - rx) * u, y: (cy - ry) * u, width: rx * 2 * u, height: ry * 2 * u)
                context.fill(Path(ellipseIn: rect), with: .color(color))
            }

            // 琥珀半透明片头（向右微弯）
            var tongue = Path()
            tongue.move(to: CGPoint(x: 54 * u, y: 74 * u))
            tongue.addQuadCurve(to: CGPoint(x: 104 * u, y: 78 * u), control: CGPoint(x: 82 * u, y: 68 * u))
            tongue.addLine(to: CGPoint(x: 104 * u, y: 92 * u))
            tongue.addQuadCurve(to: CGPoint(x: 54 * u, y: 96 * u), control: CGPoint(x: 82 * u, y: 102 * u))
            tongue.closeSubpath()
            context.fill(tongue, with: .color(Color(hex: 0xA86424).opacity(0.48)))
            context.stroke(tongue, with: .color(Color(hex: 0xE8C07A).opacity(0.65)), lineWidth: 0.55 * u)
            for row in 0..<2 {
                let baseY: CGFloat = row == 0 ? 79 : 89
                for col in 0..<5 {
                    let hx = 62 + CGFloat(col) * 8.2
                    let hole = CGRect(x: hx * u, y: baseY * u, width: 4.6 * u, height: 3.2 * u)
                    context.fill(Path(roundedRect: hole, cornerRadius: 0.5 * u), with: .color(Color(hex: 0x2A1C0E).opacity(0.55)))
                    context.stroke(Path(roundedRect: hole, cornerRadius: 0.5 * u), with: .color(.white.opacity(0.22)), lineWidth: 0.25 * u)
                }
            }

            // 底部金属卷边
            ellipse(38, 128, 17, 3.2, Color(hex: 0x1C1E1A))
            fill(21, 124, 34, 3.2, Color(hex: 0x3A3D36), radius: 1)

            // 柱体金属壳
            fill(21, 32, 34, 92, Color(hex: 0x2E312C), radius: 2)
            let shellRect = CGRect(x: 21 * u, y: 32 * u, width: 34 * u, height: 92 * u)
            context.fill(
                Path(roundedRect: shellRect, cornerRadius: 2 * u),
                with: .linearGradient(
                    Gradient(colors: [Color(hex: 0x5C6058), Color(hex: 0x2A2D28), Color(hex: 0x1E201C)]),
                    startPoint: CGPoint(x: 22 * u, y: 34 * u),
                    endPoint: CGPoint(x: 54 * u, y: 120 * u)
                )
            )
            stroke(22, 34, 32, 88, Color(hex: 0x9A9E94).opacity(0.35), width: 0.6)

            // 顶部卷边金属顶盖
            ellipse(38, 30, 18, 4.2, Color(hex: 0x121311))
            fill(23, 30, 30, 2.4, Color(hex: 0x484B44))
            ellipse(38, 28.5, 17.5, 3.6, Color(hex: 0x6A6E66))
            ellipse(38, 27, 12, 2.2, Color.white.opacity(0.12))

            // 黑色卷轴凸起（12° 俯视）
            ellipse(38, 18, 11, 4.8, Color(hex: 0x080808))
            ellipse(38, 16.2, 10, 3.6, Color(hex: 0x2A2A2A))
            ellipse(38, 15, 7, 2.2, Color.white.opacity(0.18))
            fill(32, 19, 12, 9, Color(hex: 0x141414), radius: 1)
        }
        .frame(width: size.width, height: size.height)
    }
}

private struct CartridgeMotifLayer: View {
    let palette: CartridgePalette

    var body: some View {
        switch palette.motif {
        case .skyline:
            VStack(spacing: 2) {
                Rectangle().fill(palette.accent).frame(width: 22, height: 0.9)
                HStack(alignment: .bottom, spacing: 2) {
                    Rectangle().fill(palette.accent.opacity(0.85)).frame(width: 3, height: 8)
                    Rectangle().fill(palette.accent.opacity(0.85)).frame(width: 3, height: 12)
                    Rectangle().fill(palette.accent.opacity(0.85)).frame(width: 3, height: 6)
                    Rectangle().fill(palette.accent.opacity(0.85)).frame(width: 3, height: 10)
                }
                Rectangle().fill(palette.accent).frame(width: 22, height: 0.7)
            }
            .frame(width: 22, height: 18)
        case .sakura:
            VStack(spacing: 3) {
                Rectangle().fill((palette.trim ?? Color(hex: 0xC6A45B))).frame(width: 22, height: 0.9)
                HStack(spacing: 4) {
                    Circle().fill(palette.accent).frame(width: 4.4, height: 4.4)
                    Circle().fill(palette.accent.opacity(0.85)).frame(width: 3.2, height: 3.2)
                    Circle().fill(palette.accent.opacity(0.75)).frame(width: 2.6, height: 2.6)
                }
                Rectangle().fill((palette.trim ?? Color(hex: 0xC6A45B))).frame(width: 22, height: 0.7)
            }
        case .ribbon:
            VStack(spacing: 4) {
                Rectangle().fill(palette.accent).frame(width: 22, height: 8)
                Rectangle().fill(palette.accent.opacity(0.5)).frame(width: 22, height: 2)
            }
        case .band:
            VStack(spacing: 7) {
                Rectangle().fill(palette.accent.opacity(0.92)).frame(width: 22, height: 6)
                Rectangle().fill(palette.accent.opacity(0.55)).frame(width: 22, height: 1.5)
            }
        }
    }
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