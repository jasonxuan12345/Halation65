import Foundation

enum CameraPanel: String, CaseIterable, Identifiable {
    case adjustments, recipes, exposure, settings
    var id: String { rawValue }
}

enum CameraNavigationRoute: String, Hashable, Identifiable {
    case settings
    var id: String { rawValue }
}

enum CameraFullScreenDestination: String, Identifiable {
    case gallery
    var id: String { rawValue }
}

enum AdjustmentTab: String, CaseIterable, Identifiable {
    case color = "色彩", texture = "质感"
    case optical = "镜片", whiteBalance = "白平衡"
    var id: String { rawValue }
}

enum OpticalLensProfile: String, Codable, CaseIterable, Identifiable, Sendable {
    case none = ""
    case noct50 = "lens-noct-50"
    case classic35 = "lens-classic-35"
    case anamorphic40 = "lens-anamorphic-40"
    case helios58 = "lens-helios-58"

    var id: String { rawValue.isEmpty ? LUTEntry.noneID : rawValue }

    var displayName: String {
        switch self {
        case .none: "原生"
        case .noct50: "Noct 50"
        case .classic35: "Classic 35"
        case .anamorphic40: "Anamorphic 40"
        case .helios58: "Helios 58"
        }
    }

    var focalBadge: String {
        switch self {
        case .none: ""
        case .noct50: "f/0.95"
        case .classic35: "f/2.0"
        case .anamorphic40: "T2.0"
        case .helios58: "f/2.0"
        }
    }

    var minFStop: Double {
        switch self {
        case .none: 0
        case .noct50: 0.95
        case .classic35, .anamorphic40, .helios58: 2.0
        }
    }

    var maxFStop: Double {
        switch self {
        case .none: 0
        case .noct50: 4.0
        case .classic35, .anamorphic40, .helios58: 8.0
        }
    }

    var subtitle: String {
        switch self {
        case .none: "机身原生光学，不叠加镜头性格"
        case .noct50: "大口径夜神 · 球面辉光与奶油焦外"
        case .classic35: "人文标头 · 微反差与轻微旋焦"
        case .anamorphic40: "变形宽银幕 · 椭圆焦外与水平拉丝"
        case .helios58: "八羽怪 · 旋焦与暖金镀膜"
        }
    }

    func apertureFStop(for strength: Double) -> Double {
        guard self != .none else { return 2 }
        let t = GradeSettings.clamp(strength, to: 0...1, fallback: 0)
        return maxFStop + (minFStop - maxFStop) * t
    }

    func formattedAperture(for strength: Double) -> String {
        guard self != .none else { return "—" }
        let value = apertureFStop(for: strength)
        let prefix = self == .anamorphic40 ? "T" : "f/"
        if abs(value - value.rounded()) < 0.05 {
            return "\(prefix)\(Int(value.rounded()))"
        }
        return String(format: "\(prefix)%.2f", value)
    }

    static func resolved(_ id: String) -> OpticalLensProfile {
        OpticalLensProfile(rawValue: id) ?? .none
    }
}

enum DiffusionFilterType: String, Codable, CaseIterable, Identifiable, Sendable {
    case off, blackMist, whiteMist, pearlescent
    var id: String { rawValue }
}

enum DiffusionFilterGrade: String, Codable, CaseIterable, Identifiable, Sendable {
    case eighth, quarter, half, full
    var id: String { rawValue }

    var perceptualStrength: Double {
        switch self {
        case .eighth: 0.18
        case .quarter: 0.35
        case .half: 0.62
        case .full: 1.00
        }
    }
}

enum ExposureTab: String, CaseIterable, Identifiable {
    case shutter = "快门", iso = "ISO", whiteBalance = "白平衡"
    var id: String { rawValue }
}

enum LUTSlot: String, Codable, CaseIterable, Identifiable, Sendable {
    case base, look
    var id: String { rawValue }
    var title: String { self == .base ? "底色（还原）" : "风格（叠加）" }
    var shortTag: String { self == .base ? "底色" : "风格" }
    var subtitle: String { self == .base ? "还原 Log 灰片或定整体基调" : "叠在底色上的氛围色调，可调浓淡" }
}

struct GradeSettings: Codable, Equatable, Sendable {
    // No Base/Look selects the natural SDR reference look in live transport.
    // Mathematical neutralRec709 is reserved for comparison/diagnostics.
    var baseID = LUTEntry.noneID
    var lookID = LUTEntry.noneID
    var baseStrength = 0.0
    var lookStrength = 0.0
    var deSharpen = 0.0
    var microContrast = 0.0
    var vignette = 0.0
    var halation = 0.0
    var mist = 0.0
    var grain = 0.0
    var temperature = 5500.0
    var tint = 0.0
    var autoWhiteBalance = true
    var diffusionType = DiffusionFilterType.off
    var diffusionGrade = DiffusionFilterGrade.quarter
    var legacyMistOverride: Double? = nil
    var gndEV = 0.0
    var gndCenterX = 0.5
    var gndCenterY = 0.33
    var gndAngleDeg = 0.0
    var gndWidth = 0.35
    var gndFlipped = false
    var lensID = ""
    var lensStrength = 0.78

