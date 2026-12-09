import Metal
import QuartzCore
import UIKit

// Dedicated test resources: no concurrent producer ever touches the preview ring.
// Producer stats live on bakeQueue; all reader/completion stats live on readQueue.
final class M2Step1Validation: @unchecked Sendable {
    struct ProducerReport: Encodable {
        let attempts: Int
        let published: Int
        let skipped: Int
        let errors: Int
        let achievedHz: Double
        let bakeMS: TimingDistribution
        let bakeUploadChecksumMS: TimingDistribution
    }
    struct Report: Encodable {
        let schemaVersion = 1
        let timestamp = Date()
        let gitCommit: String
        let deviceModel: String
        let deviceName: String
        let iOSVersion = ProcessInfo.processInfo.operatingSystemVersionString
        let abiPassed: Bool
        let surfaceChecks: [String: Bool]
        let producer: ProducerReport
        let requestedProducerHz = 500
        let requestedReaderHz = 120
        let readerHz: Double
        let readerTicks: Int
        let completed: Int
        let inFlightSkips: Int
        let gpuErrors: Int
        let tearingErrors: Int
        let acquireBindMS: TimingDistribution
        let acquireBindJitterMS: Double
        let integrityPassed: Bool
        let fullSampleCountPassed: Bool
        let jitterPassed: Bool
        let cadencePassed: Bool
        let passed: Bool
        let scope = "10,000 producer attempts and 10,000 reader ticks; full 33^3 RGBA16F GPU checksums. Jitter = max-min CPU acquire+setTexture time, excluding Bake/upload/checksum and GPU time. Requested and achieved cadence are separate; skipped updates and failed samples are never counted as successes."
    }

    private let iterations = 10_000
    private let device: MTLDevice
    private let commands: MTLCommandQueue
    private let ring: LutTextureRing
    private let checksum: MTLComputePipelineState
    private let outputs: [MTLBuffer]
    private let surfaceChecks: [String: Bool]
    private let bakeQueue = DispatchQueue(label: "com.halation65.m2.step1.bake", qos: .userInitiated)
    private let readQueue = DispatchQueue(label: "com.halation65.m2.step1.read", qos: .userInteractive)
    private var bakeTimer: DispatchSourceTimer?
    private var readTimer: DispatchSourceTimer?
    private var producer: ProducerReport?
    private var completion: ((Report) -> Void)?
    private var free = [0, 1, 2]
    private var inFlight = 0
    private var ticks = 0
    private var completed = 0
    private var skips = 0
    private var gpuErrors = 0
    private var tearingErrors = 0
    private var bindTimes: [Double] = []
    private var firstRead = 0.0
    private var lastRead = 0.0

    init(device: MTLDevice) throws {
        guard let commands = device.makeCommandQueue(), let library = device.makeDefaultLibrary() else {
            throw Self.failure("Metal 初始化失败")
        }
        func pipeline(_ name: String) throws -> MTLComputePipelineState {
            guard let fn = library.makeFunction(name: name) else { throw Self.failure(name) }
            return try device.makeComputePipelineState(function: fn)
        }
        self.device = device
        self.commands = commands
        ring = try LutTextureRing(device: device)
        checksum = try pipeline("m0LutChecksum")
        outputs = try (0..<3).map { _ in
            guard let buffer = device.makeBuffer(length: 256 * 4, options: .storageModeShared) else {
                throw Self.failure("校验缓冲分配失败")
            }
            return buffer
        }
        try Self.checkUniforms(device, commands, pipeline("m2UniformContract"))
        surfaceChecks = try Self.checkSurfaces(device, commands,
            pipeline("m2WritePlaneProbe"), pipeline("m2ReadPlaneProbe"))
        guard ring.bake(tier: .s, whiteBalance: 0).published else { throw Self.failure("LUT 预热失败") }
    }

