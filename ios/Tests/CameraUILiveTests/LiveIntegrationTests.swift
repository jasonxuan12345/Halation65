import XCTest
import CoreMedia
import AVFoundation
@testable import Halation65UI

final class LiveIntegrationTests: XCTestCase {
    private func neutralRecipe(mode: AEInputMode) -> H65ColorRecipe {
        var controls = CameraColorControls()
        controls.baseOpacity = 0; controls.lookOpacity = 0; controls.neutralRec709 = true
        return M0LutStressRunner.colorRecipe(for: .init(revision: 0, serial: 0, mode: mode,
                                                       controls: controls, damp: 0, automatic: false))
    }

    func testNeutralRouteIsOptInAndPreservesLegacyM4Recipe() {
        let controls = CameraColorControls()
        XCTAssertFalse(controls.neutralRec709)
        for mode in AEInputMode.allCases {
            let legacy = M0LutStressRunner.colorRecipe(for: .init(revision: 0, serial: 0, mode: mode,
                                                                 controls: controls, damp: 0, automatic: false))
            let defaults = LutEngineBridge.defaultRecipe(mode: mode.rawValue)
            XCTAssertEqual(legacy.odtMode, defaults.odtMode)
            XCTAssertEqual(legacy.density, defaults.density)
            XCTAssertEqual(legacy.highlightDesaturation, defaults.highlightDesaturation)
            XCTAssertEqual(legacy.inverseSContrast, defaults.inverseSContrast)
            XCTAssertEqual(legacy.pathBMidGray, defaults.pathBMidGray)
            XCTAssertEqual(legacy.softKneeStart, defaults.softKneeStart)
            XCTAssertEqual(legacy.softKneeMaxLinear, defaults.softKneeMaxLinear)
            let neutral = neutralRecipe(mode: mode)
            XCTAssertEqual(neutral.odtMode, 0)
            XCTAssertEqual(neutral.baseOpacity, 0); XCTAssertEqual(neutral.lookOpacity, 0)
            XCTAssertEqual(neutral.density, 0); XCTAssertEqual(neutral.highlightDesaturation, 0)
        }
        let sdr = neutralRecipe(mode: .bt1886)
        XCTAssertEqual(sdr.inverseSContrast, 0)
        XCTAssertEqual(sdr.pathBMidGray, Float(pow(0.18, 1 / 2.4)), accuracy: 1e-7)
        XCTAssertEqual(sdr.softKneeStart, 0.96)
        XCTAssertEqual(sdr.softKneeMaxLinear, 1)
    }

    // Read the real FP16 bake payload at grid nodes. The reference below uses
    // independent transfer equations and the BT.2020 -> Rec.709 matrix.
    func testNeutralM1BakeMatchesRec709ForHLGAppleLogAndBT1886() {
        for mode in AEInputMode.allCases {
            let bridge = LutEngineBridge()
            let slot = bridge.reserveWriteSlot()
            XCTAssertGreaterThanOrEqual(slot, 0)
            guard slot >= 0 else { return }
            defer { bridge.cancelWrite() }
            XCTAssertEqual(bridge.bake(slot: slot, recipe: neutralRecipe(mode: mode)), 0)
            for input in [SIMD3<Double>(repeating: 0.5), SIMD3(0.5, 0.46875, 0.46875),
                          SIMD3(0.46875, 0.5, 0.46875), SIMD3(0.46875, 0.46875, 0.5)] {
                let expected = reference709(input, mode: mode)
                let actual = bakedNode(bridge, slot: slot, input: input)
                for channel in 0..<3 {
                    XCTAssertEqual(actual[channel], expected[channel], accuracy: 0.0006, "\(mode), \(input), channel \(channel)")
                }
            }
            if mode == .bt1886 {
                for input in [SIMD3<Double>(0.5, 0, 0), SIMD3(0, 0.5, 0), SIMD3(0, 0, 0.5)] {
                    let actual = bakedNode(bridge, slot: slot, input: input)
                    let expected = reference709(input, mode: mode)
                    for channel in 0..<3 { XCTAssertEqual(actual[channel], expected[channel], accuracy: 0.0006) }
                }
                // Gamma-2.4 0.48958 decodes to scene-linear 0.18, then the
                // Rec.709 OETF maps it to 0.40901 (not a signal identity).
                let signal = pow(0.18, 1 / 2.4)
                let grid = signal * 32
                let lo = floor(grid) / 32, hi = ceil(grid) / 32
                let low = bakedNode(bridge, slot: slot, input: SIMD3(repeating: lo))
                let high = bakedNode(bridge, slot: slot, input: SIMD3(repeating: hi))
                let actual = low + (high - low) * (grid - floor(grid))
                for channel in 0..<3 {
                    XCTAssertEqual(actual[channel], rec709OETF(0.18), accuracy: 0.0006)
                }
                XCTAssertEqual(pow((actual.x + 0.099) / 1.099, 1 / 0.45), 0.18, accuracy: 0.0006)
            }
        }
    }

    func testStandardRecipeDoesNotConsumeAEHeadroom() throws {
        let recipe = try XCTUnwrap(CameraRecipe.builtIns.first)
        XCTAssertEqual(recipe.name, "标准原色")
        XCTAssertEqual(LiveCapturePolicy.lutHeadroomBiasEV(base: nil, look: nil, grade: recipe.grade,
                         comparing: false, directory: FileManager.default.temporaryDirectory), 0)
    }

    func testNaturalSDRMatchesPureRec709() throws {
        for mode in AEInputMode.allCases {
            var controls = CameraColorControls()
            controls.baseOpacity = 0; controls.lookOpacity = 0; controls.naturalSDR = true
            func recipe(damp: Double = 0) -> H65ColorRecipe {
                M0LutStressRunner.colorRecipe(for: .init(revision: 0, serial: 0, mode: mode,
                    controls: controls, damp: damp, automatic: false))
            }
            let natural = recipe()
            XCTAssertEqual(natural.sdrReferenceExposureGain, 1)
            let bridge = LutEngineBridge()
            let slot = bridge.reserveWriteSlot()
            XCTAssertGreaterThanOrEqual(slot, 0)
            guard slot >= 0 else { continue }
            defer { bridge.cancelWrite() }
            XCTAssertEqual(bridge.bake(slot: slot, recipe: natural), 0)
            let input = SIMD3<Double>(repeating: 0.5)
            let output = bakedNode(bridge, slot: slot, input: input)
            let reference = reference709(input, mode: mode)
            XCTAssertEqual(output.x, reference.x, accuracy: 0.002)
            XCTAssertEqual(output.y, reference.y, accuracy: 0.002)
            XCTAssertEqual(output.z, reference.z, accuracy: 0.002)
            let warm = recipe(damp: 0.30)
            XCTAssertEqual(warm.whiteBalanceAB, 0)
            XCTAssertEqual(warm.whiteBalanceGM, 0)
            controls.neutralRec709 = true
            XCTAssertEqual(recipe().sdrReferenceExposureGain, 1, "Explicit neutral always wins")
            let neutralWarm = recipe(damp: 0.30)
            XCTAssertEqual(neutralWarm.whiteBalanceAB, 0)
            XCTAssertEqual(neutralWarm.whiteBalanceGM, 0)
            XCTAssertEqual(neutralWarm.sdrReferenceExposureGain, 1)
        }
    }