    var resolvedDiffusionStrength: Double {
        if let legacyMistOverride { return legacyMistOverride }
        if diffusionType == .off { return 0 }
        return diffusionGrade.perceptualStrength
    }

    var sanitized: Self {
        var result = self
        for path in [\Self.baseStrength, \.lookStrength, \.deSharpen, \.microContrast,
                     \.vignette, \.halation, \.mist, \.grain] {
            result[keyPath: path] = Self.clamp(result[keyPath: path], to: 0...1, fallback: 0)
        }
        result.temperature = Self.clamp(temperature, to: 2000...10000, fallback: 5500)
        result.tint = Self.clamp(tint, to: -100...100, fallback: 0)
        if result.baseID == "fuji-classic-neg" { result.baseID = "fuji-standard" }
        if let override = result.legacyMistOverride {
            result.legacyMistOverride = Self.clamp(override, to: 0...1, fallback: 0)
        }
        result.gndEV = Self.snapGNDEV(gndEV)
        result.gndCenterX = Self.clamp(gndCenterX, to: 0...1, fallback: 0.5)
        result.gndCenterY = Self.clamp(gndCenterY, to: 0...1, fallback: 0.33)
        result.gndAngleDeg = Self.clamp(gndAngleDeg, to: -180...180, fallback: 0)
        result.gndWidth = Self.clamp(gndWidth, to: 0.02...1.0, fallback: 0.35)
        result.lensStrength = Self.clamp(lensStrength, to: 0...1, fallback: 0.78)
        return result
    }

    func clamped() -> Self { sanitized }

    static func snapGNDEV(_ value: Double) -> Double {
        let clamped = clamp(value, to: 0...3, fallback: 0)
        return [0.0, 1.0, 2.0, 3.0].min(by: { abs($0 - clamped) < abs($1 - clamped) }) ?? 0
    }

    static func clamp(_ value: Double, to range: ClosedRange<Double>, fallback: Double) -> Double {
        value.isFinite ? min(range.upperBound, max(range.lowerBound, value)) : fallback
    }
}

extension GradeSettings {
    enum CodingKeys: String, CodingKey {
        case baseID, lookID, baseStrength, lookStrength, deSharpen, microContrast
        case vignette, halation, mist, grain, temperature, tint, autoWhiteBalance
        case diffusionType, diffusionGrade, legacyMistOverride
        case gndEV, gndCenterX, gndCenterY, gndAngleDeg, gndWidth, gndFlipped
        case lensID, lensStrength
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        baseID = try container.decode(String.self, forKey: .baseID)
        lookID = try container.decode(String.self, forKey: .lookID)
        baseStrength = try container.decode(Double.self, forKey: .baseStrength)
        lookStrength = try container.decode(Double.self, forKey: .lookStrength)
        deSharpen = try container.decode(Double.self, forKey: .deSharpen)
        microContrast = try container.decode(Double.self, forKey: .microContrast)
        vignette = try container.decode(Double.self, forKey: .vignette)
        halation = try container.decode(Double.self, forKey: .halation)
        mist = try container.decodeIfPresent(Double.self, forKey: .mist) ?? 0.0
        grain = try container.decode(Double.self, forKey: .grain)
        temperature = try container.decode(Double.self, forKey: .temperature)
        tint = try container.decode(Double.self, forKey: .tint)
        autoWhiteBalance = try container.decode(Bool.self, forKey: .autoWhiteBalance)
        let decodedType = try container.decodeIfPresent(DiffusionFilterType.self, forKey: .diffusionType)
        diffusionGrade = try container.decodeIfPresent(DiffusionFilterGrade.self, forKey: .diffusionGrade) ?? .quarter
        gndEV = try container.decodeIfPresent(Double.self, forKey: .gndEV) ?? 0
        gndCenterX = try container.decodeIfPresent(Double.self, forKey: .gndCenterX) ?? 0.5
        gndCenterY = try container.decodeIfPresent(Double.self, forKey: .gndCenterY) ?? 0.33
        gndAngleDeg = try container.decodeIfPresent(Double.self, forKey: .gndAngleDeg) ?? 0
        gndWidth = try container.decodeIfPresent(Double.self, forKey: .gndWidth) ?? 0.35
        gndFlipped = try container.decodeIfPresent(Bool.self, forKey: .gndFlipped) ?? false
        lensID = try container.decodeIfPresent(String.self, forKey: .lensID) ?? ""
        lensStrength = try container.decodeIfPresent(Double.self, forKey: .lensStrength) ?? 0.78
        if decodedType == nil, mist > 1e-4 {
            diffusionType = .blackMist
            legacyMistOverride = mist
        } else {
            diffusionType = decodedType ?? .off
            legacyMistOverride = try container.decodeIfPresent(Double.self, forKey: .legacyMistOverride)
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(baseID, forKey: .baseID)
        try container.encode(lookID, forKey: .lookID)
        try container.encode(baseStrength, forKey: .baseStrength)
        try container.encode(lookStrength, forKey: .lookStrength)
        try container.encode(deSharpen, forKey: .deSharpen)
        try container.encode(microContrast, forKey: .microContrast)
        try container.encode(vignette, forKey: .vignette)
        try container.encode(halation, forKey: .halation)
        try container.encode(mist, forKey: .mist)
        try container.encode(grain, forKey: .grain)
        try container.encode(temperature, forKey: .temperature)
        try container.encode(tint, forKey: .tint)
        try container.encode(autoWhiteBalance, forKey: .autoWhiteBalance)
        try container.encode(diffusionType, forKey: .diffusionType)
        try container.encode(diffusionGrade, forKey: .diffusionGrade)
        try container.encodeIfPresent(legacyMistOverride, forKey: .legacyMistOverride)
        try container.encode(gndEV, forKey: .gndEV)
        try container.encode(gndCenterX, forKey: .gndCenterX)
        try container.encode(gndCenterY, forKey: .gndCenterY)
        try container.encode(gndAngleDeg, forKey: .gndAngleDeg)
        try container.encode(gndWidth, forKey: .gndWidth)
        try container.encode(gndFlipped, forKey: .gndFlipped)
        try container.encode(lensID, forKey: .lensID)
        try container.encode(lensStrength, forKey: .lensStrength)
    }
}

struct ExposureSettings: Codable, Equatable, Sendable {
    static let shutters = [24, 48, 50, 60, 96, 100, 120, 240, 480]
    var shutter = 48
    var iso = 100.0
    var bias = 0.0
    var autoShutter = true
    var autoISO = true
    var locked = false