    func run() async -> Report {
        await withCheckedContinuation { continuation in
            completion = { continuation.resume(returning: $0) }
            var attempts = 0, published = 0, skipped = 0, errors = 0
            var bakeTimes: [Double] = [], totalTimes: [Double] = []
            var firstBake = 0.0
            let timer = DispatchSource.makeTimerSource(queue: bakeQueue)
            bakeTimer = timer
            timer.schedule(deadline: .now(), repeating: .microseconds(2_000), leeway: .nanoseconds(0))
            timer.setEventHandler {
                let start = CACurrentMediaTime()
                if attempts == 0 { firstBake = start }
                let result = self.ring.bake(tier: CaptureTier.allCases[attempts % 3],
                    whiteBalance: Float(attempts % 201 - 100) / 100)
                totalTimes.append((CACurrentMediaTime() - start) * 1000)
                bakeTimes.append(result.milliseconds)
                attempts += 1
                if result.published { published += 1 }
                if result.contended { skipped += 1 }
                if result.status != 0 { errors += 1 }
                if attempts == self.iterations {
                    self.bakeTimer?.cancel()
                    self.bakeTimer = nil
                    let stats = ProducerReport(attempts: attempts, published: published, skipped: skipped,
                        errors: errors, achievedHz: Double(attempts - 1) / (start - firstBake),
                        bakeMS: TimingDistribution(bakeTimes), bakeUploadChecksumMS: TimingDistribution(totalTimes))
                    self.readQueue.async { self.producer = stats; self.finishIfReady() }
                }
            }
            let reader = DispatchSource.makeTimerSource(queue: readQueue)
            readTimer = reader
            reader.schedule(deadline: .now(), repeating: 1.0 / 120.0, leeway: .nanoseconds(0))
            reader.setEventHandler {
                let now = CACurrentMediaTime()
                if self.ticks == 0 { self.firstRead = now }
                self.lastRead = now
                self.ticks += 1
                self.submitRead()
                if self.ticks == self.iterations {
                    self.readTimer?.cancel()
                    self.readTimer = nil
                    self.finishIfReady()
                }
            }
            timer.resume()
            reader.resume()
        }
    }

    private func submitRead() {
        guard let index = free.popLast() else { skips += 1; return }
        guard let command = commands.makeCommandBuffer(), let encoder = command.makeComputeCommandEncoder() else {
            free.append(index); gpuErrors += 1; return
        }
        encoder.setComputePipelineState(checksum)
        let start = CACurrentMediaTime()
        guard let lease = ring.acquire() else {
            encoder.endEncoding(); free.append(index); gpuErrors += 1; return
        }
        encoder.setTexture(lease.texture, index: 0)
        bindTimes.append((CACurrentMediaTime() - start) * 1000)
        encoder.setBuffer(outputs[index], offset: 0, index: 0)
        encoder.dispatchThreads(MTLSize(width: 256, height: 1, depth: 1),
            threadsPerThreadgroup: MTLSize(width: min(256, checksum.maxTotalThreadsPerThreadgroup), height: 1, depth: 1))
        encoder.endEncoding()
        inFlight += 1
        command.addCompletedHandler { buffer in
            self.readQueue.async {
                if buffer.status != .completed { self.gpuErrors += 1 }
                else {
                    let values = self.outputs[index].contents().bindMemory(to: UInt32.self, capacity: 256)
                    let sum = (0..<256).reduce(UInt32(0)) { $0 &+ values[$1] }
                    if sum != lease.checksum { self.tearingErrors += 1 }
                    self.completed += 1
                }
                // GPU ownership ends only here, including failed command buffers.
                self.ring.release(lease)
                self.inFlight -= 1
                self.free.append(index)
                self.finishIfReady()
            }
        }
        command.commit()
    }

    private func finishIfReady() {
        guard ticks == iterations, inFlight == 0, let producer, let completion else { return }
        self.completion = nil
        let distribution = TimingDistribution(bindTimes)
        let jitter = distribution.max - (bindTimes.min() ?? 0)
        let readerHz = Double(ticks - 1) / (lastRead - firstRead)
        let integrity = completed > 0 && gpuErrors == 0 && tearingErrors == 0 && producer.errors == 0
        let fullCount = completed == iterations && producer.published == iterations
        let jitterOK = bindTimes.count == iterations && jitter < 0.02
        let cadenceOK = producer.achievedHz >= 500 && readerHz >= 120
        completion(Report(gitCommit: Bundle.main.object(forInfoDictionaryKey: "GitCommitHash") as? String ?? "unknown",
            deviceModel: hardwareModel(), deviceName: device.name, abiPassed: true, surfaceChecks: surfaceChecks,
            producer: producer, readerHz: readerHz, readerTicks: ticks,
            completed: completed, inFlightSkips: skips, gpuErrors: gpuErrors, tearingErrors: tearingErrors,
            acquireBindMS: distribution, acquireBindJitterMS: jitter,
            integrityPassed: integrity, fullSampleCountPassed: fullCount, jitterPassed: jitterOK,
            cadencePassed: cadenceOK, passed: integrity && fullCount && jitterOK && cadenceOK))
    }