    func testPureLutOnlyDisablesPostLutEffectsAndScalesLinearly() throws {
        let base = try LiveBuiltinLUTs.cube(id: "fuji-standard")
        let look = try LiveBuiltinLUTs.cube(id: "fuji-classic-neg")
        let bridge = LutEngineBridge()
        XCTAssertEqual(bridge.loadCubes(base: base, baseName: "FujiStandard_VLog", look: look, lookName: "Rec709_FujiClassicNeg"), 0)
        let input = SIMD3<Double>(0.7, 0.4, 0.2)
        var outputs: [SIMD3<Double>] = []
        for opacity in [Float(0), 0.5, 1.0] {
            var controls = CameraColorControls()
            controls.pureLutOnly = true
            controls.baseOpacity = opacity
            controls.lookOpacity = 0
            let recipe = M0LutStressRunner.colorRecipe(for: .init(revision: 0, serial: 0, mode: .appleLog,
                controls: controls, damp: 0, automatic: false))
            XCTAssertEqual(recipe.odtMode, 0)
            XCTAssertEqual(recipe.density, 0)
            XCTAssertEqual(recipe.highlightDesaturation, 0)
            XCTAssertEqual(recipe.skinProtect, 0)
            XCTAssertEqual(recipe.sdrReferenceExposureGain, 1)
            let slot = bridge.reserveWriteSlot()
            XCTAssertGreaterThanOrEqual(slot, 0)
            defer { bridge.cancelWrite() }
            XCTAssertEqual(bridge.bake(slot: slot, recipe: recipe), 0)
            outputs.append(bakedNode(bridge, slot: slot, input: input))
        }
        func channelMaxDiff(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double {
            max(abs(a.x - b.x), abs(a.y - b.y), abs(a.z - b.z))
        }
        XCTAssertGreaterThan(channelMaxDiff(outputs[1], outputs[0]), 0.01)
        XCTAssertGreaterThan(channelMaxDiff(outputs[2], outputs[1]), 0.01)
        for channel in 0..<3 {
            let o0 = [outputs[0].x, outputs[0].y, outputs[0].z][channel]
            let o1 = [outputs[1].x, outputs[1].y, outputs[1].z][channel]
            let o2 = [outputs[2].x, outputs[2].y, outputs[2].z][channel]
            XCTAssertGreaterThanOrEqual(o1, min(o0, o2) - 1e-6)
            XCTAssertLessThanOrEqual(o1, max(o0, o2) + 1e-6)
        }
    }

    func testLivePhotoRecorderMuxAndNonBlockingSetActive() async throws {
        let recorder = LivePhotoRecorder()
        var before = CFAbsoluteTimeGetCurrent()
        recorder.setActive(true, fps: 30, audioEnabled: true)
        XCTAssertLessThan(CFAbsoluteTimeGetCurrent() - before, 0.5)
        before = CFAbsoluteTimeGetCurrent()
        recorder.setActive(false, fps: 30)
        XCTAssertLessThan(CFAbsoluteTimeGetCurrent() - before, 0.5)
#if targetEnvironment(simulator)
        throw XCTSkip("LivePhoto HEVC VTCompressionSession requires physical device")
#else
        recorder.setActive(true, fps: 30, audioEnabled: true)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let shutter = LivePhotoRingPolicy.preRollSeconds + 0.5
        let totalFrames = Int((shutter + LivePhotoRingPolicy.postRollSeconds + 0.5) * 30)
        let pcmTemplate = try M3Step3AudioValidation.makePCM()
        try await Task.detached(priority: .userInitiated) {
            for index in 0..<totalFrames {
                var buffer: CVPixelBuffer?
                var retries = 0
                while buffer == nil {
                    if retries >= (index == 0 ? 40 : 200) {
                        throw NSError(domain: "Halation65.LiveIntegrationTests", code: 1,
                                      userInfo: [NSLocalizedDescriptionKey: "acquirePixelBuffer timed out"])
                    }
                    buffer = recorder.acquirePixelBuffer()
                    if buffer == nil {
                        retries += 1
                        try await Task.sleep(nanoseconds: 5_000_000)
                    }
                }
                let pts = CMTime(seconds: Double(index) / 30.0, preferredTimescale: 600)
                recorder.appendVideo(buffer!, pts: pts, duration: CMTime(value: 1, timescale: 30))
                if index.isMultiple(of: 5) {
                    var timing = CMSampleTimingInfo(duration: CMTime(value: 480, timescale: 48_000),
                                                    presentationTimeStamp: pts, decodeTimeStamp: .invalid)
                    var retimed: CMSampleBuffer?
                    XCTAssertEqual(CMSampleBufferCreateCopyWithNewTiming(allocator: kCFAllocatorDefault,
                        sampleBuffer: pcmTemplate, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                        sampleBufferOut: &retimed), noErr)
                    recorder.appendAudio(retimed!)
                }
                try await Task.sleep(nanoseconds: 12_000_000)
            }
        }.value
        let url = try await recorder.capturePairedMovie(
            assetIdentifier: UUID().uuidString,
            shutterPTS: CMTime(seconds: shutter, preferredTimescale: 600),
            orientation: .landscapeLeft,
            directory: directory)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        XCTAssertGreaterThan(duration, 1.0)
        before = CFAbsoluteTimeGetCurrent()
        recorder.setActive(false, fps: 30)
        XCTAssertLessThan(CFAbsoluteTimeGetCurrent() - before, 0.05)
#endif
    }

    func testLivePhoto4x3CropUses1440By1080() {
        for orientation in RecordingOrientation.allCases {
            let full = StillPhotoEncoder.livePhotoCrop(
                xpan: false, orientation: orientation, sourceWidth: 1440, sourceHeight: 1080)
            XCTAssertEqual(full, CGRect(x: 0, y: 0, width: 1440, height: 1080))
            let crop = StillPhotoEncoder.livePhotoCrop(
                xpan: true, orientation: orientation, sourceWidth: 1440, sourceHeight: 1080)
            let portrait = orientation == .portrait || orientation == .portraitUpsideDown
            let width = portrait ? crop.height : crop.width
            let height = portrait ? crop.width : crop.height
            XCTAssertEqual(width / height, StillPhotoEncoder.xpanAspect, accuracy: 0.01)
            XCTAssertEqual(Int(crop.width) % 2, 0)
            XCTAssertEqual(Int(crop.height) % 2, 0)
            XCTAssertEqual(crop.midX, 720)
            XCTAssertEqual(crop.midY, 540)
        }
    }

    func testPhotoXPANFocusUses4x3NaturalAspect() {
        let base = FocusPoint(x: 0.5, y: 0.8)
        let portrait4x3 = LiveCapturePolicy.focusPoint(base, orientation: .portrait, xpan: true, naturalAspect: 3.0 / 4)
        let portrait169 = LiveCapturePolicy.focusPoint(base, orientation: .portrait, xpan: true)
        XCTAssertGreaterThan(portrait4x3.x, portrait169.x)
    }

    func testLivePhotoXPANCropMatchesRotatedStillInEveryOrientation() {
        for orientation in RecordingOrientation.allCases {
            let crop = StillPhotoEncoder.livePhotoCrop(xpan: true, orientation: orientation)
            let portrait = orientation == .portrait || orientation == .portraitUpsideDown
            let width = portrait ? crop.height : crop.width
            let height = portrait ? crop.width : crop.height
            XCTAssertEqual(width / height, StillPhotoEncoder.xpanAspect, accuracy: 0.004)
            XCTAssertEqual(Int(crop.width) % 2, 0)
            XCTAssertEqual(Int(crop.height) % 2, 0)
            XCTAssertEqual(crop.midX, 960)
            XCTAssertEqual(crop.midY, 540)
            let still = StillPhotoEncoder.cropRectForXPAN(width: portrait ? 1080 : 1920, height: portrait ? 1920 : 1080)
            XCTAssertLessThanOrEqual(abs(width - still.width), 1)
            XCTAssertLessThanOrEqual(abs(height - still.height), 1)
            XCTAssertEqual(StillPhotoEncoder.livePhotoCrop(xpan: false, orientation: orientation),
                           CGRect(x: 0, y: 0, width: 1920, height: 1080))
        }
    }

    private func bakedNode(_ bridge: LutEngineBridge, slot: Int, input: SIMD3<Double>) -> SIMD3<Double> {
        let index = (Int((input.z * 32).rounded()) * 33 * 33
                     + Int((input.y * 32).rounded()) * 33 + Int((input.x * 32).rounded())) * 4
        let bytes = bridge.bytes(forSlot: slot).assumingMemoryBound(to: UInt16.self)
        return SIMD3(Double(Float16(bitPattern: bytes[index])), Double(Float16(bitPattern: bytes[index + 1])),
                     Double(Float16(bitPattern: bytes[index + 2])))
    }

    private func rec709OETF(_ linear: Double) -> Double {
        linear < 0.018 ? 4.5 * max(0, linear) : 1.099 * pow(linear, 0.45) - 0.099
    }

    private func reference709(_ input: SIMD3<Double>, mode: AEInputMode) -> SIMD3<Double> {
        func inverseHLG(_ code: Double) -> Double {
            code <= 0.5 ? code * code / 3 : (exp((code - 0.55991073) / 0.17883277) + 0.28466892) / 12
        }
        func decode(_ code: Double) -> Double {
            switch mode {
            case .bt1886: return pow(code, 2.4)
            case .hlg: return inverseHLG(code) / inverseHLG(0.75)
            case .appleLog: return exp2((code - 0.69336945) / 0.08550479) - 0.00964052
            }
        }
        let rgb = SIMD3(decode(input.x), decode(input.y), decode(input.z))
        let linear: SIMD3<Double>
        if mode == .bt1886 { linear = rgb }
        else {
            linear = SIMD3(1.6604910021 * rgb.x - 0.5876411388 * rgb.y - 0.0728498633 * rgb.z,
                           -0.1245504745 * rgb.x + 1.1328998971 * rgb.y - 0.0083494226 * rgb.z,
                           -0.0181507634 * rgb.x - 0.1005788980 * rgb.y + 1.1187296614 * rgb.z)
        }
        // Samples stay below the preserved 0.75 linear highlight shoulder.
        XCTAssertGreaterThanOrEqual(min(linear.x, min(linear.y, linear.z)), 0)
        XCTAssertLessThan(max(linear.x, max(linear.y, linear.z)), 0.75)
        return SIMD3(rec709OETF(linear.x), rec709OETF(linear.y), rec709OETF(linear.z))
    }

    func testFocalLengthConversionAndInvalidFieldOfView() {
        XCTAssertEqual(LiveFocalLengthPolicy.equivalentFocalLengthMM(fieldOfView: 90), 18)
        for mm in [13, 24, 26, 48, 77, 120] {
            let fov = Float(2 * atan(18.0 / Double(mm)) * 180 / .pi)
            XCTAssertEqual(LiveFocalLengthPolicy.equivalentFocalLengthMM(fieldOfView: fov), mm)
        }
        for fov in [Float.zero, -1, 180, 181, .nan, .infinity, .leastNonzeroMagnitude] {
            XCTAssertNil(LiveFocalLengthPolicy.equivalentFocalLengthMM(fieldOfView: fov))
        }
    }

    func testPhysicalTelephotoRouteAndMainCameraCropZoom() throws {
        let lenses = [Self.physicalLens("ultra", type: .builtInUltraWideCamera, mm: 13),
                      Self.physicalLens("wide", type: .builtInWideAngleCamera, mm: 24),
                      Self.physicalLens("tele", type: .builtInTelephotoCamera, mm: 120)]
        let options = LiveFocalLengthPolicy.options(lenses: lenses, fps: 24, tier: .a, resolution: .uhd4k)
        XCTAssertEqual(options.map(\.focalLengthMM), [13, 24, 28, 35, 48, 120])
        let tele = try XCTUnwrap(options.first { $0.kind == .telephoto })
        XCTAssertEqual(tele.zoomFactor, 1)
        let route = try XCTUnwrap(LiveFocalLengthPolicy.route(kind: tele.kind, lenses: lenses,
                                                            fps: 24, tier: .a, resolution: .uhd4k))
        XCTAssertEqual(route.deviceID, "tele")
        XCTAssertEqual(route.tier, .a)
        for mm in [28, 35, 48] {
            let crop = try XCTUnwrap(options.first { $0.focalLengthMM == mm })
            XCTAssertEqual(crop.kind, .wide)
            XCTAssertEqual(crop.zoomFactor, Double(mm) / 24, accuracy: 1e-8)
            XCTAssertEqual(LiveFocalLengthPolicy.route(kind: crop.kind, lenses: lenses,
                fps: 24, tier: .a, resolution: .uhd4k)?.deviceID, "wide")
        }
        XCTAssertEqual(FocalLengthOption.defaultOption(in: options)?.focalLengthMM, 24)
        XCTAssertNil(LiveFocalLengthPolicy.route(kind: .telephoto, lenses: Array(lenses.prefix(2)),
                                                fps: 24, tier: .a, resolution: .uhd4k))
    }

    func testFocalOptionsFilterFormatTierFrontVirtualAndZoomLimits() {
        let wide = Self.physicalLens("wide", type: .builtInWideAngleCamera, mm: 26, maxZoom: 1.5)
        let tele = Self.physicalLens("tele", type: .builtInTelephotoCamera, mm: 77, tier: .b)
        let front = Self.physicalLens("front", type: .builtInWideAngleCamera, mm: 24, position: "front")
        let virtual = Self.physicalLens("virtual", type: .builtInTelephotoCamera, mm: 120, virtual: true)
        let lenses = [wide, tele, front, virtual]
        XCTAssertEqual(LiveFocalLengthPolicy.options(lenses: lenses, fps: 24, tier: .a,
                                                    resolution: .uhd4k).map(\.focalLengthMM), [26, 35])
        XCTAssertEqual(LiveFocalLengthPolicy.options(lenses: lenses, fps: 24, tier: .b,
                                                    resolution: .uhd4k).map(\.focalLengthMM), [77])
        XCTAssertTrue(LiveFocalLengthPolicy.options(lenses: lenses, fps: 60, tier: .a, resolution: .uhd4k).isEmpty)
        XCTAssertTrue(LiveFocalLengthPolicy.options(lenses: lenses, fps: 24, tier: .a, resolution: .fhd1080p).isEmpty)
    }

    func testCropNearPhysicalTelephotoIsDeduplicated() {
        let lenses = [Self.physicalLens("wide", type: .builtInWideAngleCamera, mm: 24),
                      Self.physicalLens("tele", type: .builtInTelephotoCamera, mm: 51)]
        let options = LiveFocalLengthPolicy.options(lenses: lenses, fps: 24, tier: .a, resolution: .uhd4k)
        XCTAssertEqual(options.map(\.focalLengthMM), [24, 28, 35, 51])
        XCTAssertEqual(options.last?.kind, .telephoto)
    }

    func testOptionsUseSelectedFormatFieldOfViewAndZoomLimit() throws {
        let wide4K = Self.physicalLens("wide", type: .builtInWideAngleCamera, mm: 24)
        var wide = wide4K
        var fullHD = Self.row(1, 1920, 1080, 24, .a)
        fullHD.videoFieldOfView = Float(2 * atan(18.0 / 26) * 180 / .pi)
        fullHD.maxZoomFactor = 1.5
        wide = LensCapability(id: wide.id, name: wide.name, type: wide.type, position: wide.position,
                              isVirtual: false, formats: wide.formats + [fullHD],
                              supportsCameraControl: false, error: nil)
        let options = LiveFocalLengthPolicy.options(lenses: [wide], fps: 24, tier: .a, resolution: .fhd1080p)
        XCTAssertEqual(options.map(\.focalLengthMM), [26, 35])
        XCTAssertEqual(try XCTUnwrap(options.last).zoomFactor, 35.0 / 26, accuracy: 1e-8)
        fullHD.videoFieldOfView = .nan
        let invalid = LensCapability(id: "invalid", name: "invalid", type: wide.type, position: "back",
                                     isVirtual: false, formats: [fullHD], supportsCameraControl: false, error: nil)
        XCTAssertTrue(LiveFocalLengthPolicy.options(lenses: [invalid], fps: 24, tier: .a, resolution: .fhd1080p).isEmpty)
    }

    private static func physicalLens(_ id: String, type: AVCaptureDevice.DeviceType, mm: Int,
                                     maxZoom: Double = 4, tier: CaptureTier = .a,
                                     position: String = "back", virtual: Bool = false) -> LensCapability {
        var format = row(0, 3840, 2160, 24, tier)
        format.videoFieldOfView = Float(2 * atan(18.0 / Double(mm)) * 180 / .pi)
        format.maxZoomFactor = maxZoom
        return LensCapability(id: id, name: id, type: type.rawValue, position: position, isVirtual: virtual,
                              formats: [format], supportsCameraControl: false, error: nil)
    }

    func testManualAndPriorityExposureRespectHardwareLimits() {
        let hw = AEHardwareLimits(minISO: 100, maxISO: 3200, minSeconds: 0.0001, maxSeconds: 1 / 24)
        let current = AEExposure(seconds: 1 / 50, iso: 200)
        var value = ExposureSettings()
        value.autoShutter = false; value.shutter = 120
        let shutterPriority = LiveCapturePolicy.exposure(value, hardware: hw, current: current)
        XCTAssertEqual(shutterPriority.limits.minSeconds, 1 / 120, accuracy: 1e-8)
        XCTAssertEqual(shutterPriority.limits.maxSeconds, 1 / 120, accuracy: 1e-8)
        XCTAssertEqual(shutterPriority.limits.minISO, 100)
        value.autoISO = false; value.iso = 6400
        let manual = LiveCapturePolicy.exposure(value, hardware: hw, current: current)
        XCTAssertEqual(manual.limits.minISO, 3200)
        XCTAssertEqual(manual.limits.maxISO, 3200)
        value.locked = true
        let locked = LiveCapturePolicy.exposure(value, hardware: hw, current: current)
        XCTAssertEqual(locked.initial.iso, current.iso)
        XCTAssertEqual(locked.initial.seconds, current.seconds)
    }

    func testPreviewFocusTransformsMatchShaderRotations() {
        let p = FocusPoint(x: 0.2, y: 0.7)
        XCTAssertEqual(LiveCapturePolicy.focusPoint(p, orientation: .landscapeLeft), p)
        let portrait = LiveCapturePolicy.focusPoint(p, orientation: .portrait)
        XCTAssertEqual(portrait.x, 0.7, accuracy: 1e-8)
        XCTAssertEqual(portrait.y, 0.8, accuracy: 1e-8)
        XCTAssertEqual(LiveCapturePolicy.orientationRotation(.portrait), 1)
        XCTAssertEqual(LiveCapturePolicy.orientationRotation(.landscapeLeft), 0)
    }

    func testNativeAutoExposurePolicyCoversAllExposureModes() {
        for autoShutter in [false, true] { for autoISO in [false, true] { for locked in [false, true] {
            var settings = ExposureSettings()
            settings.autoShutter = autoShutter; settings.autoISO = autoISO; settings.locked = locked
            XCTAssertFalse(LiveCapturePolicy.usesNativeAutoExposure(settings))
            XCTAssertEqual(LiveCapturePolicy.usesNativeAutoExposure(settings, isStandardNaturalColor: true),
                           autoShutter && autoISO && !locked)
            let shouldLock = locked || (!autoShutter && !autoISO)
            XCTAssertEqual(LiveCapturePolicy.shouldLockExposureDuringRecording(settings), shouldLock)
            let ae = ExposureAEController()
            ae.setActive(true)
            ae.setRecordingLocksExposure(LiveCapturePolicy.shouldLockExposureDuringRecording(settings))
            ae.setRecording(true)
            XCTAssertEqual(ae.frameContext == nil, shouldLock)
        } } }
    }

    func testTapMeterUsesMappedImagePointAndGlobalHighlightGuard() {
        let mapped = LiveCapturePolicy.focusPoint(.init(x: 0.2, y: 0.7), orientation: .portrait, xpan: true)
        let ae = ExposureAEController()
        ae.setActive(true)
        ae.setMeteringPoint(.init(x: mapped.x, y: mapped.y))
        XCTAssertEqual(ae.frameContext?.meteringPoint, AEMeteringPoint(x: mapped.x, y: mapped.y))
        let scene = AELinearPercentiles(p25: 0.1, p50: 0.18, p75: 0.23, p95: 0.5, p98: 0.7, p99: 5)
        let global = AEMeter.s9Error(scene, mode: .hlg)
        let spot = AEMeter.s9Error(scene, mode: .hlg, spotMean: 0.08)
        XCTAssertGreaterThan(spot, global)
        let bright = AELinearPercentiles(p25: 0.1, p50: 0.18, p75: 0.23, p95: 5, p98: 10, p99: 20)
        XCTAssertLessThan(AEMeter.s9Error(bright, mode: .hlg, spotMean: 0.08), spot)
        ae.setMeteringPoint(nil)
        XCTAssertNil(ae.frameContext?.meteringPoint)
    }

    func testRecordingAutoHistogramReachesHardwareSink() async throws {
        let ae = ExposureAEController()
        ae.setActive(true)
        ae.setRecordingLocksExposure(false)
        ae.configure(mode: .hlg, fps: 30,
            limits: .init(minISO: 25, maxISO: 1600, minSeconds: 1/10000, maxSeconds: 1/30),
            initial: .init(seconds: 1/50, iso: 100))
        ae.setRecording(true)
        let applied = expectation(description: "S9 setter receives a live recording target")
        ae.apply = { [weak ae] target, context, completion in
            XCTAssertTrue(context.recording)
            XCTAssertTrue(ae?.claimHardwareTarget(target, context: context) == true)
            completion(true, .invalid)
            applied.fulfill()
        }
        var counts = [UInt32](repeating: 0, count: 256)
        counts[40] = 100
        ae.submit(counts: counts, pts: CMTime(value: 1, timescale: 30), context: try XCTUnwrap(ae.frameContext))
        await fulfillment(of: [applied], timeout: 1)
        XCTAssertGreaterThan(try XCTUnwrap(ae.lastCommittedExposure).iso, 100)
    }

    func testMatrixMeteringWeightsCenterAndTrimsOutliers() throws {
        var grid = [SIMD4<Float>]()
        let centerY: Float = 0.04
        let cornerLinear = centerY * exp2(4)
        for y in 0..<18 {
            for x in 0..<32 {
                let corner = (x < 5 || x >= 27) && (y < 4 || y >= 14)
                let yLuma = corner ? cornerLinear : centerY
                grid.append(SIMD4<Float>(yLuma, yLuma, yLuma, corner ? 0.99 : 0.4))
            }
        }
        let result = try XCTUnwrap(AEMatrixMeter.evaluate(grid: grid))
        var sumY = 0.0, count = 0.0
        for cell in grid {
            let y = 0.2126729 * Double(cell.x) + 0.7151522 * Double(cell.y) + 0.0721750 * Double(cell.z)
            guard y > 1e-6 else { continue }
            sumY += y; count += 1
        }
        let linearMean = sumY / count
        XCTAssertLessThan(result.matrixLogY, log2(linearMean) - 1.0)
        XCTAssertLessThan(result.matrixLogY, log2(Double(centerY)) + 0.25)
    }

    func testEV100AdaptiveTargetLowersDimRoomAndPreservesDaylightAndFaces() {
        XCTAssertEqual(AEMeter.evAdaptiveBiasEV(sceneEV100: 12), 0, accuracy: 1e-10)
        let dimBias = AEMeter.evAdaptiveBiasEV(sceneEV100: 3.5)
        XCTAssertGreaterThan(dimBias, -0.45)
        XCTAssertLessThan(dimBias, -0.20)
        let dimWithFace = AEMeter.evAdaptiveBiasEV(sceneEV100: 3.5, faceWeight: 0.78)
        XCTAssertGreaterThan(dimWithFace, dimBias)
        XCTAssertEqual(dimWithFace, dimBias * (1.0 - 0.85 * 0.78), accuracy: 0.02)
    }

    func testAEHysteresisEntryExitAndSustainedDrift() {
        var gate = AEHysteresisGate()
        let t0 = 100.0
        XCTAssertFalse(gate.shouldAdjust(errorEV: 0.10, now: t0, recording: false))
        XCTAssertTrue(gate.shouldAdjust(errorEV: 0.16, now: t0 + 0.01, recording: false))
        gate.reset()
        XCTAssertTrue(gate.shouldAdjust(errorEV: 0.22, now: t0, recording: true))
        XCTAssertTrue(gate.shouldAdjust(errorEV: 0.05, now: t0 + 0.02, recording: true))
        XCTAssertFalse(gate.shouldAdjust(errorEV: 0.03, now: t0 + 0.04, recording: true))
        gate.reset()
        XCTAssertFalse(gate.shouldAdjust(errorEV: 0.12, now: t0, recording: false))
        XCTAssertFalse(gate.shouldAdjust(errorEV: 0.12, now: t0 + 0.5, recording: false))
        XCTAssertTrue(gate.shouldAdjust(errorEV: 0.12, now: t0 + 1.21, recording: false))
    }

    func testFacePriorityMeteringBacklightAndHold() throws {
        var grid = [SIMD4<Float>](repeating: SIMD4<Float>(0.55, 0.55, 0.55, 0.5), count: 576)
        func fillRect(_ box: AEFaceBox, y: Float, signal: Float) {
            for row in 0..<18 {
                for col in 0..<32 {
                    let u = (Double(col) + 0.5) / 32, v = (Double(row) + 0.5) / 18
                    guard u >= box.x, u <= box.x + box.width, v >= box.y, v <= box.y + box.height else { continue }
                    grid[row * 32 + col] = SIMD4<Float>(y, y, y, signal)
                }
            }
        }
        let tiny = AEFaceBox(id: 2, x: 0.02, y: 0.02, width: 0.04, height: 0.04)
        let primary = AEFaceBox(id: 1, x: 0.34, y: 0.30, width: 0.30, height: 0.34)
        fillRect(tiny, y: 0.04, signal: 0.4)
        fillRect(primary, y: 0.05, signal: 0.35)
        let mat = try XCTUnwrap(AEMatrixMeter.evaluate(grid: grid, faces: [tiny, primary]))
        XCTAssertEqual(mat.trackedFaceID, 1)
        XCTAssertGreaterThan(mat.faceWeight, 0.35)

        let scene = AELinearPercentiles(p25: 0.45, p50: 0.50, p75: 0.55, p95: 0.85, p98: 0.92, p99: 1.0)
        let matrixLogY = mat.matrixLogY
        let withFace = AEMeter.s9Error(scene, mode: .hlg, matrixLogY: matrixLogY,
            faceLogY: mat.faceLogY, faceWeight: mat.faceWeight, sceneEV100: 10)
        let withoutFace = AEMeter.s9Error(scene, mode: .hlg, matrixLogY: matrixLogY, sceneEV100: 10)
        XCTAssertGreaterThan(withFace, withoutFace)
        let spotOverride = AEMeter.s9Error(scene, mode: .hlg, spotMean: 0.12, matrixLogY: matrixLogY,
            faceLogY: mat.faceLogY, faceWeight: mat.faceWeight, sceneEV100: 10)
        XCTAssertNotEqual(spotOverride, withFace)

        var tracker = AEFaceTracker()
        var state: (faceLogY: Double?, weight: Double, justAcquired: Bool)!
        for step in 0..<8 {
            state = tracker.update(faceLogY: mat.faceLogY, rawWeight: mat.faceWeight, faceID: 1,
                                   now: 1.0 + Double(step) * 0.1)
        }
        let acquiredWeight = state.weight
        XCTAssertGreaterThan(acquiredWeight, 0.5)
        state = tracker.update(faceLogY: nil, rawWeight: 0, faceID: nil, now: 2.0)
        XCTAssertEqual(state.weight, acquiredWeight, accuracy: 1e-9)
        for t in [2.5, 3.0, 3.5] {
            state = tracker.update(faceLogY: nil, rawWeight: 0, faceID: nil, now: t)
        }
        XCTAssertLessThan(state.weight, 0.15)
    }

    func testAEMeterSmoothStepDeadbandAndClamp() {
        XCTAssertEqual(AEMeter.smoothStep(0.029, dt: 1 / 30), 0)
        XCTAssertEqual(AEMeter.smoothStep(-0.029, dt: 1 / 30), 0)
        XCTAssertLessThanOrEqual(AEMeter.smoothStep(4, dt: 1 / 30), 4.0 / 30.0 + 1e-9)
        XCTAssertGreaterThanOrEqual(AEMeter.smoothStep(-4, dt: 1 / 30), -(4.0 / 30.0 + 1e-9))
        XCTAssertLessThanOrEqual(AEMeter.smoothStep(4, dt: 0.2), 0.50)
        XCTAssertLessThanOrEqual(AEMeter.smoothStep(0.3, dt: 1 / 30), 2.2 / 30.0 + 1e-9)
        XCTAssertEqual(AEMeter.smoothStep(.nan, dt: 1 / 30), 0)
    }

    func testFujiStandardHeadroomAndComparison() throws {
        let recipe = try XCTUnwrap(CameraRecipe.builtIns.first { $0.name == "富士标准" })
        let base = try XCTUnwrap(LUTEntry.builtIns.first { $0.id == recipe.grade.baseID })
        let directory = FileManager.default.temporaryDirectory
        let bias = LiveCapturePolicy.lutHeadroomBiasEV(base: base, look: nil, grade: recipe.grade,
                                                     comparing: false, directory: directory)
        XCTAssertGreaterThanOrEqual(bias, -0.45)
        XCTAssertLessThan(bias, 0.01)
        XCTAssertEqual(LiveCapturePolicy.lutHeadroomBiasEV(base: base, look: nil, grade: recipe.grade,
                                                        comparing: true, directory: directory), 0)
        var disabled = recipe.grade
        disabled.baseStrength = 0; disabled.lookStrength = 0; disabled.halation = 0
        XCTAssertEqual(LiveCapturePolicy.lutHeadroomBiasEV(base: base, look: nil, grade: disabled,
                                                        comparing: false, directory: directory), 0)
    }

    func testImportedLUTHeadroomUsesStrengthsAndDomain() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        // Domain [0,2] with output 3*index/16 maps an input to 1.5*input.
        var cube = "LUT_3D_SIZE 17\nDOMAIN_MIN 0 0 0\nDOMAIN_MAX 2 2 2\n"
        for b in 0..<17 { for g in 0..<17 { for r in 0..<17 {
            cube += "\(Double(r) * 3 / 16) \(Double(g) * 3 / 16) \(Double(b) * 3 / 16)\n"
        } } }
        try Data(cube.utf8).write(to: directory.appendingPathComponent("lift.cube"))
        let entry = LUTEntry(id: "lift", name: "Lift", slot: .look, fileName: "lift.cube")
        var grade = GradeSettings()
        grade.halation = 0; grade.lookStrength = 0.5
        let bias = LiveCapturePolicy.lutHeadroomBiasEV(base: nil, look: entry, grade: grade,
                                                     comparing: false, directory: directory)
        XCTAssertEqual(bias, -log2(1.25), accuracy: 1e-8)
        grade.baseStrength = 0.5
        XCTAssertEqual(LiveCapturePolicy.lutHeadroomBiasEV(base: entry, look: entry, grade: grade,
                                                        comparing: false, directory: directory), -0.45)
        grade.lookStrength = 0; grade.baseStrength = 0; grade.halation = 0.48
        XCTAssertEqual(LiveCapturePolicy.lutHeadroomBiasEV(base: entry, look: entry, grade: grade,
                                                        comparing: false, directory: directory), -0.12, accuracy: 1e-8)
    }