    var sanitized: Self {
        var result = self
        if !Self.shutters.contains(shutter) { result.shutter = 48 }
        result.iso = GradeSettings.clamp(iso, to: 50...6400, fallback: 100)
        result.bias = GradeSettings.clamp(bias, to: -3...3, fallback: 0)
        return result
    }
}

enum VideoCodec: String, Codable, CaseIterable, Identifiable, Sendable {
    case hevc10 = "HEVC · 10-bit", hevc8 = "HEVC · 8-bit", proRes = "ProRes 422 LT"
    var id: String { rawValue }
}

enum CaptureColor: String, Codable, CaseIterable, Identifiable, Sendable {
    case appleLog = "Apple Log", hlg = "HLG", standard = "标准 SDR"
    var id: String { rawValue }
}

enum VideoQualityPreset: String, CaseIterable, Identifiable, Sendable {
    case standard = "标准", appleLog = "Apple Log"
    var id: String { rawValue }

    var captureColor: CaptureColor {
        switch self {
        case .standard: return .hlg
        case .appleLog: return .appleLog
        }
    }

    var codec: VideoCodec { .hevc10 }

    static func from(captureColor: CaptureColor, codec: VideoCodec) -> Self {
        _ = codec
        switch captureColor {
        case .hlg, .standard: return .standard
        case .appleLog: return .appleLog
        }
    }
}

enum ViewfinderAspect: String, Codable, CaseIterable, Identifiable, Sendable {
    case full = "完整画幅", xpan = "XPAN · 2.39:1"
    var id: String { rawValue }
}

enum CaptureMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case video = "视频", photo = "照片"
    var id: String { rawValue }
}

enum AppIconStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case skeuomorphic = "拟物", flat = "扁平"
    var id: String { rawValue }
    var alternateIconName: String? { self == .skeuomorphic ? "AppIconSkeuomorphic" : nil }
}

enum AWBWarmMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case standard = "AWB", warm = "AWBw", cool = "AWBc"
    var id: String { rawValue }
}

enum VideoStabilizationModeOption: String, Codable, CaseIterable, Identifiable, Sendable {
    case off = "关"
    case standard = "标准"
    case active = "超级防抖"
    var id: String { rawValue }
}

struct CameraPreferences: Codable, Equatable, Sendable {
    var resolution = "1080p"
    var frameRate = 60
    var codec = VideoCodec.hevc10
    var captureColor = CaptureColor.hlg
    var aspect = ViewfinderAspect.full
    var grid = false
    var histogram = false
    var zebra = false
    var focusPeaking = false
    var haptics = true
    var microphone = "内置立体声"
    var mainsFrequency = 50
    var tripodDimming = true
    var livePhoto = false
    var appIcon = AppIconStyle.flat
    var frontCameraMirror = false
    var cinemaAWB = true
    var facePriorityAE = true
    var awbWarmMode = AWBWarmMode.standard
    var stabilizationMode = VideoStabilizationModeOption.standard
    var exposureOverlay = false

