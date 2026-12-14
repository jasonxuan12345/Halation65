import Foundation

enum CameraPanel: String, CaseIterable, Identifiable {
    case adjustments, recipes, exposure, settings
    var id: String { rawValue }
}

enum AdjustmentTab: String, CaseIterable, Identifiable {
    case color = "色彩", texture = "质感", whiteBalance = "白平衡"
    var id: String { rawValue }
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
    var grain = 0.0
    var temperature = 5500.0
    var tint = 0.0
    var autoWhiteBalance = true

    var sanitized: Self {
        var result = self
        for path in [\Self.baseStrength, \.lookStrength, \.deSharpen, \.microContrast,
                     \.vignette, \.halation, \.grain] {
            result[keyPath: path] = Self.clamp(result[keyPath: path], to: 0...1, fallback: 0)
        }
        result.temperature = Self.clamp(temperature, to: 2000...10000, fallback: 5500)
        result.tint = Self.clamp(tint, to: -100...100, fallback: 0)
        return result
    }

    static func clamp(_ value: Double, to range: ClosedRange<Double>, fallback: Double) -> Double {
        value.isFinite ? min(range.upperBound, max(range.lowerBound, value)) : fallback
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
        result.bias = GradeSettings.clamp(bias, to: -2...2, fallback: 0)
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
    case standard = "标准", appleLog = "Apple Log", eco = "节能"
    var id: String { rawValue }

    var captureColor: CaptureColor {
        switch self {
        case .standard: return .hlg
        case .appleLog: return .appleLog
        case .eco: return .standard
        }
    }

    var codec: VideoCodec { self == .eco ? .hevc8 : .hevc10 }

    static func from(captureColor: CaptureColor, codec: VideoCodec) -> Self {
        if let match = allCases.first(where: { $0.captureColor == captureColor && $0.codec == codec }) {
            return match
        }
        switch captureColor {
        case .hlg: return .standard
        case .appleLog: return .appleLog
        case .standard: return .eco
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

struct CameraPreferences: Codable, Equatable, Sendable {
    var resolution = "4K"
    var frameRate = 24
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

    enum CodingKeys: String, CodingKey {
        case resolution, frameRate, codec, captureColor, aspect, grid, histogram, zebra
        case focusPeaking, haptics, microphone, mainsFrequency, tripodDimming, livePhoto, appIcon
        case frontCameraMirror, cinemaAWB, facePriorityAE, awbWarmMode
    }

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        resolution = try container.decodeIfPresent(String.self, forKey: .resolution) ?? "4K"
        frameRate = try container.decodeIfPresent(Int.self, forKey: .frameRate) ?? 24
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
    }

    var sanitized: Self {
        var result = self
        if !["4K", "1080p"].contains(resolution) { result.resolution = "4K" }
        if ![24, 25, 30, 60].contains(frameRate) { result.frameRate = 24 }
        if ![50, 60].contains(mainsFrequency) { result.mainsFrequency = 50 }
        if !["内置立体声", "内置单声道", "外接麦克风", "静音"].contains(microphone) {
            result.microphone = "内置立体声"
        }
        return result
    }
}

struct LUTEntry: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var name: String
    var slot: LUTSlot
    var fileName: String?
    var cubeSize: Int?
    var isTechnicalLogBase: Bool = false
    var isImported: Bool { fileName != nil }

    init(id: String, name: String, slot: LUTSlot, fileName: String? = nil, cubeSize: Int? = nil, isTechnicalLogBase: Bool = false) {
        self.id = id
        self.name = name
        self.slot = slot
        self.fileName = fileName
        self.cubeSize = cubeSize
        self.isTechnicalLogBase = isTechnicalLogBase
    }

    enum CodingKeys: String, CodingKey {
        case id, name, slot, fileName, cubeSize, isTechnicalLogBase
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        slot = try container.decode(LUTSlot.self, forKey: .slot)
        fileName = try container.decodeIfPresent(String.self, forKey: .fileName)
        cubeSize = try container.decodeIfPresent(Int.self, forKey: .cubeSize)
        isTechnicalLogBase = try container.decodeIfPresent(Bool.self, forKey: .isTechnicalLogBase) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(slot, forKey: .slot)
        try container.encodeIfPresent(fileName, forKey: .fileName)
        try container.encodeIfPresent(cubeSize, forKey: .cubeSize)
        try container.encode(isTechnicalLogBase, forKey: .isTechnicalLogBase)
    }

    static let noneID = "none"

    static let builtIns: [Self] = [
        .init(id: "lumix-standard", name: "Lumix Standard", slot: .base),
        .init(id: "soft-neutral", name: "Soft Neutral", slot: .base),
        .init(id: "kodak-2383", name: "Cinema Base", slot: .base),
        .init(id: "classic-neg", name: "Negative Base", slot: .base),
        .init(id: "mono-base", name: "Mono Base", slot: .base),
        .init(id: "amber-fade", name: "Amber Fade", slot: .look),
        .init(id: "clean-crisp", name: "Clean Crisp", slot: .look),
        .init(id: "cool-sage", name: "Cool Sage", slot: .look),
        .init(id: "neon-800t", name: "Neon 800T", slot: .look),
        .init(id: "warm-chrome", name: "Sun Chrome", slot: .look),
        .init(id: "fine-grain", name: "Soft Silver", slot: .look)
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
        let warm = GradeSettings(baseID: "soft-neutral", lookID: "amber-fade",
                                 baseStrength: 1.0, lookStrength: 0.72,
                                 deSharpen: 0.42, microContrast: 0.15,
                                 vignette: 0.30, halation: 0.48, grain: 0.32)
        var daylight = GradeSettings()
        daylight.baseID = "kodak-2383"; daylight.lookID = "clean-crisp"
        daylight.baseStrength = 1.0; daylight.lookStrength = 0.55
        daylight.deSharpen = 0.28; daylight.microContrast = 0.30
        daylight.vignette = 0.18; daylight.halation = 0.22; daylight.grain = 0.14

        var classicNeg = GradeSettings()
        classicNeg.baseID = "classic-neg"; classicNeg.lookID = "clean-crisp"
        classicNeg.baseStrength = 1.0; classicNeg.lookStrength = 0.35
        classicNeg.deSharpen = 0.32; classicNeg.microContrast = 0.24
        classicNeg.vignette = 0.22; classicNeg.halation = 0.26; classicNeg.grain = 0.24

        var pine = GradeSettings()
        pine.baseID = "soft-neutral"; pine.lookID = "cool-sage"
        pine.baseStrength = 0.90; pine.lookStrength = 0.78
        pine.deSharpen = 0.50; pine.microContrast = 0.10
        pine.vignette = 0.16; pine.halation = 0.28; pine.grain = 0.18

        var neon = GradeSettings()
        neon.baseID = "kodak-2383"; neon.lookID = "neon-800t"
        neon.baseStrength = 0.95; neon.lookStrength = 0.85
        neon.deSharpen = 0.36; neon.microContrast = 0.22
        neon.vignette = 0.34; neon.halation = 0.78; neon.grain = 0.42

        var silver = GradeSettings()
        silver.baseID = "mono-base"; silver.lookID = "fine-grain"
        silver.baseStrength = 1.0; silver.lookStrength = 0.80
        silver.deSharpen = 0.22; silver.microContrast = 0.48
        silver.vignette = 0.38; silver.halation = 0.30; silver.grain = 0.58

        return [
            .init(id: UUID(uuidString: "65000000-0000-0000-0000-000000000000")!,
                  name: "标准原色", grade: .init(), isBuiltIn: true),
            .init(id: UUID(uuidString: "65000000-0000-0000-0000-000000000007")!,
                  name: "松下色彩", grade: lumix, isBuiltIn: true),
            .init(id: UUID(uuidString: "65000000-0000-0000-0000-000000000001")!,
                  name: "复古暖阳", grade: warm, isBuiltIn: true),
            .init(id: UUID(uuidString: "65000000-0000-0000-0000-000000000002")!,
                  name: "电影日常", grade: daylight, isBuiltIn: true),
            .init(id: UUID(uuidString: "65000000-0000-0000-0000-000000000005")!,
                  name: "日常负片", grade: classicNeg, isBuiltIn: true),
            .init(id: UUID(uuidString: "65000000-0000-0000-0000-000000000003")!,
                  name: "日系青绿", grade: pine, isBuiltIn: true),
            .init(id: UUID(uuidString: "65000000-0000-0000-0000-000000000006")!,
                  name: "霓虹夜景", grade: neon, isBuiltIn: true),
            .init(id: UUID(uuidString: "65000000-0000-0000-0000-000000000004")!,
                  name: "人文黑白", grade: silver, isBuiltIn: true)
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

    init(recording: RecordingOrientation) {
        switch recording {
        case .portrait: self = .portrait
        case .landscapeLeft: self = .landscapeLeft
        case .landscapeRight: self = .landscapeRight
        case .portraitUpsideDown: self = .portraitUpsideDown
        }
    }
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
    case setViewfinderActive(Bool)
    case sceneActive(Bool)
    case setComparing(Bool)
    case wake
    case suppressDimming
    case capturePhoto
    case beginBurstCapture
    case endBurstCapture
    case setCaptureMode(CaptureMode)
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
    case photoCaptured(URL?, message: String)
    case deviceOrientation(DevicePhysicalOrientation)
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