    private static func failure(_ message: String) -> NSError {
        NSError(domain: "Halation65.M2Step1", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    // Synchronous waits below are preflight tests on the worker, outside the
    // measured producer/reader path. They are never used by LutTextureRing.
    private static func checkUniforms(_ device: MTLDevice, _ commands: MTLCommandQueue,
                                      _ pipeline: MTLComputePipelineState) throws {
        guard MemoryLayout<FrameUniforms>.size == 112, MemoryLayout<FrameUniforms>.stride == 112,
              MemoryLayout<FrameUniforms>.alignment == 16,
              let input = device.makeBuffer(length: 112, options: .storageModeShared),
              let output = device.makeBuffer(length: 38 * 4, options: .storageModeShared),
              let command = commands.makeCommandBuffer(), let encoder = command.makeComputeCommandEncoder() else {
            throw failure("Swift Uniform ABI / 缓冲分配失败")
        }
        var u = FrameUniforms()
        u.invSource4KSize = SIMD2(1, 2); u.invChromaSize = SIMD2(3, 4)
        u.chromaPhaseOffset = SIMD2(5, 6); u.grainPhaseOffset = SIMD2(7, 8)
        u.desharpStrength = 9; u.focalLengthNormScale = 10; u.invLtmStrength = 11; u.noiseFloorY = 12
        u.halationStrength = 13; u.halationDampRate = 14; u.vignetteStrength = 15; u.vignetteAspect = 16
        u.grainSigma = 17; u.previewGrainCompGain = 18; u.maxEdrHeadroom = 19; u.cinemaDimFactor = 20
        u.cropGateMinUV = SIMD2(21, 22); u.cropGateMaxUV = SIMD2(23, 24)
        u.rotationQuadrants = 25; u.histRingSlotIndex = 26; u.frameSequenceId = 27
        u.shadowLiftParam = Float(bitPattern: 28 as UInt32)
        withUnsafeBytes(of: &u) { input.contents().copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        encoder.setComputePipelineState(pipeline)
        encoder.setBuffer(input, offset: 0, index: 0); encoder.setBuffer(output, offset: 0, index: 1)
        encoder.dispatchThreads(MTLSize(width: 1, height: 1, depth: 1),
            threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
        encoder.endEncoding(); command.commit(); command.waitUntilCompleted()
        let indices = [kFC_BaseplateMode, kFC_PipelineWorkMode, kFC_EnableHistogram,
            kFC_ChromaSampleTopLeft, kFC_EnableAssistLut, kFC_SeriousThermal1Tap,
            kFC_EnableDebugView, kFC_RecordingBT1886].map { $0.rawValue }
        let expected: [UInt32] = (1...24).map { Float($0).bitPattern } + [25, 26, 27, 28, 112, 16] + indices
        let actual = Array(UnsafeBufferPointer(start: output.contents().bindMemory(to: UInt32.self, capacity: 38), count: 38))
        guard command.status == .completed, actual == expected else { throw failure("Swift/ObjC++/Metal Uniform 契约不一致") }
    }

    private static func checkSurfaces(_ device: MTLDevice, _ commands: MTLCommandQueue,
                                     _ write: MTLComputePipelineState, _ read: MTLComputePipelineState) throws -> [String: Bool] {
        guard let mapper = MetalPipelineBridge(device: device),
              let output = device.makeBuffer(length: 12, options: .storageModeShared) else { throw failure("映射初始化失败") }
        var checks: [String: Bool] = [:]
        for (name, format, yFormat, uvFormat) in [
            ("x420", kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, MTLPixelFormat.r16Unorm, MTLPixelFormat.rg16Unorm),
            ("420v", kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, MTLPixelFormat.r8Unorm, MTLPixelFormat.rg8Unorm)
        ] {
            let pool = try MockEncodeBufferPool(width: 3840, height: 2160, pixelFormat: format)
            let writable = try pool.acquireFrame(mapper)
            let readonly = try mapper.mapPixelBuffer(writable.pixelBuffer)
            mapper.flushCache() // Retained wrappers must remain valid after cache flush.
            guard writable.hasIOSurface, writable.ioSurfaceID == readonly.ioSurfaceID,
                  writable.luma.width == 3840, writable.luma.height == 2160,
                  writable.chroma.width == 1920, writable.chroma.height == 1080,
                  writable.luma.pixelFormat == yFormat, writable.chroma.pixelFormat == uvFormat,
                  writable.luma.usage.contains(.shaderWrite), writable.chroma.usage.contains(.shaderWrite),
                  let command = commands.makeCommandBuffer() else { throw failure("\(name) 平面属性不符") }
            for (pipeline, frame) in [(write, writable), (read, readonly)] {
                guard let encoder = command.makeComputeCommandEncoder() else { throw failure("平面编码器创建失败") }
                encoder.setComputePipelineState(pipeline)
                encoder.setTexture(frame.luma, index: 0); encoder.setTexture(frame.chroma, index: 1)
                if pipeline === read { encoder.setBuffer(output, offset: 0, index: 0) }
                encoder.dispatchThreads(MTLSize(width: 1, height: 1, depth: 1),
                    threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
                encoder.endEncoding()
            }
            command.commit(); command.waitUntilCompleted()
            let values = output.contents().bindMemory(to: Float.self, capacity: 3)
            guard command.status == .completed,
                  zip([Float(0.5), 0.25, 0.75], (0..<3).map { values[$0] }).allSatisfy({ pair in
                      abs(pair.0 - pair.1) <= 1.0 / 255.0
                  }) else {
                throw failure("\(name) 同源双映射 GPU 读写不一致")
            }
            withExtendedLifetime((writable, readonly)) {}
            checks[name] = true
        }
        let unsupported = try MockEncodeBufferPool(width: 16, height: 16, pixelFormat: kCVPixelFormatType_32BGRA)
        var rejected = false
        do { _ = try unsupported.acquireFrame(mapper) } catch { rejected = true }
        guard rejected else { throw failure("未拒绝非 x420/420v 格式") }
        checks["unsupportedFormatRejected"] = true
        return checks
    }
}

extension M0Batch1Model {
    func validateM2Step1() async {
        guard ready, !isRunningAction, let renderer, let selection else { return }
        busy = true
        ready = false
        let previousIdleTimer = IdleTimerCoordinator.validationIdleDisabled
        IdleTimerCoordinator.validationIdleDisabled = true
        defer { IdleTimerCoordinator.validationIdleDisabled = previousIdleTimer; busy = false }
        status = "M2 Step 1：10,000 次 Bake / GPU 校验，目标 500Hz / 120Hz，请保持前台（至少 84 秒）…"
        await renderer.setSleeping(true)
        await camera.stop()
        await renderer.drain()
        do {
            let report = try await Task.detached(priority: .userInitiated) {
                let test = try M2Step1Validation(device: renderer.device)
                return await test.run()
            }.value
            let url = try M0ReportStore.write(report, name: "m2_step1_report.json")
            status = "M2 Step 1 已导出 \(url.lastPathComponent)：通过 \(report.passed)；完整性 \(report.integrityPassed)，样本数 \(report.fullSampleCountPassed)，抖动 \(report.jitterPassed)，频率 \(report.cadencePassed)。"
        } catch {
            status = "M2 Step 1 失败：\(error.localizedDescription)"
            _ = try? M0ReportStore.write(["status": "FAILED", "error": error.localizedDescription,
                "gitCommit": gitCommit], name: "m2_step1_report.json")
        }
        if !batch3InBackground {
            do {
                _ = try await camera.start(selection: selection)
                if batch3InBackground { await camera.stop() }
                else {
                    await renderer.setSleeping(false)
                    ready = true
                    sleepStage = "awake"
                    wakeMaskOpacity = 0
                }
            } catch { ready = false; status += "；相机恢复失败：\(error.localizedDescription)" }
        }
        lastActivity = Date()
    }
}