    enum CodingKeys: String, CodingKey {
        case resolution, frameRate, codec, captureColor, aspect, grid, histogram, zebra
        case focusPeaking, haptics, microphone, mainsFrequency, tripodDimming, livePhoto, appIcon
        case frontCameraMirror, cinemaAWB, facePriorityAE, awbWarmMode, stabilizationMode, exposureOverlay
    }

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        resolution = try container.decodeIfPresent(String.self, forKey: .resolution) ?? "1080p"
        frameRate = try container.decodeIfPresent(Int.self, forKey: .frameRate) ?? 60
        codec = try container.decodeIfPresent(VideoCodec.self, forKey: .codec) ?? .hevc10
        captureColor = try container.decodeIfPresent(CaptureColor.self, forKey: .captureColor) ?? .hlg
        aspect = try container.decodeIfPresent(ViewfinderAspect.self, forKey: .aspect) ?? .full
        grid = try container.decodeIfPresent(Bool.self, forKey: .grid) ?? false
        histogram = try container.decodeIfPresent(Bool.self, forKey: .histogram) ?? false
        zebra = try container.decodeIfPresent(Bool.self, forKey: .zebra) ?? false
        focusPeaking = try container.decodeIfPresent(Bool.self, forKey: .focusPeaking) ?? false
        haptics = try container.decodeIfPresent(Bool.self, forKey: .haptics) ?? true
        microphone = try container.decodeIfPresent(String.self, forKey: .microphone) ?? "内置立体声"
        mainsFrequency = try container.decodeIfPresent(Int.self, forKey: .mainsFrequency) ?? 50
        tripodDimming = try container.decodeIfPresent(Bool.self, forKey: .tripodDimming) ?? true
        livePhoto = try container.decodeIfPresent(Bool.self, forKey: .livePhoto) ?? false
        appIcon = try container.decodeIfPresent(AppIconStyle.self, forKey: .appIcon) ?? .flat
        frontCameraMirror = try container.decodeIfPresent(Bool.self, forKey: .frontCameraMirror) ?? false
        cinemaAWB = try container.decodeIfPresent(Bool.self, forKey: .cinemaAWB) ?? true
        facePriorityAE = try container.decodeIfPresent(Bool.self, forKey: .facePriorityAE) ?? true
        awbWarmMode = try container.decodeIfPresent(AWBWarmMode.self, forKey: .awbWarmMode) ?? .standard
        stabilizationMode = try container.decodeIfPresent(VideoStabilizationModeOption.self, forKey: .stabilizationMode) ?? .standard
        exposureOverlay = try container.decodeIfPresent(Bool.self, forKey: .exposureOverlay) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(resolution, forKey: .resolution)
        try container.encode(frameRate, forKey: .frameRate)
        try container.encode(codec, forKey: .codec)
        try container.encode(captureColor, forKey: .captureColor)
        try container.encode(aspect, forKey: .aspect)
        try container.encode(grid, forKey: .grid)
        try container.encode(histogram, forKey: .histogram)
        try container.encode(zebra, forKey: .zebra)
        try container.encode(focusPeaking, forKey: .focusPeaking)
        try container.encode(haptics, forKey: .haptics)
        try container.encode(microphone, forKey: .microphone)
        try container.encode(mainsFrequency, forKey: .mainsFrequency)
        try container.encode(tripodDimming, forKey: .tripodDimming)
        try container.encode(livePhoto, forKey: .livePhoto)
        try container.encode(appIcon, forKey: .appIcon)
        try container.encode(frontCameraMirror, forKey: .frontCameraMirror)
        try container.encode(cinemaAWB, forKey: .cinemaAWB)
        try container.encode(facePriorityAE, forKey: .facePriorityAE)
        try container.encode(awbWarmMode, forKey: .awbWarmMode)
        try container.encode(stabilizationMode, forKey: .stabilizationMode)
        try container.encode(exposureOverlay, forKey: .exposureOverlay)
    }

    var sanitized: Self {
        var result = self
        if !["4K", "1080p"].contains(resolution) { result.resolution = "1080p" }
        if ![24, 25, 30, 60].contains(frameRate) { result.frameRate = 60 }
        if ![50, 60].contains(mainsFrequency) { result.mainsFrequency = 50 }
        if !["内置立体声", "内置单声道", "外接麦克风", "静音"].contains(microphone) {
            result.microphone = "内置立体声"
        }
        return result
    }
}

struct CartridgeAppearance: Codable, Equatable, Hashable, Sendable {
    enum CapStyle: String, Codable, CaseIterable, Sendable { case darkMetal, silver, brass }
    enum TongueStyle: String, Codable, CaseIterable, Sendable { case amber, olive, clear }
    enum TongueLength: String, Codable, CaseIterable, Sendable { case standard, short, none }
    enum WrapStyle: String, Codable, CaseIterable, Sendable { case full, half, split }
    enum MotifKind: String, Codable, CaseIterable, Sendable {
        case none, skyline, mountain, sakura, wave, customImage
    }
    enum StripeStyle: String, Codable, CaseIterable, Sendable { case none, single, double, diagonal }
    enum TextAlign: String, Codable, CaseIterable, Sendable { case center, left, vertical }
    enum PaperFinish: String, Codable, CaseIterable, Sendable { case matte, satin, textured }
    enum WearLevel: String, Codable, CaseIterable, Sendable { case mint, light, vintage }

    var capStyle: CapStyle = .darkMetal
    var tongueStyle: TongueStyle = .amber
    var tongueLength: TongueLength = .standard
    var labelBgHex: String = "#1C2A44"
    var wrapStyle: WrapStyle = .full
    var motif: MotifKind = .mountain
    var customImageFileName: String?
    var stripe: StripeStyle = .double
    var accentHex: String = "#C8A85A"
    var shortTitle: String?
    var subtext: String = ""
    var textAlign: TextAlign = .center
    var paperFinish: PaperFinish = .matte
    var wearLevel: WearLevel = .mint