    func testTechnicalLogBaseDoesNotConsumeDisplayHeadroom() throws {
        let text = S9AEFixtures.technicalLogBaseCube
        let cube = try CubeLUTImporter.parseCube(text)
        XCTAssertTrue(cube.isTechnicalLogBase)
        XCTAssertEqual(try CubeLUTImporter.parse(text).isTechnicalLogBase, cube.isTechnicalLogBase)
        XCTAssertGreaterThan(cube.sample(SIMD3(repeating: 0.50)).x, 0.60)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data(text.utf8).write(to: directory.appendingPathComponent("technical.cube"))
        // Classify the cube contents rather than relying on entry metadata.
        let base = LUTEntry(id: "technical", name: "Technical Base", slot: .base, fileName: "technical.cube")
        let look = LUTEntry(id: "fuji-classic-neg", name: "Fuji Classic Neg", slot: .look,
                            fileName: "fuji-classic-neg.cube")
        try LiveBuiltinLUTs.cube(id: "fuji-classic-neg").write(to: directory.appendingPathComponent("fuji-classic-neg.cube"))
        var grade = GradeSettings()
        grade.baseStrength = 1; grade.lookStrength = 1.0
        grade.halation = 0
        XCTAssertEqual(LiveCapturePolicy.lutHeadroomBiasEV(base: base, look: nil, grade: grade,
                                                        comparing: false, directory: directory), 0)
        for halation in [0.0, 0.48] {
            grade.halation = halation
            let lookOnly = LiveCapturePolicy.lutHeadroomBiasEV(base: nil, look: look, grade: grade,
                                                             comparing: false, directory: directory)
            XCTAssertLessThan(lookOnly, 0)
            XCTAssertEqual(LiveCapturePolicy.lutHeadroomBiasEV(base: base, look: look, grade: grade,
                                                            comparing: false, directory: directory), lookOnly, accuracy: 1e-10)
            XCTAssertEqual(LiveCapturePolicy.lutHeadroomBiasEV(base: base, look: look, grade: grade,
                                                            comparing: true, directory: directory), 0)
        }
        XCTAssertEqual(LiveCapturePolicy.lutHeadroomBiasEV(base: base, look: nil, grade: grade,
                                                        comparing: false, directory: directory), -0.12, accuracy: 1e-10)
    }

