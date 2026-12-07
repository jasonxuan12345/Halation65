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
    var baseID = "soft-neutral"
    var lookID = "amber-fade"
    var baseStrength = 1.0
    var lookStrength = 0.65
    var deSharpen = 0.35
    var microContrast = 0.2
    var vignette = 0.25
    var halation = 0.3
    var grain = 0.2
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
    var isImported: Bool { fileName != nil }

    static let noneID = "none"

    static let builtIns: [Self] = [
        .init(id: "soft-neutral", name: "Soft Neutral", slot: .base),
        .init(id: "kodak-2383", name: "Clean Base", slot: .base),
        .init(id: "mono-base", name: "Mono Base", slot: .base),
        .init(id: "amber-fade", name: "Amber Fade", slot: .look),
        .init(id: "clean-crisp", name: "Clean Crisp", slot: .look),
        .init(id: "cool-sage", name: "Cool Sage", slot: .look),
        .init(id: "fine-grain", name: "Soft Silver", slot: .look)
    ]
}

struct CameraRecipe: Codable, Equatable, Identifiable, Sendable {
    var id: UUID = UUID()
    var name: String
    var grade: GradeSettings
    var isBuiltIn = false

    static var builtIns: [Self] {
        var daylight = GradeSettings()
        daylight.baseID = "kodak-2383"; daylight.lookID = "clean-crisp"; daylight.lookStrength = 0.5
        var pine = GradeSettings()
        pine.lookID = "cool-sage"; pine.lookStrength = 0.75
        var silver = GradeSettings()
        silver.baseID = "mono-base"; silver.lookID = "fine-grain"; silver.lookStrength = 0.8
        return [
            .init(id: UUID(uuidString: "65000000-0000-0000-0000-000000000001")!,
                  name: "Evening 02", grade: .init(), isBuiltIn: true),
            .init(id: UUID(uuidString: "65000000-0000-0000-0000-000000000002")!,
                  name: "Daylight 65", grade: daylight, isBuiltIn: true),
            .init(id: UUID(uuidString: "65000000-0000-0000-0000-000000000003")!,
                  name: "Muted Pine", grade: pine, isBuiltIn: true),
            .init(id: UUID(uuidString: "65000000-0000-0000-0000-000000000004")!,
                  name: "Silver 400", grade: silver, isBuiltIn: true)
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

enum CameraUICommand {
    case applyGrade(GradeSettings)
    case setExposure(ExposureSettings)
    case configure(CameraPreferences)
    case selectLens(Double)
    case startRecording
    case stopRecording
    case focus(FocusPoint)
    case setViewfinderActive(Bool)
    case sceneActive(Bool)
    case setComparing(Bool)
    case wake
    case suppressDimming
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
    case preferencesApplied(CameraPreferences, lens: Double)
    case gradeRestored(GradeSettings)
    case hardwareReadout(shutter: Double, iso: Double, temperature: Double)
    case movieAvailable(URL)
    case message(String)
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
    var lenses = [0.5, 1.0, 2.0]
    var codecs = VideoCodec.allCases
    var resolutions = ["4K", "1080p"]
    var microphones = ["内置立体声", "内置单声道", "外接麦克风"]
    var advancedMonitoring = true
}