    func applyingStyle(from template: CartridgeAppearance) -> CartridgeAppearance {
        var merged = template
        merged.shortTitle = shortTitle
        merged.customImageFileName = customImageFileName
        return merged
    }

    static func automatic(for entry: LUTEntry) -> CartridgeAppearance {
        if !entry.isImported {
            switch entry.id {
            case "fuji-astia":
                return CartridgeAppearance(labelBgHex: "#E6DDD0", motif: .sakura, accentHex: "#D8A2AD",
                                           shortTitle: "ASTIA", subtext: "100F")
            case "fuji-classic-chrome":
                return CartridgeAppearance(labelBgHex: "#3D5266", motif: .skyline, stripe: .double,
                                           accentHex: "#D8DCE2", shortTitle: "CLASSIC", subtext: "CHROME")
            case "fuji-classic-neg":
                return CartridgeAppearance(labelBgHex: "#275947", motif: .skyline, stripe: .double,
                                           accentHex: "#EAE4D2", shortTitle: "CLASSIC", subtext: "NEG.")
            case "fuji-eterna":
                return CartridgeAppearance(labelBgHex: "#3A2C23", motif: .wave, stripe: .single,
                                           accentHex: "#B89B5E", shortTitle: "ETERNA", subtext: "250D")
            case "fuji-pro-neg-std":
                return CartridgeAppearance(labelBgHex: "#D6A15C", motif: .none, stripe: .double,
                                           accentHex: "#1A1A1A", shortTitle: "PRO Neg", subtext: "Std")
            case "fuji-velvia":
                return CartridgeAppearance(labelBgHex: "#8E2454", motif: .skyline, stripe: .double,
                                           accentHex: "#E8F0EA", shortTitle: "VELVIA", subtext: "100F")
            case "kodak-portra-400":
                return CartridgeAppearance(labelBgHex: "#E8DED0", motif: .wave, stripe: .single,
                                           accentHex: "#5C4030", shortTitle: "PORTRA", subtext: "400")
            case "kodak-portra-160":
                return CartridgeAppearance(labelBgHex: "#EDE6DA", motif: .wave, stripe: .single,
                                           accentHex: "#4A3828", shortTitle: "PORTRA", subtext: "160")
            case "kodak-gold-200":
                return CartridgeAppearance(labelBgHex: "#D9B84A", motif: .none, stripe: .double,
                                           accentHex: "#2D2418", shortTitle: "GOLD", subtext: "200")
            case "kodak-ektar-100":
                return CartridgeAppearance(labelBgHex: "#C6283A", motif: .none, stripe: .double,
                                           accentHex: "#F5E6D8", shortTitle: "EKTAR", subtext: "100")
            case "kodachrome-64":
                return CartridgeAppearance(labelBgHex: "#B83232", motif: .none, stripe: .double,
                                           accentHex: "#F0E6C8", shortTitle: "KODA-", subtext: "CHROME")
            case "kodak-trix-400":
                return CartridgeAppearance(labelBgHex: "#2A2A2A", motif: .none, stripe: .double,
                                           accentHex: "#E8E8E8", shortTitle: "TRI-X", subtext: "400")
            default:
                break
            }
        }
        var hash: UInt32 = 2166136261
        for byte in entry.id.utf8 {
            hash ^= UInt32(byte)
            hash = hash &* 16777619
        }
        let paperBases = ["#EFE7D8", "#D6BE9B", "#DDD9CF", "#262523"]
        let accentPalette = [
            "#5C4030", "#6D8EA0", "#9E3D52", "#2F664A", "#B89B5E",
            "#8E2454", "#4A3828", "#1C2A44", "#C98F3A", "#7A6E5C",
        ]
        let title = String(entry.name.prefix(10)).uppercased()
        var appearance = CartridgeAppearance(
            labelBgHex: paperBases[Int(hash % UInt32(paperBases.count))],
            motif: .none,
            stripe: .diagonal,
            accentHex: accentPalette[Int((hash / 4) % UInt32(accentPalette.count))],
            shortTitle: title.isEmpty ? "CUSTOM" : title,
            subtext: entry.isImported ? "35MM" : ""
        )
        appearance.capStyle = .darkMetal
        appearance.tongueStyle = .amber
        appearance.tongueLength = .standard
        appearance.wrapStyle = .full
        return appearance
    }

    private static let cartridgePaperBases = ["#EFE7D8", "#D6BE9B", "#DDD9CF", "#262523"]
    private static let cartridgeAccentPalette = [
        "#5C4030", "#6D8EA0", "#9E3D52", "#2F664A", "#B89B5E",
        "#8E2454", "#4A3828", "#1C2A44", "#C98F3A", "#7A6E5C",
    ]

