import Foundation
import QuartzCore

// All producer work (including timer handlers) is serialized by queue.
final class M0LutStressRunner: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.halation65.m0.bake", qos: .userInitiated)
    #if H65_LIVE_UI
    private var uiPublishedSerial: UInt64 = 0
    #endif
    private let ring: LutTextureRing
    init(ring: LutTextureRing) { self.ring = ring }

    static func colorRecipe(for request: CameraColorController.Request) -> H65ColorRecipe {
        var recipe = LutEngineBridge.defaultRecipe(mode: request.mode.rawValue)
        recipe.ambientCctKelvin = Float(request.equivalentCCT)
        recipe.baseOpacity = request.controls.baseOpacity; recipe.lookOpacity = request.controls.lookOpacity
        recipe.whiteBalanceAB = request.controls.whiteBalanceAB; recipe.whiteBalanceGM = request.controls.whiteBalanceGM
        if request.controls.neutralRec709 || request.controls.naturalSDR {
            // Standard Rec.709/BT.1886 output, rather than the legacy sRGB ODT.
            recipe.odtMode = 0
            recipe.density = 0
            recipe.highlightDesaturation = 0
            if request.mode == .bt1886 {
                recipe.inverseSContrast = 0
                recipe.pathBMidGray = Float(pow(0.18, 1.0 / 2.4))
                recipe.softKneeStart = 0.96
                recipe.softKneeMaxLinear = 1.0
            }
        }
        if request.controls.naturalSDR && !request.controls.neutralRec709 {
            // 标准原色: +0.20 EV in linear light, before the C1 shoulder.
            // Equal-channel gain keeps black at zero and D65 neutrals neutral.
            recipe.sdrReferenceExposureGain = 1.15
            if request.damp > 0 {
                // Standard Rec.709 has no Look LUT for ApplyDualIlluminantWarmDamp;
                // gently cool heavy indoor tungsten bias along the daylight locus
                // (paired +GM cancels the green drift of CAT16's 1:1 -AB vector).
                let adjustedAB = Double(recipe.whiteBalanceAB) - request.damp * 0.45
                let adjustedGM = Double(recipe.whiteBalanceGM) + request.damp * 0.27
                recipe.whiteBalanceAB = Float(min(1.0, max(-1.0, adjustedAB)))
                recipe.whiteBalanceGM = Float(min(1.0, max(-1.0, adjustedGM)))
            }
        }
        return recipe
    }

    func bakeM4(_ request: CameraColorController.Request, controller: CameraColorController) {
        queue.async {
            guard controller.isCurrent(request) else { return }
            let recipe = Self.colorRecipe(for: request)
            let tier: CaptureTier
            switch request.mode { case .appleLog: tier = .s; case .hlg: tier = .a; case .bt1886: tier = .b }
            let result = self.ring.bake(tier: tier, recipe: recipe) { publish in
                controller.publish(request, action: publish)
            }
            if result.published {
                #if H65_LIVE_UI
                self.uiPublishedSerial = max(self.uiPublishedSerial, request.serial)
                #endif
                controller.didPublish(request, at: ProcessInfo.processInfo.systemUptime)
            }
            else if result.contended, controller.isCurrent(request) {
                self.queue.asyncAfter(deadline: .now() + .milliseconds(30)) { self.bakeM4(request, controller: controller) }
            } else if result.status != 0 { NSLog("M4 LUT bake failed: %ld", result.status) }
        }
    }

    func bake(tier: CaptureTier, strength: Float) async -> LutTextureRing.BakeResult {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: self.ring.bake(tier: tier, whiteBalance: strength)) }
        }
    }

    func prepareStep6() async -> Int {
        await withCheckedContinuation { c in
            queue.async { c.resume(returning: self.ring.loadCubes(base: M2StressFixtures.baseCube, look: M2StressFixtures.lookCube)) }
        }
    }

    func clearStep6(tier: CaptureTier) async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            queue.async { self.ring.clearCubes(); _ = self.ring.bake(tier: tier, whiteBalance: 0); c.resume() }
        }
    }

    func sweepStep6(tier: CaptureTier, controls: @escaping @Sendable (Float) -> Void) async -> StressTelemetry {
        await withCheckedContinuation { c in
            queue.async {
                var stats = StressTelemetry()
                stats.requestedHz = 120; stats.requestedDurationSeconds = 10; stats.running = true
                var timings: [Double] = [], intervals: [Double] = []
                timings.reserveCapacity(1300); intervals.reserveCapacity(1300)
                let start = CACurrentMediaTime(); var last = start
                let timer = DispatchSource.makeTimerSource(queue: self.queue)
                timer.schedule(deadline: .now(), repeating: 1.0/120, leeway: .microseconds(100))
                timer.setEventHandler {
                    let now = CACurrentMediaTime()
                    intervals.append((now-last)*1000); last = now; stats.ticks += 1
                    let phase = Float((sin((now-start)*2) + 1) * 0.5)
                    var recipe = LutEngineBridge.defaultRecipe(mode: tier.idtMode)
                    recipe.baseOpacity = 0.5 + phase * 0.5; recipe.lookOpacity = 1 - phase
                    recipe.whiteBalanceAB = (phase - 0.5) * 0.8
                    recipe.whiteBalanceGM = Float(cos((now-start)*3)) * 0.3
                    let result = self.ring.bake(tier: tier, recipe: recipe)
                    if result.contended { stats.slotContentionAttempts += 1 } else { timings.append(result.milliseconds) }
                    if result.published { stats.published += 1 }
                    if result.status != 0 { stats.bakeErrors += 1 }
                    controls(phase)
                }
                timer.resume()
                self.queue.asyncAfter(deadline: .now()+10) {
                    timer.cancel(); timer.setEventHandler {}
                    stats.running = false; stats.completed = true
                    stats.elapsedSeconds = CACurrentMediaTime()-start
                    stats.bakeMS = TimingDistribution(timings)
                    stats.tickIntervalMS = TimingDistribution(Array(intervals.dropFirst()))
                    c.resume(returning: stats)
                }
            }
        }
    }

    func sweep(tier: CaptureTier) async -> StressTelemetry {
        await withCheckedContinuation { continuation in
            queue.async {
                var stats = StressTelemetry()
                stats.running = true
                var timings: [Double] = []
                var intervals: [Double] = []
                timings.reserveCapacity(600)
                intervals.reserveCapacity(600)
                let start = CACurrentMediaTime()
                var last = start
                let timer = DispatchSource.makeTimerSource(queue: self.queue)
                timer.schedule(deadline: .now(), repeating: 1.0/60.0, leeway: .milliseconds(1))
                timer.setEventHandler {
                    let now = CACurrentMediaTime()
                    intervals.append((now-last)*1000)
                    last = now
                    stats.ticks += 1
                    let strength = Float(sin((now-start) * .pi * 2 * 2))
                    let result = self.ring.bake(tier: tier, whiteBalance: strength)
                    if result.contended { stats.slotContentionAttempts += 1 }
                    else { timings.append(result.milliseconds) }
                    if result.published { stats.published += 1 }
                    if result.status != 0 { stats.bakeErrors += 1 }
                }
                timer.resume()
                self.queue.asyncAfter(deadline: .now()+10) {
                    timer.cancel()
                    stats.running = false
                    stats.completed = true
                    stats.elapsedSeconds = CACurrentMediaTime()-start
                    stats.bakeMS = TimingDistribution(timings)
                    stats.tickIntervalMS = TimingDistribution(Array(intervals.dropFirst()))
                    continuation.resume(returning: stats)
                }
            }
        }
    }
}

