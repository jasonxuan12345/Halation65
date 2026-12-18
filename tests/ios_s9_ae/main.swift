import Foundation

// Host-only integration: compile the production policy, cube parser and AE
// without AVFoundation/UI. Pass the resource directory as argv[1].
func require(_ condition: @autoclosure () -> Bool, _ message: String) {
    precondition(condition(), message)
}
let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let recipe = CameraRecipe.builtIns.first { $0.name == "富士标准" }!
var base = LUTEntry.builtIns.first { $0.id == recipe.grade.baseID }!
base.fileName = base.id + ".cube"
var look = LUTEntry.builtIns.first { $0.id == "fuji-classic-neg" }!
look.fileName = look.id + ".cube"
let lutBias = LiveCapturePolicy.lutHeadroomBiasEV(base: base, look: nil, grade: recipe.grade,
                                               comparing: false, directory: directory)
require(lutBias >= -0.45 && lutBias < 0.01, "fuji standard base reserves headroom")
require(LiveCapturePolicy.lutHeadroomBiasEV(base: base, look: nil, grade: recipe.grade,
                                         comparing: true, directory: directory) == 0, "comparison clears LUT bias")
func testTechnicalLogBase() throws {
    let text = S9AEFixtures.technicalLogBaseCube
    let cube = try CubeLUTImporter.parseCube(text)
    require(cube.isTechnicalLogBase, "fixture meets technical Log base classification")
    let parsed = try CubeLUTImporter.parse(text)
    require(parsed.isTechnicalLogBase == cube.isTechnicalLogBase, "parser reuses cube classification")
    require(cube.sample(SIMD3(repeating: 0.50)).x > 0.60, "technical base visibly lifts display-domain gray")
    let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temporary) }
    try Data(text.utf8).write(to: temporary.appendingPathComponent("technical.cube"))
    // Use real look data with the imported technical base in the same directory.
    try FileManager.default.copyItem(at: directory.appendingPathComponent("fuji-classic-neg.cube"),
                                     to: temporary.appendingPathComponent("fuji-classic-neg.cube"))
    let technical = LUTEntry(id: "technical", name: "Technical Base", slot: .base, fileName: "technical.cube")
    var grade = recipe.grade
    grade.lookStrength = 1.0
    grade.halation = 0
    require(LiveCapturePolicy.lutHeadroomBiasEV(base: technical, look: nil, grade: grade,
                                             comparing: false, directory: temporary) == 0, "technical base alone reserves no display headroom")
    for halation in [0.0, 0.48] {
        grade.halation = halation
        let lookOnly = LiveCapturePolicy.lutHeadroomBiasEV(base: nil, look: look, grade: grade,
                                                         comparing: false, directory: temporary)
        let combined = LiveCapturePolicy.lutHeadroomBiasEV(base: technical, look: look, grade: grade,
                                                         comparing: false, directory: temporary)
        require(lookOnly < 0 && abs(combined - lookOnly) < 1e-10, "technical base preserves look/halation estimate")
        require(LiveCapturePolicy.lutHeadroomBiasEV(base: technical, look: look, grade: grade,
                                                 comparing: true, directory: temporary) == 0, "technical base comparison clears bias")
    }
    require(abs(LiveCapturePolicy.lutHeadroomBiasEV(base: technical, look: nil, grade: grade,
                                                 comparing: false, directory: temporary) + 0.12) < 1e-10, "halation still reserves headroom")
}
try testTechnicalLogBase()
for autoShutter in [false, true] { for autoISO in [false, true] { for locked in [false, true] {
    var settings = ExposureSettings()
    settings.autoShutter = autoShutter; settings.autoISO = autoISO; settings.locked = locked
    require(!LiveCapturePolicy.usesNativeAutoExposure(settings), "LUT modes use S9 AE")
    require(LiveCapturePolicy.usesNativeAutoExposure(settings, isStandardNaturalColor: true) == (autoShutter && autoISO && !locked),
            "standard natural color uses native AE only when auto and unlocked")
    require(LiveCapturePolicy.shouldLockExposureDuringRecording(settings) == (locked || (!autoShutter && !autoISO)),
            "only manual or locked exposure locks on record")
} } }

let scenes: [(String, AELinearPercentiles, Double)] = [
    ("daylight", .init(p25: 0.09, p50: 0.18, p75: 0.23, p95: 0.50, p98: 0.70, p99: 0.90), 0),
    ("point_light_night", .init(p25: 0.005, p50: 0.01, p75: 0.02, p95: 0.10, p98: 0.20, p99: 5), 0),
    ("area_highlights", .init(p25: 0.08, p50: 0.20, p75: 0.30, p95: 1.2, p98: 1.6, p99: 2), 0),
    ("vintage_warm_sun", .init(p25: 0.09, p50: 0.18, p75: 0.23, p95: 0.50, p98: 0.70, p99: 0.90), lutBias)
]
func scaled(_ l: AELinearPercentiles, _ scale: Double) -> AELinearPercentiles {
    .init(p25: l.p25 * scale, p50: l.p50 * scale, p75: l.p75 * scale,
          p95: l.p95 * scale, p98: l.p98 * scale, p99: l.p99 * scale)
}
print("mode,scene,lut_bias_ev,L_p50,L_p95,L_p98,p50_relative_18pct_ev,exposure_change_ev,residual_ev")
for mode in [AEInputMode.hlg, .appleLog] {
    for (name, scene, bias) in scenes {
        var scale = 1.0, previousStep = 0.0
        for _ in 0..<400 {
            let error = AEMeter.s9Error(scaled(scene, scale), mode: mode, biasEV: bias)
            let step = AEMeter.smoothStep(error, dt: 1 / 30)
            require(previousStep * step >= 0, "no closed-loop sign reversal")
            if step != 0 { previousStep = step }
            scale *= exp2(step)
        }
        let l = scaled(scene, scale)
        let residual = AEMeter.s9Error(l, mode: mode, biasEV: bias)
        require(abs(residual) < 0.03, "closed-loop convergence")
        print("\(mode),\(name),\(bias),\(l.p50),\(l.p95),\(l.p98),\(log2(l.p50 / 0.18)),\(log2(scale)),\(residual)")
    }
}
print("production Swift S9 integration PASS; vintage LUT bias EV=\(lutBias)")