    static func recommended(from cube: CubeLUTImporter.ParsedCube, entry: LUTEntry) -> CartridgeAppearance {
        let warmProbe = cube.sample(SIMD3(0.92, 0.72, 0.52))
        let coolProbe = cube.sample(SIMD3(0.52, 0.72, 0.94))
        let grayProbe = cube.sample(SIMD3(0.55, 0.55, 0.55))
        let shadowProbe = cube.sample(SIMD3(0.18, 0.18, 0.18))
        let warmBias = (warmProbe.x - coolProbe.x) + (warmProbe.y - coolProbe.y) * 0.35
        let chroma = (grayProbe.x - grayProbe.y) * (grayProbe.x - grayProbe.y)
            + (grayProbe.y - grayProbe.z) * (grayProbe.y - grayProbe.z)
            + (grayProbe.z - grayProbe.x) * (grayProbe.z - grayProbe.x)
        let luma = grayProbe.x * 0.299 + grayProbe.y * 0.587 + grayProbe.z * 0.114
        let shadowLift = shadowProbe.x + shadowProbe.y + shadowProbe.z

        var hash: UInt32 = 2166136261
        for byte in entry.id.utf8 {
            hash ^= UInt32(byte)
            hash = hash &* 16777619
        }

        var appearance = automatic(for: entry)
        appearance.capStyle = .darkMetal
        appearance.tongueStyle = .amber
        appearance.tongueLength = .standard
        appearance.wrapStyle = .full
        appearance.motif = .none
        appearance.stripe = .diagonal
        appearance.subtext = "35MM"

        if chroma < 0.0025 || luma < 0.22 {
            appearance.labelBgHex = "#262523"
            appearance.accentHex = cartridgeAccentPalette[Int(hash % UInt32(cartridgeAccentPalette.count))]
        } else if warmBias > 0.06 {
            appearance.labelBgHex = luma > 0.55 ? "#EFE7D8" : "#D6BE9B"
            appearance.accentHex = cartridgeAccentPalette[Int((hash + 2) % UInt32(cartridgeAccentPalette.count))]
        } else if warmBias < -0.04 {
            appearance.labelBgHex = shadowLift < 0.55 ? "#DDD9CF" : "#262523"
            appearance.accentHex = cartridgeAccentPalette[Int((hash + 5) % UInt32(cartridgeAccentPalette.count))]
        } else {
            let paperIndex = Int((hash + UInt32(luma * 1000)) % UInt32(cartridgePaperBases.count))
            appearance.labelBgHex = cartridgePaperBases[paperIndex]
            let accentSeed = Int((hash / 3) + UInt32(chroma * 10_000)) % cartridgeAccentPalette.count
            appearance.accentHex = cartridgeAccentPalette[accentSeed]
        }

        let trimmed = String(entry.name.prefix(10)).trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        appearance.shortTitle = trimmed.isEmpty ? "CUSTOM" : trimmed
        return appearance
    }
}

struct LUTEntry: Codable, Equatable, Hashable, Identifiable, Sendable {
    var id: String
    var name: String
    var slot: LUTSlot
    var fileName: String?
    var cubeSize: Int?
    var isTechnicalLogBase: Bool = false
    var cartridgeAppearance: CartridgeAppearance? = nil
    var cameraIconID: String? = nil
    var isImported: Bool { fileName != nil }

    init(id: String, name: String, slot: LUTSlot, fileName: String? = nil, cubeSize: Int? = nil,
         isTechnicalLogBase: Bool = false, cartridgeAppearance: CartridgeAppearance? = nil,
         cameraIconID: String? = nil) {
        self.id = id
        self.name = name
        self.slot = slot
        self.fileName = fileName
        self.cubeSize = cubeSize
        self.isTechnicalLogBase = isTechnicalLogBase
        self.cartridgeAppearance = cartridgeAppearance
        self.cameraIconID = cameraIconID
    }

    enum CodingKeys: String, CodingKey {
        case id, name, slot, fileName, cubeSize, isTechnicalLogBase, cartridgeAppearance, cameraIconID
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        slot = try container.decode(LUTSlot.self, forKey: .slot)
        fileName = try container.decodeIfPresent(String.self, forKey: .fileName)
        cubeSize = try container.decodeIfPresent(Int.self, forKey: .cubeSize)
        isTechnicalLogBase = try container.decodeIfPresent(Bool.self, forKey: .isTechnicalLogBase) ?? false
        cartridgeAppearance = try container.decodeIfPresent(CartridgeAppearance.self, forKey: .cartridgeAppearance)
        cameraIconID = try container.decodeIfPresent(String.self, forKey: .cameraIconID)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(slot, forKey: .slot)
        try container.encodeIfPresent(fileName, forKey: .fileName)
        try container.encodeIfPresent(cubeSize, forKey: .cubeSize)
        try container.encode(isTechnicalLogBase, forKey: .isTechnicalLogBase)
        try container.encodeIfPresent(cartridgeAppearance, forKey: .cartridgeAppearance)
        try container.encodeIfPresent(cameraIconID, forKey: .cameraIconID)
    }

    static let noneID = "none"