#if H65_LIVE_UI
extension M0LutStressRunner {
    func loadUILUTs(base: LUTEntry, look: LUTEntry, directory: URL) async -> Int {
        await withCheckedContinuation { continuation in queue.async {
            do {
                func data(_ entry: LUTEntry) throws -> Data {
                    if let name = entry.fileName {
                        guard name == URL(fileURLWithPath: name).lastPathComponent else { throw CocoaError(.fileReadInvalidFileName) }
                        return try Data(contentsOf: directory.appendingPathComponent(name))
                    }
                    return try LiveBuiltinLUTs.cube(id: entry.id)
                }
                let a = try data(base), b = try data(look)
                continuation.resume(returning: self.ring.loadUICubes(base: a,
                    baseName: base.isImported ? base.name : "Rec709_" + base.id,
                    look: b, lookName: look.isImported ? look.name : "Rec709_" + look.id))
            } catch { continuation.resume(returning: -1) }
        } }
    }
    func awaitUIPublication(controller: CameraColorController, controlQueue: DispatchQueue) async -> Bool {
        await withCheckedContinuation { c in controlQueue.async { c.resume() } }
        let serial = controller.uiRequestSerial
        for _ in 0..<100 {
            let published = await withCheckedContinuation { c in queue.async { c.resume(returning: self.uiPublishedSerial) } }
            if published >= serial { return true }
            do { try await Task.sleep(for: .milliseconds(15)) } catch { return false }
        }
        return false
    }
}
#endif