    func testControllerAppliesAndClampsLUTBiasWithoutChangingUserBias() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let telemetry = M4TelemetryRecorder(directory: directory)
        let ae = ExposureAEController()
        ae.telemetry = telemetry
        ae.smoothMode = true
        ae.setActive(true)
        let context = ae.configure(mode: .hlg, fps: 30,
            limits: AEHardwareLimits(minISO: 25, maxISO: 1600, minSeconds: 1 / 10000, maxSeconds: 1 / 30),
            initial: AEExposure(seconds: 1 / 50, iso: 100))
        var counts = [UInt32](repeating: 0, count: 256)
        counts[96] = 80; counts[150] = 15; counts[180] = 5
        ae.setUserExposureBiasEV(0.1)
        var baseline: Double?
        for (index, pair) in [(0.0, 0.0), (-0.3, -0.3), (-2.0, -0.8), (2.0, 1.0), (Double.nan, 0.0)].enumerated() {
            ae.setLutHeadroomBiasEV(pair.0)
            ae.submit(counts: counts, pts: CMTime(value: Int64(index + 1), timescale: 30), context: context)
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in ae.controlQueue.async { c.resume() } }
            let exported = try await telemetry.export(to: directory.appendingPathComponent("exports"))
            let lines = try String(contentsOf: exported, encoding: .utf8).split(whereSeparator: \.isNewline)
            let fields = try XCTUnwrap(lines.last).split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            func value(_ key: String) -> Double {
                Double(fields[M4TelemetryRow.columns.firstIndex(of: key)!])!
            }
            XCTAssertEqual(value("lutBiasEV"), pair.1, accuracy: 1e-5)
            XCTAssertEqual(value("userExposureBiasEV"), 0.1, accuracy: 1e-5)
            let error = value("deltaEV")
            if index == 0 { baseline = error }
            XCTAssertEqual(error, try XCTUnwrap(baseline) - pair.1, accuracy: 1e-5)
            if pair.1 > 0 { XCTAssertLessThan(error, try XCTUnwrap(baseline)) }
        }
    }

    func testAEMeterSmoothStepConvergesWithoutOvershoot() {
        var error = 4.0
        var previous = error
        for _ in 0..<45 {
            let step = AEMeter.smoothStep(error, dt: 1.0 / 30.0)
            XCTAssertLessThanOrEqual(abs(step), 4.0 / 30.0 + 1e-9)
            error -= step
            XCTAssertGreaterThanOrEqual(error, 0)
            XCTAssertLessThanOrEqual(error, previous)
            previous = error
        }
        XCTAssertLessThan(abs(error), 0.05)
    }

    func testBuiltInRecipesAreRealCubesAcceptedByM1() throws {
        let bridge = LutEngineBridge()
        for entry in LUTEntry.builtIns {
            let data = try LiveBuiltinLUTs.cube(id: entry.id)
            let parsed = try CubeLUTImporter.parse(String(decoding: data, as: UTF8.self))
            XCTAssertEqual(parsed.size, 33, "Expected 33^3 cube for \(entry.id)")
            if entry.slot == .base {
                XCTAssertTrue(parsed.isTechnicalLogBase, "Built-in base \(entry.id) is V-Log domain")
            } else {
                XCTAssertFalse(parsed.isTechnicalLogBase, "Built-in look \(entry.id) is Rec.709 domain")
            }
        }
        let base = try LiveBuiltinLUTs.cube(id: "lumix-standard")
        let look = try LiveBuiltinLUTs.cube(id: "fuji-classic-neg")
        XCTAssertEqual(bridge.loadCubes(base: base, baseName: "LumixStandard_VLog", look: look, lookName: "Rec709_FujiClassicNeg"), 0)
        let slot = bridge.reserveWriteSlot()
        XCTAssertGreaterThanOrEqual(slot, 0)
        XCTAssertEqual(bridge.bake(slot: slot, recipe: LutEngineBridge.defaultRecipe(mode: 2)), 0)
        bridge.cancelWrite()
    }

    func testCinemaAWBPlanckianAndD65Neutral() throws {
        for cct in [3200.0, 5500.0] {
            let uv = CinemaAWBEstimator.planckianUV(cct: cct)
            let (fitCCT, _) = CinemaAWBEstimator.cctAndDuv(u: uv.u, v: uv.v)
            XCTAssertEqual(fitCCT, cct, accuracy: 15)
        }
        let d65UV = CinemaAWBEstimator.uvFromLinearRec709(r: 1, g: 1, b: 1)
        let (d65CCT, d65Duv) = CinemaAWBEstimator.cctAndDuv(u: d65UV.u, v: d65UV.v)
        XCTAssertEqual(d65CCT, CinemaAWBEstimator.d65CCT, accuracy: 25)
        XCTAssertEqual(d65Duv, CinemaAWBEstimator.d65Duv, accuracy: 0.001)

        let cell = SIMD4<Float>(0.5, 0.5, 0.5, 0.5)
        let grid = [SIMD4<Float>](repeating: cell, count: CinemaAWBEstimator.gridWidth * CinemaAWBEstimator.gridHeight)
        let residual = try XCTUnwrap(CinemaAWBEstimator.estimateResidual(grid: grid))
        XCTAssertLessThan(abs(residual.deltaMired), 2)
        XCTAssertLessThan(abs(residual.deltaDuv), 0.001)
        let stepped = CinemaAWBEstimator.step(currentTemp: 5500, currentTint: 0, residual: residual, sceneEV100: 8.0)
        XCTAssertFalse(stepped.applied)
    }

    func testCinemaAWBRejectsGreenWallAndCancelsGreenCast() throws {
        var grid = [SIMD4<Float>](repeating: .zero, count: CinemaAWBEstimator.gridWidth * CinemaAWBEstimator.gridHeight)
        let olive = SIMD4<Float>(0.10, 0.22, 0.07, 0.40)
        let wall = SIMD4<Float>(0.44, 0.52, 0.42, 0.55)
        let total = grid.count
        let oliveCount = total * 70 / 100
        for index in 0..<total { grid[index] = index < oliveCount ? olive : wall }
        let res = try XCTUnwrap(CinemaAWBEstimator.estimateResidual(grid: grid))
        XCTAssertGreaterThan(res.deltaDuv, 0)
        let stepped = CinemaAWBEstimator.step(currentTemp: 4000, currentTint: 0, residual: res, sceneEV100: 5.5)
        XCTAssertGreaterThan(stepped.tint, 0)
        XCTAssertGreaterThanOrEqual(stepped.tint, -4)
        XCTAssertLessThanOrEqual(stepped.tint, 24)
    }

    func testCinemaAWBPreservesIndoorWarmthVersusDaylight() {
        let r = 0.62, g = 0.48, b = 0.30
        let normR = r / g, normB = b / g
        let uv = CinemaAWBEstimator.uvFromLinearRec709(r: normR, g: 1.0, b: normB)
        let (cctRes, duvRes) = CinemaAWBEstimator.cctAndDuv(u: uv.u, v: uv.v)
        let residual = CinemaAWBEstimator.Residual(
            r: normR, g: 1.0, b: normB,
            deltaMired: (1_000_000.0 / cctRes) - CinemaAWBEstimator.d65Mired,
            deltaDuv: duvRes - CinemaAWBEstimator.d65Duv,
            confidence: 0.8, grayCellCount: 48, keepWarmRatio: 0.26)
        let indoor = CinemaAWBEstimator.step(currentTemp: 3600, currentTint: 0, residual: residual, sceneEV100: 5.5)
        let daylight = CinemaAWBEstimator.step(currentTemp: 3600, currentTint: 0, residual: residual, sceneEV100: 11.0)
        XCTAssertTrue(indoor.applied)
        XCTAssertLessThan(indoor.temperature, 3600)
        XCTAssertLessThan(indoor.temperature, daylight.temperature)
    }

    func testSmoothAERampProducesSmallPerFrameSteps() {
        for dt in [1.0 / 30.0, 1.0 / 60.0] {
            var error = 1.5
            var previous = error
            for _ in 0..<30 {
                let step = AEMeter.smoothStep(error, dt: dt, recording: true)
                XCTAssertLessThanOrEqual(abs(step), 0.065 + 1e-9)
                error -= step
                XCTAssertGreaterThanOrEqual(error, 0)
                XCTAssertLessThanOrEqual(error, previous)
                previous = error
            }
        }
    }

    @MainActor func testHardwareReadbackDoesNotModifySavedColorRecipe() {
        let ui = CameraUIModel(transport: MockCameraTransport(),
            storageDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let grade = ui.grade
        ui.receive(.hardwareReadout(shutter: 100, iso: 400, temperature: 3200))
        XCTAssertEqual(ui.grade, grade)
        XCTAssertFalse(ui.isRecipeModified)
        XCTAssertEqual(ui.telemetry.actualTemperature, 3200)
    }

    func testDeviceTierPolicyPrefersUnbinnedWider1080pFormat() {
        let lens = Self.lens(formats: [
            Self.row(0, 1920, 1080, 30, .a, isVideoBinned: true, videoFieldOfView: 1.0),
            Self.row(1, 1920, 1080, 30, .a, isVideoBinned: false, videoFieldOfView: 0.9)
        ])
        XCTAssertEqual(DeviceTierPolicy.select(lens: lens, fps: 30, requested: .a, resolution: .fhd1080p)?.formatIndex, 1)
        let twinUnbinned = Self.lens(formats: [
            Self.row(0, 1920, 1080, 30, .a, isVideoBinned: false, videoFieldOfView: 0.8),
            Self.row(1, 1920, 1080, 30, .a, isVideoBinned: false, videoFieldOfView: 1.1)
        ])
        XCTAssertEqual(DeviceTierPolicy.select(lens: twinUnbinned, fps: 30, requested: .a, resolution: .fhd1080p)?.formatIndex, 1)
    }

    func testDeviceTierPolicySelectsNative1080pAndFallsBackWithoutPicking4K() {
        let lens = Self.lens(formats: [
            Self.row(0, 3840, 2160, 24, .s), Self.row(1, 3840, 2160, 24, .a), Self.row(2, 3840, 2160, 24, .b),
            Self.row(3, 1920, 1080, 24, .a), Self.row(4, 1920, 1080, 24, .b),
            Self.row(5, 1920, 1080, 30, .a), Self.row(6, 1920, 1080, 30, .b)
        ])
        let fourK = DeviceTierPolicy.select(lens: lens, fps: 24, requested: .s, resolution: .uhd4k)
        XCTAssertEqual(fourK?.tier, .s)
        XCTAssertEqual(fourK?.width, Int32(3840))
        XCTAssertEqual(fourK?.height, Int32(2160))
        XCTAssertEqual(fourK?.resolution, .uhd4k)
        XCTAssertNil(DeviceTierPolicy.select(lens: lens, fps: 24, requested: .s, resolution: .fhd1080p))
        let hlg = DeviceTierPolicy.select(lens: lens, fps: 24, resolution: .fhd1080p)
        XCTAssertEqual(hlg?.tier, .a)
        XCTAssertEqual(hlg?.width, Int32(1920))
        XCTAssertEqual(hlg?.height, Int32(1080))
        XCTAssertEqual(hlg?.resolution, .fhd1080p)
        XCTAssertEqual(DeviceTierPolicy.select(lens: lens, fps: 24, requested: .b, resolution: .fhd1080p)?.tier, .b)
        XCTAssertNil(DeviceTierPolicy.select(lens: lens, fps: 60, resolution: .fhd1080p))
        let sdrOnly = Self.lens(formats: [Self.row(0, 1920, 1080, 30, .b)])
        XCTAssertEqual(DeviceTierPolicy.select(lens: sdrOnly, fps: 30, requested: .s, resolution: .fhd1080p), nil)
        XCTAssertNil(DeviceTierPolicy.select(lens: sdrOnly, fps: 30, resolution: .fhd1080p))
        XCTAssertEqual(DeviceTierPolicy.select(lens: sdrOnly, fps: 30, requested: .b, resolution: .fhd1080p)?.tier, .b)
        XCTAssertNil(DeviceTierPolicy.select(lens: sdrOnly, fps: 30, resolution: .uhd4k))
    }

    func testXPANCropRectFor4KAndPortrait() {
        let landscape = StillPhotoEncoder.cropRectForXPAN(width: 3840, height: 2160)
        XCTAssertEqual(landscape.minX, 0)
        XCTAssertEqual(landscape.width, 3840)
        XCTAssertGreaterThanOrEqual(landscape.minY, 0)
        XCTAssertLessThanOrEqual(landscape.maxY, 2160)
        XCTAssertEqual(landscape.minX, landscape.minX.rounded())
        XCTAssertEqual(landscape.minY, landscape.minY.rounded())
        XCTAssertEqual(landscape.width, landscape.width.rounded())
        XCTAssertEqual(landscape.height, landscape.height.rounded())
        XCTAssertEqual(landscape.width / landscape.height, 2.39, accuracy: 0.01)

        let portrait = StillPhotoEncoder.cropRectForXPAN(width: 2160, height: 3840)
        XCTAssertEqual(portrait.minX, 0)
        XCTAssertEqual(portrait.width, 2160)
        XCTAssertGreaterThanOrEqual(portrait.minY, 0)
        XCTAssertLessThanOrEqual(portrait.maxY, 3840)
        XCTAssertEqual(portrait.minX, portrait.minX.rounded())
        XCTAssertEqual(portrait.minY, portrait.minY.rounded())
        XCTAssertEqual(portrait.width, portrait.width.rounded())
        XCTAssertEqual(portrait.height, portrait.height.rounded())
        XCTAssertEqual(portrait.width / portrait.height, 2.39, accuracy: 0.01)
    }

    func testLivePhotoRingTrimsToIDR() {
        let samples: [(pts: Double, isIDR: Bool)] = [
            (0.0, true), (0.5, false), (1.0, true), (1.5, false), (2.0, true), (2.5, false)
        ]
        XCTAssertEqual(LivePhotoRingPolicy.trimToKeyFrame(samples, cutoff: 1.8), 2)
        XCTAssertEqual(LivePhotoRingPolicy.trimToKeyFrame(samples, cutoff: 0.2), 0)
        XCTAssertEqual(LivePhotoRingPolicy.trimToKeyFrame(samples, cutoff: -1), 0)
        let none: [(pts: Double, isIDR: Bool)] = [(0.0, false), (0.5, false)]
        XCTAssertNil(LivePhotoRingPolicy.trimToKeyFrame(none, cutoff: 1.0))
    }

    private static func lens(formats: [FormatCapability]) -> LensCapability {
        LensCapability(id: "wide", name: "Wide", type: "wide", position: "back",
                       isVirtual: false, formats: formats, supportsCameraControl: false, error: nil)
    }

    private static func row(_ index: Int, _ width: Int32, _ height: Int32, _ fps: Int, _ tier: CaptureTier,
                            supported: Bool = true, isVideoBinned: Bool = false,
                            videoFieldOfView: Float = 0, standardStabilization: Bool = true) -> FormatCapability {
        FormatCapability(formatIndex: index, nativeSubtype: "x420", width: width, height: height, fps: fps,
                         colorSpace: tier.rawValue, outputPixelFormats: supported ? [tier.pixelFormat] : [],
                         outputPixelFormatNames: [], standardStabilization: standardStabilization,
                         error: supported ? nil : "colorSpace unsupported",
                         videoFieldOfView: videoFieldOfView, isVideoBinned: isVideoBinned)
    }

    func testFrontFocalOptionsAndRoute() throws {
        let front = Self.physicalLens("front", type: .builtInWideAngleCamera, mm: 23, position: "front")
        let options = LiveFocalLengthPolicy.options(lenses: [front], fps: 24, tier: .a, resolution: .uhd4k,
                                                    position: "front")
        XCTAssertEqual(options.count, 1)
        XCTAssertEqual(options[0].kind, LensKind.front)
        XCTAssertEqual(options[0].focalLengthMM, 23)
        let route = try XCTUnwrap(LiveFocalLengthPolicy.route(kind: .front, lenses: [front], fps: 24,
                                                              tier: .a, resolution: .uhd4k))
        XCTAssertEqual(route.deviceID, "front")
    }

    func testLiveCaptureRouteAttemptsNeverCrossResolution() {
        var prefs = CameraPreferences()
        prefs.resolution = "1080p"
        prefs.frameRate = 60
        let grade = GradeSettings()
        let attempts1080 = LiveCapturePolicy.captureRouteAttempts(captureMode: .video, grade: grade,
                                                                  preferences: prefs, requestedTier: .a, front: false)
        XCTAssertFalse(attempts1080.isEmpty)
        XCTAssertTrue(attempts1080.allSatisfy { $0.resolution == .fhd1080p })
        XCTAssertFalse(attempts1080.contains { $0.resolution == .uhd4k })
        prefs.resolution = "4K"
        let attempts4K = LiveCapturePolicy.captureRouteAttempts(captureMode: .video, grade: grade,
                                                                preferences: prefs, requestedTier: .a, front: false)
        XCTAssertTrue(attempts4K.allSatisfy { $0.resolution == .uhd4k })
        XCTAssertFalse(attempts4K.contains { $0.resolution == .fhd1080p })
    }

    func testLiveCaptureS9PhotoRouteIs4K30Only() {
        var prefs = CameraPreferences()
        prefs.resolution = "1080p"
        prefs.frameRate = 60
        var grade = GradeSettings()
        grade.baseID = "lumix-standard"
        let attempts = LiveCapturePolicy.captureRouteAttempts(captureMode: .photo, grade: grade,
                                                              preferences: prefs, requestedTier: .a, front: false)
        XCTAssertEqual(attempts.count, 1)
        XCTAssertEqual(attempts[0].fps, 30)
        XCTAssertEqual(attempts[0].resolution, .uhd4k)
        XCTAssertEqual(attempts[0].tier, .a)
    }

    func testLiveCaptureVideoFpsFallbackPrefers30Before24() {
        var prefs = CameraPreferences()
        prefs.resolution = "4K"
        prefs.frameRate = 60
        let grade = GradeSettings()
        let attempts = LiveCapturePolicy.captureRouteAttempts(captureMode: .video, grade: grade,
                                                              preferences: prefs, requestedTier: .a, front: false)
        let fpsSequence = attempts.map(\.fps).reduce(into: [Int]()) { unique, fps in
            if unique.last != fps { unique.append(fps) }
        }
        XCTAssertEqual(fpsSequence, [60, 30, 24])
    }

    func testLiveCaptureAppleLogReleaseRouteFallsBackToHLG() {
        var prefs = CameraPreferences()
        prefs.captureColor = .appleLog
        let grade = GradeSettings()
        let attempts = LiveCapturePolicy.captureRouteAttempts(captureMode: .video, grade: grade,
                                                              preferences: prefs, requestedTier: .s, front: false)
        XCTAssertTrue(attempts.contains { $0.tier == .s })
        XCTAssertTrue(attempts.contains { $0.tier == .a })
        XCTAssertFalse(attempts.contains { $0.tier == nil })
    }

    func testLiveCaptureStandardNaturalPhotoPreservesUserStreamChoice() {
        var prefs = CameraPreferences()
        prefs.resolution = "1080p"
        prefs.frameRate = 60
        let grade = GradeSettings()
        let target = LiveCapturePolicy.streamTarget(captureMode: .photo, grade: grade, preferences: prefs)
        XCTAssertEqual(target.fps, 60)
        XCTAssertEqual(target.resolution, .fhd1080p)
    }

    func testCapabilityReportProductionBaselineRequiresHLG4K30() {
        let ok = Self.lens(formats: [Self.row(0, 3840, 2160, 30, .a)])
        XCTAssertTrue(CapabilityReport(lenses: [ok], proResHardware: [], enumerationScope: "test")
            .meetsProductionTierBaseline)
        let sdrOnly = Self.lens(formats: [Self.row(0, 1920, 1080, 30, .b)])
        XCTAssertFalse(CapabilityReport(lenses: [sdrOnly], proResHardware: [], enumerationScope: "test")
            .meetsProductionTierBaseline)
    }

    func testFrontDeviceTierPolicyAllowsMissingStabilizationAndPrefersStabilized() {
        let frontLens = LensCapability(id: "front", name: "Front", type: AVCaptureDevice.DeviceType.builtInWideAngleCamera.rawValue,
                                       position: "front", isVirtual: false,
                                       formats: [
                                           Self.row(0, 1920, 1080, 30, .a, standardStabilization: false),
                                           Self.row(1, 1920, 1080, 30, .a, standardStabilization: true),
                                       ], supportsCameraControl: false, error: nil)
        let selected = DeviceTierPolicy.select(lens: frontLens, fps: 30, requested: .a, resolution: .fhd1080p)
        XCTAssertEqual(selected?.formatIndex, 1)
        let backLens = Self.lens(formats: [Self.row(0, 1920, 1080, 30, .a, standardStabilization: false)])
        XCTAssertNil(DeviceTierPolicy.select(lens: backLens, fps: 30, requested: .a, resolution: .fhd1080p))
    }

    func testFrontOrientationRotationAndEffectiveOrientation() {
        XCTAssertEqual(LiveCapturePolicy.effectiveOrientation(.landscapeLeft, isFront: true), .landscapeRight)
        XCTAssertEqual(LiveCapturePolicy.effectiveOrientation(.landscapeRight, isFront: true), .landscapeLeft)
        XCTAssertEqual(LiveCapturePolicy.effectiveOrientation(.portrait, isFront: true), .portrait)
        XCTAssertEqual(LiveCapturePolicy.orientationRotation(.landscapeLeft, isFront: true), 6)
        XCTAssertEqual(LiveCapturePolicy.orientationRotation(.portrait, isFront: true), 5)
        XCTAssertEqual(LiveCapturePolicy.orientationRotation(.landscapeLeft, isFront: false, mirrored: false), 0)
    }

    func testMirroredFocusPointAndRecordingMatrix() {
        let base = FocusPoint(x: 0.2, y: 0.7)
        let mirroredPortrait = LiveCapturePolicy.focusPoint(base, orientation: .portrait, mirrored: true)
        XCTAssertEqual(mirroredPortrait.x, 0.7, accuracy: 1e-8)
        XCTAssertEqual(mirroredPortrait.y, 0.2, accuracy: 1e-8)
        let mirroredLandscape = LiveCapturePolicy.focusPoint(base, orientation: .landscapeLeft, mirrored: true)
        XCTAssertEqual(mirroredLandscape.x, 0.8, accuracy: 1e-8)
        let xpan = LiveCapturePolicy.focusPoint(base, orientation: .portrait, xpan: true, mirrored: true)
        XCTAssertNotEqual(xpan.x, base.x)
        XCTAssertEqual(RecordingOrientation.landscapeLeft.matrix(mirrored: true),
                       [-1, 0, 0, 1, 3840, 0])
        XCTAssertEqual(RecordingOrientation.portrait.matrix(mirrored: true),
                       [0, 1, 1, 0, 0, 0])
    }

    @MainActor func testPreviewPauseResumeAndCaptureModeRemainConsistent() throws {
        let storage = FileManager.default.temporaryDirectory.appendingPathComponent("H65-live-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: storage) }
        let model = CameraUIModel(transport: MockCameraTransport(), storageDirectory: storage)
        XCTAssertTrue(model.isCameraVisible)
        XCTAssertEqual(model.captureMode, .video)

        model.setCaptureMode(.photo)
        XCTAssertEqual(model.captureMode, .photo)
        XCTAssertEqual(model.phase, .idle)

        model.openGallery()
        XCTAssertEqual(model.fullScreenDestination, .gallery)
        XCTAssertFalse(model.isCameraVisible)
        model.closeGallery()
        XCTAssertNil(model.fullScreenDestination)
        XCTAssertTrue(model.isCameraVisible)
        XCTAssertEqual(model.captureMode, .photo)
        XCTAssertEqual(model.phase, .idle)

        model.show(.settings)
        XCTAssertEqual(model.panel, .settings)
        XCTAssertEqual(model.navigationPath, [.settings])
        XCTAssertFalse(model.isCameraVisible)
        model.show(nil)
        XCTAssertNil(model.panel)
        XCTAssertTrue(model.navigationPath.isEmpty)
        XCTAssertTrue(model.isCameraVisible)
        XCTAssertEqual(model.captureMode, .photo)

        model.show(.adjustments)
        XCTAssertEqual(model.panel, .adjustments)
        model.show(nil)
        XCTAssertNil(model.panel)
        XCTAssertTrue(model.isCameraVisible)

        model.setCaptureMode(.video)
        XCTAssertEqual(model.captureMode, .video)
        XCTAssertEqual(model.phase, .idle)
        XCTAssertTrue(model.isCameraVisible)
        XCTAssertNil(model.fullScreenDestination)
    }

    @MainActor func testPreviewDeliveryResumeRaceLeavesCameraUnsuspended() async throws {
        let transport = LiveCameraTransport()
        transport.ready = true
        transport.active = true

        await transport.camera.setPreviewDeliverySuspended(true)
        let audit = await transport.camera.powerAudit()
        XCTAssertEqual(audit["powerState"], StreamPowerState.previewSuspended.rawValue)

        for _ in 0..<12 {
            await transport.camera.setPreviewDeliverySuspended(true)
            transport.submit(.setViewfinderActive(false, pauseCaptureStream: true))
            transport.submit(.setViewfinderActive(true, pauseCaptureStream: false))
        }
        transport.submit(.setViewfinderActive(true, pauseCaptureStream: false))

        let deadline = Date().addingTimeInterval(2)
        var state = StreamPowerState.previewSuspended.rawValue
        while Date() < deadline {
            state = await transport.camera.powerAudit()["powerState"] ?? state
            if state != StreamPowerState.previewSuspended.rawValue { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNotEqual(state, StreamPowerState.previewSuspended.rawValue)
        XCTAssertEqual(state, StreamPowerState.activeIdle.rawValue)
    }
}