    static let builtIns: [Self] = [
        .init(id: "lumix-standard", name: "Lumix Standard", slot: .base),
        .init(id: "fuji-standard", name: "Fuji Standard", slot: .base),
        .init(id: "arri-classic-709", name: "ARRI", slot: .base),
        .init(id: "hasselblad-standard", name: "Hasselblad Standard", slot: .base),
        .init(id: "leica-classic", name: "Leica Classic", slot: .base),
        .init(id: "olympus-om", name: "Olympus OM", slot: .base),
        .init(id: "fuji-classic-neg", name: "Fuji Classic Neg", slot: .look),
        .init(id: "fuji-classic-chrome", name: "Fuji Classic Chrome", slot: .look),
        .init(id: "fuji-velvia", name: "Fuji Velvia", slot: .look),
        .init(id: "fuji-astia", name: "Fuji Astia", slot: .look),
        .init(id: "fuji-eterna", name: "Fuji Eterna", slot: .look),
        .init(id: "fuji-pro-neg-std", name: "Fuji Pro Neg Std", slot: .look),
        .init(id: "kodak-portra-400", name: "Kodak Portra 400", slot: .look),
        .init(id: "kodak-portra-160", name: "Kodak Portra 160", slot: .look),
        .init(id: "kodak-gold-200", name: "Kodak Gold 200", slot: .look),
        .init(id: "kodak-ektar-100", name: "Kodak Ektar 100", slot: .look),
        .init(id: "kodachrome-64", name: "Kodachrome 64", slot: .look),
        .init(id: "kodak-trix-400", name: "Kodak Tri-X 400", slot: .look),
    ]
}

struct CameraRecipe: Codable, Equatable, Identifiable, Sendable {
    var id: UUID = UUID()
    var name: String
    var grade: GradeSettings
    var isBuiltIn = false

    static var builtIns: [Self] {
        let lumix = GradeSettings(baseID: "lumix-standard", lookID: LUTEntry.noneID,
                                  baseStrength: 1.0, lookStrength: 0.0,
                                  deSharpen: 0.18, microContrast: 0.10,
                                  vignette: 0.0, halation: 0.0, grain: 0.0)
        var fuji = GradeSettings()
        fuji.baseID = "fuji-standard"; fuji.lookID = LUTEntry.noneID
        fuji.baseStrength = 1.0; fuji.lookStrength = 0.0

        var arri = GradeSettings()
        arri.baseID = "arri-classic-709"; arri.lookID = LUTEntry.noneID
        arri.baseStrength = 1.0; arri.lookStrength = 0.0

        var hasselblad = GradeSettings()
        hasselblad.baseID = "hasselblad-standard"; hasselblad.lookID = LUTEntry.noneID
        hasselblad.baseStrength = 1.0; hasselblad.lookStrength = 0.0

        var leica = GradeSettings()
        leica.baseID = "leica-classic"; leica.lookID = LUTEntry.noneID
        leica.baseStrength = 1.0; leica.lookStrength = 0.0

        var olympus = GradeSettings()
        olympus.baseID = "olympus-om"; olympus.lookID = LUTEntry.noneID
        olympus.baseStrength = 1.0; olympus.lookStrength = 0.0

        return [
            .init(id: UUID(uuidString: "65000000-0000-0000-0000-000000000000")!,
                  name: "标准原色", grade: .init(), isBuiltIn: true),
            .init(id: UUID(uuidString: "65000000-0000-0000-0000-000000000007")!,
                  name: "松下色彩", grade: lumix, isBuiltIn: true),
            .init(id: UUID(uuidString: "65000000-0000-0000-0000-000000000001")!,
                  name: "富士标准", grade: fuji, isBuiltIn: true),
            .init(id: UUID(uuidString: "65000000-0000-0000-0000-000000000002")!,
                  name: "阿莱影调", grade: arri, isBuiltIn: true),
            .init(id: UUID(uuidString: "65000000-0000-0000-0000-000000000003")!,
                  name: "哈苏色彩", grade: hasselblad, isBuiltIn: true),
            .init(id: UUID(uuidString: "65000000-0000-0000-0000-000000000004")!,
                  name: "徕卡标准", grade: leica, isBuiltIn: true),
            .init(id: UUID(uuidString: "65000000-0000-0000-0000-000000000008")!,
                  name: "奥林巴斯", grade: olympus, isBuiltIn: true)
        ]
    }
}

enum RecipeNamePrompt: Identifiable {
    case save
    case rename(CameraRecipe)
    var id: String {
        switch self {
        case .save: return "save"
        case .rename(let recipe): return recipe.id.uuidString
        }
    }
}

struct RecipeTransfer: Codable, Sendable {
    var version = 1
    var name: String
    var grade: GradeSettings
    var baseName: String?
    var lookName: String?
}

enum RecordingPhase: Equatable {
    case idle, starting, recording, stopping
}

enum MonitorThermalState: String, CaseIterable, Identifiable {
    case nominal = "正常", fair = "温热", serious = "高温", critical = "过热"
    var id: String { rawValue }
    var meterFrequency: Double { self == .nominal ? 30 : 15 }
}

struct FocusPoint: Equatable, Sendable {
    var x: Double
    var y: Double
}

enum DevicePhysicalOrientation: String, Equatable, Sendable {
    case portrait, landscapeLeft, landscapeRight, portraitUpsideDown

