import SwiftUI

struct CameraBodyArtworkView: View {
    let entry: LUTEntry
    var isSelected: Bool = false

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
        .frame(width: 72, height: 56)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var artwork: some View {
        switch style {
        case .arriRig: arriRigBody
        case .fujiRF: fujiRFBody
        case .leicaM: leicaMBody
        case .hasselblad: hasselbladBody
        case .olympus: olympusBody
        case .lumix, .oliveRF: compactRFBody
        }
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
        .frame(width: 58, height: 64)
        .accessibilityHidden(true)
    }

    private func cartridgeBody(palette: CartridgePalette) -> some View {
        ZStack {
            Path { path in
                path.move(to: CGPoint(x: 35, y: 27))
                path.addLine(to: CGPoint(x: 49, y: 27))
                path.addLine(to: CGPoint(x: 49, y: 48))
                path.addLine(to: CGPoint(x: 40, y: 48))
                path.addLine(to: CGPoint(x: 35, y: 43.5))
                path.closeSubpath()
            }
            .fill(Color(hex: 0x7D4E23).opacity(0.52))
            Ellipse().fill(Color(hex: 0x686B62)).frame(width: 9, height: 4.4).offset(x: -4, y: -22)
            Rectangle().fill(Color(hex: 0x4A4D45)).frame(width: 9, height: 4).offset(x: -4, y: -19)
            Ellipse().fill(Color(hex: 0x2A2D26)).frame(width: 25, height: 6.4).offset(x: -4, y: -16)
            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                .fill(Color(hex: 0x191B18))
                .frame(width: 24, height: 39)
                .offset(x: -4, y: 4)
            RoundedRectangle(cornerRadius: 1, style: .continuous)
                .fill(palette.labelBg)
                .frame(width: 22, height: 25.5)
                .offset(x: -4, y: 2)
            motifView(palette: palette).offset(x: -4, y: 2)
            Capsule().fill(Color(hex: 0x242428)).frame(width: 25, height: 4).offset(x: -4, y: 24)
        }
        .frame(width: 54, height: 58)
        .overlay {
            Ellipse()
                .fill(.black.opacity(0.72))
                .frame(width: 56, height: 4)
                .blur(radius: 2)
                .offset(y: 30)
        }
    }

    @ViewBuilder
    private func motifView(palette: CartridgePalette) -> some View {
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

    static func forEntry(_ entry: LUTEntry) -> Self {
        let hash = stableHash(entry.id)
        let palettes: [(UInt32, Color, Color, Color?, CartridgeMotif)] = [
            (0, Color(hex: 0x1C2A44), Color(hex: 0xC6A45B), nil, .skyline),
            (1, Color(hex: 0xE6DDD0), Color(hex: 0xD8A2AD), Color(hex: 0xC6A45B), .sakura),
            (2, Color(hex: 0xEAE6DC), Color(hex: 0x9E3D52), nil, .ribbon),
            (3, Color(hex: 0x3D5266), Color(hex: 0xB8BAB4), nil, .band),
            (4, Color(hex: 0x275947), Color(hex: 0xEAE4D2), nil, .band),
            (5, Color(hex: 0x3A2C23), Color(hex: 0xB89B5E), nil, .band),
            (6, Color(hex: 0xD6A15C), Color(hex: 0x3B2D20), nil, .band),
            (7, Color(hex: 0x2F664A), Color(hex: 0xC98F3A), nil, .band),
        ]
        let index = Int(hash % UInt32(palettes.count))
        let item = palettes[index]
        if entry.isImported {
            return Self(labelBg: item.1, accent: item.2, trim: item.3, motif: item.4)
        }
        return Self(labelBg: item.1, accent: item.2, trim: item.3, motif: item.4)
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