    var rotationDegrees: Double {
        switch self {
        case .portrait: 0
        case .landscapeLeft: 90
        case .landscapeRight: -90
        case .portraitUpsideDown: 180
        }
    }

    #if H65_LIVE_UI
    init(recording: RecordingOrientation) {
        switch recording {
        case .portrait: self = .portrait
        case .landscapeLeft: self = .landscapeLeft
        case .landscapeRight: self = .landscapeRight
        case .portraitUpsideDown: self = .portraitUpsideDown
        }
    }
    #endif
}

enum CameraPosition: String, Codable, Sendable {
    case back, front
}

enum LensKind: String, Codable, Sendable {
    case ultraWide, wide, telephoto, front
}

struct FocalLengthOption: Codable, Equatable, Hashable, Identifiable, Sendable {
    var id: String
    var focalLengthMM: Int
    var kind: LensKind
    var zoomFactor: Double

    static let demoWide = Self(id: "demo-wide", focalLengthMM: 24, kind: .wide, zoomFactor: 1)
    static let demoFront = Self(id: "demo-front", focalLengthMM: 23, kind: .front, zoomFactor: 1)
    static let demoOptions: [Self] = [
        .init(id: "demo-ultra", focalLengthMM: 13, kind: .ultraWide, zoomFactor: 1),
        demoWide,
        .init(id: "demo-28", focalLengthMM: 28, kind: .wide, zoomFactor: 28.0 / 24),
        .init(id: "demo-35", focalLengthMM: 35, kind: .wide, zoomFactor: 35.0 / 24),
        .init(id: "demo-48", focalLengthMM: 48, kind: .wide, zoomFactor: 2)
    ]

    static func defaultOption(in options: [Self]) -> Self? {
        options.first { $0.kind == .wide && $0.zoomFactor == 1 }
            ?? options.first { $0.zoomFactor == 1 }
            ?? options.first
    }
}

struct ExposureDiagnosticProgress: Equatable, Sendable {
    var stepIndex: Int
    var totalSteps: Int
    var title: String
    var detail: String
    var progress: Double
    var estimatedRemainingSeconds: Int
}

enum CameraUICommand {
    case applyGrade(GradeSettings)
    case lockWhiteBalance(GradeSettings)
    case setExposure(ExposureSettings)
    case configure(CameraPreferences)
    case selectLens(FocalLengthOption)
    case setCameraPosition(CameraPosition)
    case startRecording
    case stopRecording
    case focus(FocusPoint)
    case setViewfinderActive(Bool, pauseCaptureStream: Bool)
    case sceneActive(Bool)
    case setComparing(Bool)
    case wake
    case suppressDimming
    case capturePhoto(UInt64)
    case beginBurstCapture
    case endBurstCapture
    case setCaptureMode(CaptureMode)
    case startExposureDiagnostic
    case cancelExposureDiagnostic
}

enum CameraUIEvent {
    case recordingStarted(Date)
    case recordingStopped(message: String)
    case failure(String)
    case thermal(MonitorThermalState)
    case dimmed(Bool)
    case systemOverlay(Bool)
    case audioLevels(left: Double, right: Double)
    case histogram([Double])
    case availability(Bool, String)
    case capabilities(CameraUICapabilities)
    case preferencesApplied(CameraPreferences, lens: FocalLengthOption)
    case gradeRestored(GradeSettings)
    case whiteBalanceLocked(temperature: Double, tint: Double)
    case hardwareReadout(shutter: Double, iso: Double, temperature: Double)
    case exposureBiasChanged(Double)
    case movieAvailable(URL)
    case message(String)
    case photoShutterReleased(UInt64, holdForExportBacklog: Bool)
    case photoExportBackpressureCleared
    case photoExportFailed(UInt64, String)
    case photoCaptured(UInt64, URL?, message: String)
    case deviceOrientation(DevicePhysicalOrientation)
    case activeStabilizationChanged(VideoStabilizationModeOption)
    case exposureDiagnosticProgress(ExposureDiagnosticProgress?)
    case exposureDiagnosticFinished(archiveURL: URL?, error: String?)
}

/// M4 adapters must deliver events on the main actor. A completed stop is emitted
/// only after the writer confirms finalization; the UI never assumes a file exists.
@MainActor
protocol CameraUITransport: AnyObject {
    var isDemo: Bool { get }
    var onEvent: ((CameraUIEvent) -> Void)? { get set }
    func submit(_ command: CameraUICommand)
}

struct CameraUICapabilities {
    var frameRates = [24, 25, 30, 60]
    var captureColors = CaptureColor.allCases
    var lenses = FocalLengthOption.demoOptions
    var codecs = VideoCodec.allCases
    var resolutions = ["4K", "1080p"]
    var microphones = ["内置立体声", "内置单声道", "外接麦克风"]
    var advancedMonitoring = true
    var supportsFrontCamera = true

    static func demo(for position: CameraPosition) -> CameraUICapabilities {
        var capabilities = CameraUICapabilities()
        if position == .front {
            capabilities.lenses = [.demoFront]
        }
        return capabilities
    }
}
