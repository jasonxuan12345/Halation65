import AVFoundation
import Metal
import QuartzCore
import UIKit

// Mutable rendering state is queue-confined. attach configures UIKit's layer on
// main before publishing it to queue. LUT ownership crosses queues via atomic leases.
final class M0ProbeRenderer: @unchecked Sendable {
    let device: MTLDevice
    let ring: LutTextureRing
    let quadValidation: M0QuadValidation
    private let frameFlow = MetalRenderer()

    private let commandQueue: MTLCommandQueue
    private let mapper: MetalPipelineBridge
    private let pyramid: MicroPyramidResources
    private let modulator = OpticalModulator()
    private let mockPool10Bit: MockEncodeBufferPool
    private let mockPool8Bit: MockEncodeBufferPool

    private let checksumPipeline: MTLComputePipelineState
    private let auditPyramidPipeline: MTLComputePipelineState
    private var pass0APipelines: [Int: MTLComputePipelineState] = [:]
    private let pass0BPipeline: MTLComputePipelineState
    private let pass0CPipeline: MTLComputePipelineState
    private var pass1Pipelines: [Int: MTLComputePipelineState] = [:]
    private var verifyMockEncodePipelines: [Int: MTLComputePipelineState] = [:]
    private var pass2Pipelines: [Int: MTLRenderPipelineState] = [:]
    private var pass2ScreenshotPipelines: [Int: MTLRenderPipelineState] = [:]

    private let queue = DispatchQueue(label: "com.halation65.m0.render", qos: .userInteractive)
    private var layer: CAMetalLayer?
    private var recording: M0RecordingProbe?
    private var sleeping = false
    private var previewInterval = 0.0
    private var lastPreviewRequest = -Double.infinity
    private var displayAudit = M0DisplayAudit()
    private var displayHeadroom: Float = 2
    private var headroomTarget: Float = 2
    private var headroomRampStart: Float = 2
    private var headroomChangeTime = CACurrentMediaTime()
    private var lastPresentedTime: Double?
    private var tier: CaptureTier = .b
    private var workMode: PipelineWorkMode = .idle1080p
    private var debugViewMode: DebugViewMode = .normal
    private var diagnosticAuditsEnabled = true
    private var opticalParams = OpticalControlParams.defaults(for: .b)

    private var telemetry = RenderTelemetry()
    private let checksums: [MTLBuffer]
    private let pyramidAuditBuffers: [MTLBuffer]
    private let mockAuditBuffers: [MTLBuffer]
    private var freeBuffers = [0, 1, 2]
    private var activeInFlight = 0
    private var drainWaiters: [CheckedContinuation<Void, Never>] = []
    private var screenshot: ((Result<URL, Error>) -> Void)?
    private var activeWindow: ActiveWindow?
    private var nextWindowId: UInt64 = 1
    private var frameSequenceId: UInt32 = 0
    private var lastSubmittedHistSlot: Int?
    private var lastSubmittedHistSeq: UInt32 = 0
    private var routeAuditCaptured = false

    private let counterBuffer: MTLCounterSampleBuffer?
    private let calibrationStartWall: Double
    private let calibrationStartGpu: UInt64
    private var gpuSecondsPerTick: Double?

    private final class ActiveWindow {
        let id: UInt64
        let startDate: Date
        let startMediaTime: Double
        var endDate: Date?
        var endMediaTime: Double?
        let baseline: RenderTelemetry
        var submitted = 0
        var completed = 0
        var pendingSubmitted = 0
        var captureDrops = 0
        var inFlightDrops = 0
        var noDrawableDrops = 0
        var mappingErrors = 0
        var formatErrors = 0
        var gpuErrors = 0
        var tearingErrors = 0
        var checksumFrames = 0
        var pass0Samples: [Double] = []
        var pass1Samples: [Double] = []
        var pass2Samples: [Double] = []
        var totalGpuSamples: [Double] = []
        var pyramidAudit = PyramidAuditSummary()
        var mockEncodeAudit = MockEncodeAuditSummary()
        var lastHistogram: HistogramSnapshot?
        var endContinuation: CheckedContinuation<WindowTelemetry, Never>?

        init(id: UInt64, startDate: Date, startMediaTime: Double, baseline: RenderTelemetry) {
            self.id = id
            self.startDate = startDate
            self.startMediaTime = startMediaTime
            self.baseline = baseline
        }
    }

    init() throws {
        guard let device = MTLCreateSystemDefaultDevice(),
              let commands = device.makeCommandQueue(),
              let mapper = MetalPipelineBridge(device: device),
              let library = device.makeDefaultLibrary(),
              let pass2Vertex = library.makeFunction(name: "pass2Vertex"),
              let checksumFn = library.makeFunction(name: "m0LutChecksum"),
              let pass0BFn = library.makeFunction(name: "pass0BDownsample"),
              let pass0CFn = library.makeFunction(name: "pass0CHalationBlur"),
              let auditPyrFn = library.makeFunction(name: "m0AuditPyramid"),
              let quadTestFn = library.makeFunction(name: "m0QuadShuffleSelfTest") else {
            throw NSError(domain: "Halation65.Metal", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Metal 初始化失败"])
        }
        self.device = device
        self.commandQueue = commands
        self.mapper = mapper
        self.ring = try LutTextureRing(device: device)
        let pyramid = try MicroPyramidResources(device: device)
        let mockPool10Bit = try MockEncodeBufferPool(
            width: 3840, height: 2160,
            pixelFormat: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)
        let mockPool8Bit = try MockEncodeBufferPool(
            width: 3840, height: 2160,
            pixelFormat: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        self.pyramid = pyramid
        self.mockPool10Bit = mockPool10Bit
        self.mockPool8Bit = mockPool8Bit

        self.checksumPipeline = try device.makeComputePipelineState(function: checksumFn)
        self.pass0BPipeline = try device.makeComputePipelineState(function: pass0BFn)
        self.pass0CPipeline = try device.makeComputePipelineState(function: pass0CFn)
        self.auditPyramidPipeline = try device.makeComputePipelineState(function: auditPyrFn)

        self.checksums = try (0..<3).map { _ in
            guard let buf = device.makeBuffer(length: 256 * 4, options: .storageModeShared) else {
                throw NSError(domain: "Halation65.Metal", code: 2)
            }
            return buf
        }
        self.pyramidAuditBuffers = try (0..<3).map { _ in
            guard let buf = device.makeBuffer(length: MemoryLayout<PyramidAuditResult>.stride, options: .storageModeShared) else {
                throw NSError(domain: "Halation65.Metal", code: 3)
            }
            return buf
        }
        self.mockAuditBuffers = try (0..<3).map { _ in
            guard let buf = device.makeBuffer(length: MemoryLayout<MockEncodeAuditResult>.stride, options: .storageModeShared) else {
                throw NSError(domain: "Halation65.Metal", code: 4)
            }
            return buf
        }

        // Build static Pass 0A PSOs: (baseplateMode 0..2, enableHist false/true)
        for tier in CaptureTier.allCases {
            for enableHist in [false, true] {
                let values = MTLFunctionConstantValues()
                var baseMode = UInt32(tier.idtMode)
                var histFlag = enableHist
                values.setConstantValue(&baseMode, type: .uint, index: Int(kFC_BaseplateMode.rawValue))
                values.setConstantValue(&histFlag, type: .bool, index: Int(kFC_EnableHistogram.rawValue))
                let fn = try library.makeFunction(name: "pass0APyramidAndHist", constantValues: values)
                pass0APipelines[tier.idtMode * 2 + (enableHist ? 1 : 0)] =
                    try device.makeComputePipelineState(function: fn)
            }
        }

        // Build static Pass 1 PSOs + Mock Encode Verification PSOs
        for tier in CaptureTier.allCases {
            let vValues = MTLFunctionConstantValues()
            var vMode = UInt32(tier.idtMode)
            vValues.setConstantValue(&vMode, type: .uint, index: Int(kFC_BaseplateMode.rawValue))
            let vFn = try library.makeFunction(name: "m0VerifyMockEncode", constantValues: vValues)
            verifyMockEncodePipelines[tier.idtMode] = try device.makeComputePipelineState(function: vFn)

            for mode in PipelineWorkMode.allCases {
                for topLeft in [false, true] {
                    for serious1Tap in [false, true] {
                        let values = MTLFunctionConstantValues()
                        var baseMode = UInt32(tier.idtMode)
                        var work = UInt32(mode.rawValue)
                        var tl = topLeft
                        var s1 = serious1Tap
                        values.setConstantValue(&baseMode, type: .uint, index: Int(kFC_BaseplateMode.rawValue))
                        values.setConstantValue(&work, type: .uint, index: Int(kFC_PipelineWorkMode.rawValue))
                        values.setConstantValue(&tl, type: .bool, index: Int(kFC_ChromaSampleTopLeft.rawValue))
                        values.setConstantValue(&s1, type: .bool, index: Int(kFC_SeriousThermal1Tap.rawValue))
                        var recordingTransfer = false
                        values.setConstantValue(&recordingTransfer, type: .bool, index: Int(kFC_RecordingBT1886.rawValue))
                        let fn = try library.makeFunction(name: "pass1MainOptical", constantValues: values)
                        pass1Pipelines[Self.pass1Key(tier, mode, topLeft, serious1Tap)] =
                            try device.makeComputePipelineState(function: fn)
                        if tier != .b && mode != .idle1080p {
                            recordingTransfer = true
                            values.setConstantValue(&recordingTransfer, type: .bool, index: Int(kFC_RecordingBT1886.rawValue))
                            let recordingFn = try library.makeFunction(name: "pass1MainOptical", constantValues: values)
                            pass1Pipelines[Self.pass1Key(tier, mode, topLeft, serious1Tap) + 64] =
                                try device.makeComputePipelineState(function: recordingFn)
                        }
                    }
                }
            }
        }

        // Build static Pass 2 PSOs (.bgr10a2Unorm for live display, .bgra8Unorm for PNG capture)
        for tier in CaptureTier.allCases {
            for enableDebug in [false, true] {
                let values = MTLFunctionConstantValues()
                var dbg = enableDebug
                var baseMode = UInt32(tier.idtMode)
                values.setConstantValue(&dbg, type: .bool, index: Int(kFC_EnableDebugView.rawValue))
                values.setConstantValue(&baseMode, type: .uint, index: Int(kFC_BaseplateMode.rawValue))
                let fn = try library.makeFunction(name: "pass2Fragment", constantValues: values)
                let desc = MTLRenderPipelineDescriptor()
                desc.vertexFunction = pass2Vertex
                desc.fragmentFunction = fn
                desc.colorAttachments[0].pixelFormat = .bgr10a2Unorm
                pass2Pipelines[tier.idtMode * 2 + (enableDebug ? 1 : 0)] =
                    try device.makeRenderPipelineState(descriptor: desc)
            }
            let capValues = MTLFunctionConstantValues()
            var capDbg = true
            var capBase = UInt32(tier.idtMode)
            capValues.setConstantValue(&capDbg, type: .bool, index: Int(kFC_EnableDebugView.rawValue))
            capValues.setConstantValue(&capBase, type: .uint, index: Int(kFC_BaseplateMode.rawValue))
            let capFn = try library.makeFunction(name: "pass2Fragment", constantValues: capValues)
            let capDesc = MTLRenderPipelineDescriptor()
            capDesc.vertexFunction = pass2Vertex
            capDesc.fragmentFunction = capFn
            capDesc.colorAttachments[0].pixelFormat = .bgra8Unorm
            pass2ScreenshotPipelines[tier.idtMode] = try device.makeRenderPipelineState(descriptor: capDesc)
        }

        // Optional per-pass stage-boundary counter sampling
        var resolvedCounterBuffer: MTLCounterSampleBuffer?
        if device.supportsCounterSampling(.atStageBoundary),
           let timestampSet = device.counterSets?.first(where: { $0.name == MTLCommonCounterSet.timestamp.rawValue }) {
            let csDesc = MTLCounterSampleBufferDescriptor()
            csDesc.counterSet = timestampSet
            csDesc.storageMode = .shared
            csDesc.sampleCount = 3 * 8
            resolvedCounterBuffer = try? device.makeCounterSampleBuffer(descriptor: csDesc)
        }
        self.counterBuffer = resolvedCounterBuffer
        self.telemetry.counterSamplingSupported = (resolvedCounterBuffer != nil)
        self.calibrationStartWall = CACurrentMediaTime()
        self.calibrationStartGpu = mapper.sampleGpuTimestamp()

        self.quadValidation = try M0QuadValidation.run(
            device: device, queue: commands, library: library, shuffleFunction: quadTestFn,
            mapper: mapper, preview: pyramid.texPreview1080p,
            pool10Bit: mockPool10Bit, pool8Bit: mockPool8Bit)
    }

    private static func pass1Key(
        _ tier: CaptureTier,
        _ mode: PipelineWorkMode,
        _ topLeft: Bool,
        _ serious1Tap: Bool
    ) -> Int {
        ((tier.idtMode * 3 + mode.rawValue) * 2 + (topLeft ? 1 : 0)) * 2 + (serious1Tap ? 1 : 0)
    }

    func attach(_ layer: CAMetalLayer) {
        layer.device = device
        layer.pixelFormat = .bgr10a2Unorm
        layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        layer.wantsExtendedDynamicRangeContent = false
        layer.framebufferOnly = false
        layer.drawableSize = CGSize(width: 1080, height: 1920)
        layer.maximumDrawableCount = 3
        layer.allowsNextDrawableTimeout = true
        queue.async { self.layer = layer }
    }

    func configure(
        tier: CaptureTier,
        workMode: PipelineWorkMode,
        debugViewMode: DebugViewMode,
        diagnosticAuditsEnabled: Bool,
        opticalParams: OpticalControlParams
    ) async {
        await withCheckedContinuation { continuation in
            queue.async {
                self.tier = tier
                self.workMode = workMode
                self.debugViewMode = debugViewMode
                self.diagnosticAuditsEnabled = diagnosticAuditsEnabled
                self.opticalParams = opticalParams
                self.routeAuditCaptured = false
                continuation.resume()
            }
        }
    }

    func updateControlState(
        workMode: PipelineWorkMode,
        debugViewMode: DebugViewMode,
        diagnosticAuditsEnabled: Bool,
        opticalParams: OpticalControlParams
    ) {
        queue.async {
            self.workMode = workMode
            self.debugViewMode = debugViewMode
            self.diagnosticAuditsEnabled = diagnosticAuditsEnabled
            self.opticalParams = opticalParams
        }
    }

    func setRecording(_ probe: M0RecordingProbe?) async {
        await withCheckedContinuation { continuation in
            queue.async { self.recording = probe; continuation.resume() }
        }
    }

    func receiveAudio(_ sample: CMSampleBuffer) {
        queue.async { self.recording?.receiveAudio(sample) }
    }

    func setSleeping(_ value: Bool) async {
        await withCheckedContinuation { continuation in
            queue.async {
                self.sleeping = value
                if value { self.frameFlow.wakeGate.cancel() }
                continuation.resume()
            }
        }
    }

    func beginWake() async -> UInt64 {
        await withCheckedContinuation { c in
            queue.async { self.sleeping = false; c.resume(returning: self.frameFlow.wakeGate.begin()) }
        }
    }

    func wakeSnapshot() async -> WakePresentationGate.Snapshot {
        await withCheckedContinuation { c in
            queue.async { c.resume(returning: self.frameFlow.wakeGate.snapshot) }
        }
    }

    func setDisplayPolicy(interval: Double, clampToSDR: Bool) {
        queue.async {
            self.previewInterval = interval
            let target: Float = clampToSDR ? 1 : 2
            if target != self.headroomTarget {
                self.headroomRampStart = self.displayHeadroom
                self.headroomTarget = target
                self.headroomChangeTime = CACurrentMediaTime()
            }
        }
    }

    func displaySnapshot() async -> M0DisplayAudit {
        await withCheckedContinuation { continuation in
            queue.async {
                var result = self.displayAudit
                result.requestedIntervalSeconds = self.previewInterval
                result.displayClamp = self.displayHeadroom
                continuation.resume(returning: result)
            }
        }
    }

    func receive(_ sample: CMSampleBuffer) {
        let pts = CMSampleBufferGetPresentationTimeStamp(sample)
        queue.async { self.recording?.observeCapturePTS(pts) }
        guard frameFlow.tryBeginFrame() else {
            queue.async {
                self.telemetry.received += 1
                self.telemetry.inFlightDrops += 1
                self.activeWindow?.inFlightDrops += 1
            }
            return
        }
        queue.async { self.render(sample) }
    }

    func dropped(_ sample: CMSampleBuffer) {
        let attachments = CMCopyDictionaryOfAttachments(
            allocator: kCFAllocatorDefault,
            target: sample,
            attachmentMode: kCMAttachmentMode_ShouldPropagate) as? [String: Any]
        let reason = attachments?[kCMSampleBufferAttachmentKey_DroppedFrameReason as String]
            .map { String(describing: $0) } ?? "unknown"
        queue.async {
            self.telemetry.captureDrops += 1
            self.telemetry.dropReasons[reason, default: 0] += 1
            self.activeWindow?.captureDrops += 1
        }
    }

    func snapshot() async -> RenderTelemetry {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: self.telemetry) }
        }
    }

    func beginWindow() async {
        await withCheckedContinuation { continuation in
            queue.async {
                let id = self.nextWindowId
                self.nextWindowId += 1
                self.activeWindow = ActiveWindow(
                    id: id,
                    startDate: Date(),
                    startMediaTime: CACurrentMediaTime(),
                    baseline: self.telemetry)
                continuation.resume()
            }
        }
    }

    func endWindow() async -> WindowTelemetry {
        await withCheckedContinuation { continuation in
            queue.async {
                let nowDate = Date()
                let nowMedia = CACurrentMediaTime()
                guard let window = self.activeWindow else {
                    continuation.resume(returning: WindowTelemetry(
                        windowId: 0, startTimestamp: nowDate, endTimestamp: nowDate,
                        captureWindowSeconds: 0, drainTailSeconds: 0,
                        submitted: 0, completed: 0, captureDrops: 0, inFlightDrops: 0,
                        noDrawableDrops: 0, mappingErrors: 0, formatErrors: 0,
                        gpuErrors: 0, tearingErrors: 0, checksumFrames: 0,
                        gpuTimings: GpuTimingSummary(counterSamplingSupported: self.counterBuffer != nil),
                        pyramidAudit: PyramidAuditSummary(),
                        mockEncodeAudit: MockEncodeAuditSummary(),
                        lastHistogram: nil,
                        baselineSnapshot: self.telemetry,
                        endSnapshot: self.telemetry))
                    return
                }
                window.endDate = nowDate
                window.endMediaTime = nowMedia
                // Detach immediately so frames arriving after endWindow never enter this window.
                self.activeWindow = nil
                if window.pendingSubmitted == 0 {
                    continuation.resume(returning: self.finalizeWindow(window))
                } else {
                    window.endContinuation = continuation
                }
            }
        }
    }

    private func finalizeWindow(_ window: ActiveWindow) -> WindowTelemetry {
        let endMedia = window.endMediaTime ?? CACurrentMediaTime()
        let endDate = window.endDate ?? Date()
        let captureSeconds = max(0, endMedia - window.startMediaTime)
        let drainTail = max(0, CACurrentMediaTime() - endMedia)
        return WindowTelemetry(
            windowId: window.id,
            startTimestamp: window.startDate,
            endTimestamp: endDate,
            captureWindowSeconds: captureSeconds,
            drainTailSeconds: drainTail,
            submitted: window.submitted,
            completed: window.completed,
            captureDrops: window.captureDrops,
            inFlightDrops: window.inFlightDrops,
            noDrawableDrops: window.noDrawableDrops,
            mappingErrors: window.mappingErrors,
            formatErrors: window.formatErrors,
            gpuErrors: window.gpuErrors,
            tearingErrors: window.tearingErrors,
            checksumFrames: window.checksumFrames,
            gpuTimings: GpuTimingSummary(
                counterSamplingSupported: counterBuffer != nil,
                pass0MS: TimingDistribution(window.pass0Samples),
                pass1MS: TimingDistribution(window.pass1Samples),
                pass2MS: TimingDistribution(window.pass2Samples),
                totalGpuMS: TimingDistribution(window.totalGpuSamples)),
            pyramidAudit: window.pyramidAudit,
            mockEncodeAudit: window.mockEncodeAudit,
            lastHistogram: window.lastHistogram,
            baselineSnapshot: window.baseline,
            endSnapshot: self.telemetry)
    }

    // Stop camera first when changing tier. Wait for callbacks AND lease recycling.
    func drain() async {
        await withCheckedContinuation { continuation in
            queue.async {
                if self.freeBuffers.count == 3 && self.activeInFlight == 0 {
                    self.mapper.flushCache()
                    continuation.resume()
                } else {
                    self.drainWaiters.append(continuation)
                }
            }
        }
    }

    func saveSnapshot(viewMode: DebugViewMode) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                guard self.screenshot == nil else {
                    continuation.resume(throwing: NSError(domain: "Halation65.Screenshot", code: 1))
                    return
                }
                self.debugViewMode = viewMode
                self.screenshot = { continuation.resume(with: $0) }
                self.queue.asyncAfter(deadline: .now() + 5) {
                    if let pending = self.screenshot {
                        self.screenshot = nil
                        pending(.failure(NSError(
                            domain: "Halation65.Screenshot", code: 2,
                            userInfo: [NSLocalizedDescriptionKey: "5 秒内未收到可截图的相机帧"])))
                    }
                }
            }
        }
    }

    private func updateGpuClockCalibrationIfNeeded() {
        let nowWall = CACurrentMediaTime()
        let dtWall = nowWall - calibrationStartWall
        if dtWall >= 0.05 {
            let nowGpu = mapper.sampleGpuTimestamp()
            if nowGpu > calibrationStartGpu {
                gpuSecondsPerTick = dtWall / Double(nowGpu - calibrationStartGpu)
            }
        }
    }

    private func render(_ sample: CMSampleBuffer) {
        let windowRef = activeWindow
        telemetry.received += 1
        if sleeping { frameFlow.endFrame(); return }

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sample) else {
            telemetry.formatErrors += 1
            windowRef?.formatErrors += 1
            frameFlow.endFrame()
            return
        }
        guard CVPixelBufferGetPixelFormatType(pixelBuffer) == tier.pixelFormat else {
            telemetry.formatErrors += 1
            windowRef?.formatErrors += 1
            frameFlow.endFrame()
            return
        }
        let mapped: MappedCameraFrame
        do {
            mapped = try mapper.mapPixelBuffer(pixelBuffer)
        } catch {
            telemetry.mappingErrors += 1
            windowRef?.mappingErrors += 1
            if telemetry.errors.count < 20 { telemetry.errors.append(error.localizedDescription) }
            frameFlow.endFrame()
            return
        }
        guard let lease = ring.acquire() else {
            frameFlow.endFrame()
            return
        }
        guard lease.tier == tier else {
            telemetry.formatErrors += 1
            windowRef?.formatErrors += 1
            ring.release(lease)
            frameFlow.endFrame()
            return
        }

        let currentWorkMode = workMode
        let currentRecording = recording
        let now = CACurrentMediaTime()
        let previewDue = now - lastPreviewRequest >= previewInterval
        let needsDrawable = ((currentWorkMode != .recNoPreviewWrite) && previewDue) || (screenshot != nil)
        if !previewDue { displayAudit.suppressedFrames += 1 }
        let drawable: CAMetalDrawable?
        if needsDrawable {
            drawable = layer?.nextDrawable()
            if drawable != nil { lastPreviewRequest = now }
            else {
                displayAudit.drawableUnavailable += 1
                if currentWorkMode == .idle1080p {
                    telemetry.noDrawableDrops += 1
                    windowRef?.noDrawableDrops += 1
                    ring.release(lease); frameFlow.endFrame(); return
                }
            }
        } else { drawable = nil }

        var mockOut: MappedCameraFrame?
        if currentWorkMode != .idle1080p {
            let pool = (tier == .b) ? mockPool8Bit : mockPool10Bit
            do {
                if let currentRecording { mockOut = try currentRecording.acquireFrame(mapper) }
                else { mockOut = try pool.acquireFrame(mapper) }
            } catch {
                telemetry.mappingErrors += 1
                windowRef?.mappingErrors += 1
                if telemetry.errors.count < 20 { telemetry.errors.append(error.localizedDescription) }
                ring.release(lease)
                frameFlow.endFrame()
                return
            }
        }

        guard let command = commandQueue.makeCommandBuffer() else {
            ring.release(lease)
            frameFlow.endFrame()
            return
        }
        let wakeToken = frameFlow.wakeGate.token()

        if !routeAuditCaptured {
            routeAuditCaptured = true
            telemetry.lastAudit = mapped.buildAuditDictionary().mapValues { String(describing: $0) }
            telemetry.attachmentValues = mapped.buildAttachmentValues()
        }

        let bufferIndex = freeBuffers.removeLast()
        activeInFlight += 1
        if activeInFlight > telemetry.inFlightHighWaterMark {
            telemetry.inFlightHighWaterMark = activeInFlight
        }

        // Read the previously completed histogram ring slot (3-deep ring ensures zero GPU race)
        if let completedHistSlot = lastSubmittedHistSlot, activeInFlight <= 2 {
            let snap = pyramid.readHistogram(slot: completedHistSlot, frameSequenceId: lastSubmittedHistSeq)
            telemetry.lastHistogram = snap
            windowRef?.lastHistogram = snap
            lastSubmittedHistSlot = nil
        }

        let seq = frameSequenceId
        frameSequenceId &+= 1
        let enableHist = (seq % 4) == 0
        let histSlot = Int(seq % 3)
        if enableHist {
            lastSubmittedHistSlot = histSlot
            lastSubmittedHistSeq = seq
        }

        let currentDebugView = debugViewMode
        let currentDiagnostics = diagnosticAuditsEnabled
        let topLeft = mapped.chromaTopLeft
        var uniforms = modulator.makeUniforms(
            tier: tier,
            topLeftChroma: topLeft,
            params: opticalParams,
            rotationQuadrants: 1,
            histSlot: UInt32(histSlot),
            frameSeq: seq,
            debugViewMode: currentDebugView.rawValue)

        let ramp = Float(min(1, max(0, (now - headroomChangeTime) / 1.5)))
        displayHeadroom = headroomRampStart + (headroomTarget - headroomRampStart) * ramp
        uniforms.maxEdrHeadroom = displayHeadroom
        let pendingScreenshot = screenshot
        screenshot = nil
        var captureTexture: MTLTexture?
        if pendingScreenshot != nil, let d = drawable {
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .bgra8Unorm, width: d.texture.width, height: d.texture.height, mipmapped: false)
            desc.storageMode = .shared
            desc.usage = [.renderTarget, .shaderRead]
            captureTexture = device.makeTexture(descriptor: desc)
        }

        let counterBase = bufferIndex * 8
        let hasCounters = (counterBuffer != nil)

        // Zero histogram slot via GPU Blit before Pass 0A on histogram frames
        if enableHist, let blit = command.makeBlitCommandEncoder() {
            blit.fill(buffer: pyramid.histRingBuffers[histSlot],
                      range: 0..<(MicroPyramidResources.histogramBins * MemoryLayout<UInt32>.stride),
                      value: 0)
            blit.endEncoding()
        }

        // --- Pass 0A + 0B + 0C ---
        let p0aDesc = MTLComputePassDescriptor()
        if hasCounters {
            p0aDesc.sampleBufferAttachments[0].sampleBuffer = counterBuffer
            p0aDesc.sampleBufferAttachments[0].startOfEncoderSampleIndex = counterBase + 0
            p0aDesc.sampleBufferAttachments[0].endOfEncoderSampleIndex = MTLCounterDontSample
        }
        guard let p0aPSO = pass0APipelines[tier.idtMode * 2 + (enableHist ? 1 : 0)],
              let p0aEnc = command.makeComputeCommandEncoder(descriptor: p0aDesc) else {
            abortFrame(bufferIndex: bufferIndex, lease: lease, pendingScreenshot: pendingScreenshot)
            return
        }
        p0aEnc.setComputePipelineState(p0aPSO)
        p0aEnc.setTexture(mapped.luma, index: 0)
        p0aEnc.setTexture(pyramid.texPyr0A, index: 1)
        p0aEnc.setBytes(&uniforms, length: MemoryLayout<FrameUniforms>.stride, index: 0)
        p0aEnc.setBuffer(pyramid.histRingBuffers[histSlot], offset: 0, index: 1)
        p0aEnc.dispatchThreadgroups(MTLSize(width: 40, height: 23, depth: 1),
                                    threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
        p0aEnc.endEncoding()

        guard let p0bEnc = command.makeComputeCommandEncoder() else {
            abortFrame(bufferIndex: bufferIndex, lease: lease, pendingScreenshot: pendingScreenshot)
            return
        }
        p0bEnc.setComputePipelineState(pass0BPipeline)
        p0bEnc.setTexture(pyramid.texPyr0A, index: 0)
        p0bEnc.setTexture(pyramid.texPyr0B, index: 1)
        p0bEnc.dispatchThreadgroups(MTLSize(width: 20, height: 12, depth: 1),
                                    threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
        p0bEnc.endEncoding()

        let p0cDesc = MTLComputePassDescriptor()
        if hasCounters {
            p0cDesc.sampleBufferAttachments[0].sampleBuffer = counterBuffer
            p0cDesc.sampleBufferAttachments[0].startOfEncoderSampleIndex = MTLCounterDontSample
            p0cDesc.sampleBufferAttachments[0].endOfEncoderSampleIndex = counterBase + 1
        }
        guard let p0cEnc = command.makeComputeCommandEncoder(descriptor: p0cDesc) else {
            abortFrame(bufferIndex: bufferIndex, lease: lease, pendingScreenshot: pendingScreenshot)
            return
        }
        p0cEnc.setComputePipelineState(pass0CPipeline)
        p0cEnc.setTexture(pyramid.texPyr0B, index: 0)
        p0cEnc.setTexture(pyramid.texPyr0C, index: 1)
        p0cEnc.dispatchThreadgroups(MTLSize(width: 10, height: 6, depth: 1),
                                    threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
        p0cEnc.endEncoding()

        // --- Pass 1: Spatial 3-band optical pipeline + LUT + IDLE / REC DualOut / NoPreviewWrite ---
        let p1Desc = MTLComputePassDescriptor()
        if hasCounters {
            p1Desc.sampleBufferAttachments[0].sampleBuffer = counterBuffer
            p1Desc.sampleBufferAttachments[0].startOfEncoderSampleIndex = counterBase + 2
            p1Desc.sampleBufferAttachments[0].endOfEncoderSampleIndex = counterBase + 3
        }
        let p1Key = Self.pass1Key(tier, currentWorkMode, topLeft, opticalParams.seriousThermal1Tap) + ((currentRecording != nil && tier != .b) ? 64 : 0)
        guard let p1PSO = pass1Pipelines[p1Key],
              let p1Enc = command.makeComputeCommandEncoder(descriptor: p1Desc) else {
            abortFrame(bufferIndex: bufferIndex, lease: lease, pendingScreenshot: pendingScreenshot)
            return
        }
        p1Enc.setComputePipelineState(p1PSO)
        p1Enc.setTexture(mapped.luma, index: 0)
        p1Enc.setTexture(mapped.chroma, index: 1)
        p1Enc.setTexture(lease.texture, index: 2)
        p1Enc.setTexture(pyramid.texPyr0B, index: 3)
        p1Enc.setTexture(pyramid.texPyr0C, index: 4)
        p1Enc.setTexture(pyramid.texBlueNoise, index: 5)
        p1Enc.setTexture(pyramid.texPreview1080p, index: 6)
        p1Enc.setTexture(mockOut?.luma, index: 7)
        p1Enc.setTexture(mockOut?.chroma, index: 8)
        p1Enc.setBytes(&uniforms, length: MemoryLayout<FrameUniforms>.stride, index: 0)
        if currentWorkMode == .idle1080p {
            p1Enc.dispatchThreadgroups(MTLSize(width: 120, height: 68, depth: 1),
                                       threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
        } else {
            p1Enc.dispatchThreadgroups(MTLSize(width: 240, height: 135, depth: 1),
                                       threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
        }
        p1Enc.endEncoding()

        // --- Pass 2: 1-Tap display (skipped in REC_NoPreviewWrite unless capturing PNG) ---
        let useDebugPass2 = (currentDebugView != .normal)
        if let drawable {
            let p2Desc = MTLRenderPassDescriptor()
            p2Desc.colorAttachments[0].texture = drawable.texture
            p2Desc.colorAttachments[0].loadAction = .dontCare
            p2Desc.colorAttachments[0].storeAction = .store
            if hasCounters {
                p2Desc.sampleBufferAttachments[0].sampleBuffer = counterBuffer
                p2Desc.sampleBufferAttachments[0].startOfVertexSampleIndex = counterBase + 4
                p2Desc.sampleBufferAttachments[0].endOfVertexSampleIndex = MTLCounterDontSample
                p2Desc.sampleBufferAttachments[0].startOfFragmentSampleIndex = MTLCounterDontSample
                p2Desc.sampleBufferAttachments[0].endOfFragmentSampleIndex = counterBase + 5
            }
            guard let p2PSO = pass2Pipelines[tier.idtMode * 2 + (useDebugPass2 ? 1 : 0)],
                  let p2Enc = command.makeRenderCommandEncoder(descriptor: p2Desc) else {
                abortFrame(bufferIndex: bufferIndex, lease: lease, pendingScreenshot: pendingScreenshot)
                return
            }
            encodePass2(
                encoder: p2Enc, pipeline: p2PSO, mapped: mapped,
                mockOut: mockOut, uniforms: &uniforms)
            p2Enc.endEncoding()

            if let captureTexture,
               let capPSO = pass2ScreenshotPipelines[tier.idtMode] {
                let capPass = MTLRenderPassDescriptor()
                capPass.colorAttachments[0].texture = captureTexture
                capPass.colorAttachments[0].loadAction = .dontCare
                capPass.colorAttachments[0].storeAction = .store
                if let capEnc = command.makeRenderCommandEncoder(descriptor: capPass) {
                    encodePass2(
                        encoder: capEnc, pipeline: capPSO, mapped: mapped,
                        mockOut: mockOut, uniforms: &uniforms)
                    capEnc.endEncoding()
                }
            }
            drawable.addPresentedHandler { presented in
                self.queue.async {
                    let time = presented.presentedTime
                    self.frameFlow.wakeGate.presented(wakeToken, visible: time > 0)
                    if time > 0 {
                        if let previous = self.lastPresentedTime, time > previous {
                            if self.displayAudit.intervalMS.count >= 3600 { self.displayAudit.intervalMS.removeFirst() }
                            self.displayAudit.intervalMS.append((time - previous) * 1000)
                        }
                        self.lastPresentedTime = time
                        self.displayAudit.presentedFrames += 1
                    }
                }
            }
            command.present(drawable)
        }

        // --- Optional Diagnostic Audits (excluded during pure PoC 4 GPU benchmarking) ---
        if currentDiagnostics {
            memset(pyramidAuditBuffers[bufferIndex].contents(), 0, MemoryLayout<PyramidAuditResult>.stride)
            memset(mockAuditBuffers[bufferIndex].contents(), 0, MemoryLayout<MockEncodeAuditResult>.stride)

            if let diagEnc = command.makeComputeCommandEncoder() {
                diagEnc.setComputePipelineState(checksumPipeline)
                diagEnc.setTexture(lease.texture, index: 0)
                diagEnc.setBuffer(checksums[bufferIndex], offset: 0, index: 0)
                diagEnc.dispatchThreads(MTLSize(width: 256, height: 1, depth: 1),
                                        threadsPerThreadgroup: MTLSize(width: 64, height: 1, depth: 1))

                diagEnc.setComputePipelineState(auditPyramidPipeline)
                diagEnc.setTexture(pyramid.texPyr0A, index: 0)
                diagEnc.setTexture(pyramid.texPyr0B, index: 1)
                diagEnc.setTexture(pyramid.texPyr0C, index: 2)
                diagEnc.setBuffer(pyramidAuditBuffers[bufferIndex], offset: 0, index: 0)
                diagEnc.dispatchThreads(MTLSize(width: 256, height: 1, depth: 1),
                                        threadsPerThreadgroup: MTLSize(width: 64, height: 1, depth: 1))

                if let mockOut, let verifyPSO = verifyMockEncodePipelines[tier.idtMode] {
                    diagEnc.setComputePipelineState(verifyPSO)
                    diagEnc.setTexture(mockOut.luma, index: 0)
                    diagEnc.setTexture(mockOut.chroma, index: 1)
                    diagEnc.setBuffer(mockAuditBuffers[bufferIndex], offset: 0, index: 0)
                    diagEnc.dispatchThreads(MTLSize(width: 256, height: 1, depth: 1),
                                            threadsPerThreadgroup: MTLSize(width: 64, height: 1, depth: 1))
                }
                diagEnc.endEncoding()
            }
        }

        windowRef?.submitted += 1
        windowRef?.pendingSubmitted += 1

        let ranDiagnostics = currentDiagnostics
        let hadDrawable = (drawable != nil)
        let hadMockOut = (mockOut != nil)
        let capturedTexture = captureTexture
        let capturePTS = CMSampleBufferGetPresentationTimeStamp(sample)
        let captureDuration = CMSampleBufferGetDuration(sample)

        command.addCompletedHandler { completed in
            withExtendedLifetime((mapped, mockOut)) {
                var lutChecksumSum: UInt32 = 0
                var pyrAudit = PyramidAuditResult(nanCount: 0, infCount: 0, negCount: 0, maxHalationBits: 0)
                var mockAudit = MockEncodeAuditResult(
                    sampleCount: 0, rangeViolations: 0, lsbAlignmentViolations: 0, nonZeroLumaSamples: 0)
                if ranDiagnostics {
                    let partial = self.checksums[bufferIndex].contents().bindMemory(to: UInt32.self, capacity: 256)
                    lutChecksumSum = (0..<256).reduce(UInt32(0)) { $0 &+ partial[$1] }
                    pyrAudit = self.pyramidAuditBuffers[bufferIndex].contents()
                        .bindMemory(to: PyramidAuditResult.self, capacity: 1).pointee
                    if hadMockOut {
                        mockAudit = self.mockAuditBuffers[bufferIndex].contents()
                            .bindMemory(to: MockEncodeAuditResult.self, capacity: 1).pointee
                    }
                }

                self.queue.async {
                    self.updateGpuClockCalibrationIfNeeded()
                    let totalCmdMS = max(0, (completed.gpuEndTime - completed.gpuStartTime) * 1000.0)
                    var p0MS = 0.0
                    var p1MS = 0.0
                    var p2MS = 0.0
                    if let cb = self.counterBuffer,
                       let data = try? cb.resolveCounterRange(counterBase..<(counterBase + 6)) {
                        data.withUnsafeBytes { raw in
                            let stamps = raw.bindMemory(to: MTLCounterResultTimestamp.self)
                            if stamps.count >= 6 {
                                let t0 = stamps[0].timestamp
                                let t1 = stamps[1].timestamp
                                let t2 = stamps[2].timestamp
                                let t3 = stamps[3].timestamp
                                let t4 = stamps[4].timestamp
                                let t5 = stamps[5].timestamp
                                let err = UInt64.max
                                let d0 = (t0 != err && t1 != err && t1 >= t0) ? Double(t1 - t0) : 0
                                let d1 = (t2 != err && t3 != err && t3 >= t2) ? Double(t3 - t2) : 0
                                let d2 = (hadDrawable && t4 != err && t5 != err && t5 >= t4) ? Double(t5 - t4) : 0
                                if let secPerTick = self.gpuSecondsPerTick {
                                    p0MS = d0 * secPerTick * 1000.0
                                    p1MS = d1 * secPerTick * 1000.0
                                    p2MS = d2 * secPerTick * 1000.0
                                } else if !ranDiagnostics {
                                    let tLast = (hadDrawable && t5 != err && t5 > t0) ? t5 : t3
                                    if t0 != err && tLast != err && tLast > t0 {
                                        let scale = totalCmdMS / Double(tLast - t0)
                                        p0MS = d0 * scale
                                        p1MS = d1 * scale
                                        p2MS = d2 * scale
                                    }
                                }
                            }
                        }
                    }

                    self.frameFlow.wakeGate.completed(wakeToken, success: completed.status == .completed)
                    if completed.status == .completed {
                        if let currentRecording, let mockOut {
                            currentRecording.submitFrame(mockOut, presentationTime: capturePTS, duration: captureDuration)
                        }
                        self.telemetry.rendered += 1
                        self.telemetry.lastGeneration = lease.generation
                        self.telemetry.lastPass0MS = p0MS
                        self.telemetry.lastPass1MS = p1MS
                        self.telemetry.lastPass2MS = p2MS
                        self.telemetry.lastTotalGpuMS = totalCmdMS

                        windowRef?.completed += 1
                        windowRef?.pass0Samples.append(p0MS)
                        windowRef?.pass1Samples.append(p1MS)
                        windowRef?.pass2Samples.append(p2MS)
                        windowRef?.totalGpuSamples.append(totalCmdMS)

                        if ranDiagnostics {
                            self.telemetry.checksumFrames += 1
                            windowRef?.checksumFrames += 1
                            if lutChecksumSum != lease.checksum {
                                self.telemetry.tearingErrors += 1
                                windowRef?.tearingErrors += 1
                            }
                            self.telemetry.pyramidAudit.auditedFrames += 1
                            self.telemetry.pyramidAudit.nanCount += UInt64(pyrAudit.nanCount)
                            self.telemetry.pyramidAudit.infCount += UInt64(pyrAudit.infCount)
                            self.telemetry.pyramidAudit.negCount += UInt64(pyrAudit.negCount)
                            let frameMaxHal = Float(bitPattern: pyrAudit.maxHalationBits)
                            if frameMaxHal.isFinite && frameMaxHal > self.telemetry.pyramidAudit.maxHalation {
                                self.telemetry.pyramidAudit.maxHalation = frameMaxHal
                            }
                            if let w = windowRef {
                                w.pyramidAudit.auditedFrames += 1
                                w.pyramidAudit.nanCount += UInt64(pyrAudit.nanCount)
                                w.pyramidAudit.infCount += UInt64(pyrAudit.infCount)
                                w.pyramidAudit.negCount += UInt64(pyrAudit.negCount)
                                if frameMaxHal.isFinite && frameMaxHal > w.pyramidAudit.maxHalation {
                                    w.pyramidAudit.maxHalation = frameMaxHal
                                }
                            }
                            if hadMockOut {
                                self.telemetry.mockEncodeAudit.auditedFrames += 1
                                self.telemetry.mockEncodeAudit.samplesChecked += UInt64(mockAudit.sampleCount)
                                self.telemetry.mockEncodeAudit.rangeViolations += UInt64(mockAudit.rangeViolations)
                                self.telemetry.mockEncodeAudit.lsbAlignmentViolations += UInt64(mockAudit.lsbAlignmentViolations)
                                if mockAudit.nonZeroLumaSamples > 0 {
                                    self.telemetry.mockEncodeAudit.nonZeroLumaFrames += 1
                                }
                                if let w = windowRef {
                                    w.mockEncodeAudit.auditedFrames += 1
                                    w.mockEncodeAudit.samplesChecked += UInt64(mockAudit.sampleCount)
                                    w.mockEncodeAudit.rangeViolations += UInt64(mockAudit.rangeViolations)
                                    w.mockEncodeAudit.lsbAlignmentViolations += UInt64(mockAudit.lsbAlignmentViolations)
                                    if mockAudit.nonZeroLumaSamples > 0 {
                                        w.mockEncodeAudit.nonZeroLumaFrames += 1
                                    }
                                }
                            }
                        }
                    } else {
                        self.telemetry.gpuErrors += 1
                        windowRef?.gpuErrors += 1
                        if self.telemetry.errors.count < 20 {
                            self.telemetry.errors.append(completed.error?.localizedDescription ?? "GPU command failed")
                        }
                    }

                    self.ring.release(lease)
                    self.freeBuffers.append(bufferIndex)
                    self.activeInFlight -= 1
                    self.frameFlow.endFrame()

                    if self.telemetry.rendered % 60 == 0 {
                        self.mapper.flushCache()
                    }
                    if let w = windowRef {
                        w.pendingSubmitted -= 1
                        if w.pendingSubmitted == 0, let cont = w.endContinuation {
                            w.endContinuation = nil
                            cont.resume(returning: self.finalizeWindow(w))
                        }
                    }
                    if self.freeBuffers.count == 3 && self.activeInFlight == 0 {
                        self.mapper.flushCache()
                        self.drainWaiters.forEach { $0.resume() }
                        self.drainWaiters.removeAll()
                    }
                }
            }

            if let pendingScreenshot {
                do {
                    guard completed.status == .completed, let capturedTexture else {
                        throw NSError(domain: "Halation65.Screenshot", code: 3)
                    }
                    pendingScreenshot(.success(try Self.writePNG(capturedTexture, viewMode: currentDebugView)))
                } catch {
                    pendingScreenshot(.failure(error))
                }
            }
        }
        command.commit()
    }

    private func encodePass2(
        encoder: MTLRenderCommandEncoder,
        pipeline: MTLRenderPipelineState,
        mapped: MappedCameraFrame,
        mockOut: MappedCameraFrame?,
        uniforms: inout FrameUniforms
    ) {
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(pyramid.texPreview1080p, index: 0)
        encoder.setFragmentTexture(mapped.luma, index: 1)
        encoder.setFragmentTexture(pyramid.texPyr0A, index: 2)
        encoder.setFragmentTexture(pyramid.texPyr0B, index: 3)
        encoder.setFragmentTexture(pyramid.texPyr0C, index: 4)
        encoder.setFragmentTexture(mockOut?.luma ?? mapped.luma, index: 5)
        encoder.setFragmentTexture(mockOut?.chroma ?? mapped.chroma, index: 6)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<FrameUniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    }

    private func abortFrame(
        bufferIndex: Int,
        lease: LutTextureRing.Lease,
        pendingScreenshot: ((Result<URL, Error>) -> Void)?
    ) {
        freeBuffers.append(bufferIndex)
        activeInFlight -= 1
        ring.release(lease)
        frameFlow.endFrame()
        telemetry.gpuErrors += 1
        activeWindow?.gpuErrors += 1
        pendingScreenshot?(.failure(NSError(domain: "Halation65.Render", code: 3)))
    }

    private static func writePNG(_ texture: MTLTexture, viewMode: DebugViewMode) throws -> URL {
        let row = texture.width * 4
        var bytes = [UInt8](repeating: 0, count: row * texture.height)
        texture.getBytes(&bytes, bytesPerRow: row,
                         from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
        let data = Data(bytes) as CFData
        guard let provider = CGDataProvider(data: data),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let image = CGImage(
                  width: texture.width,
                  height: texture.height,
                  bitsPerComponent: 8,
                  bitsPerPixel: 32,
                  bytesPerRow: row,
                  space: space,
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue)
                      .union(.byteOrder32Little),
                  provider: provider,
                  decode: nil,
                  shouldInterpolate: false,
                  intent: .defaultIntent),
              let png = UIImage(cgImage: image).pngData() else {
            throw NSError(domain: "Halation65.Screenshot", code: 4)
        }
        let directory = try M0ReportStore.directory()
        let tag: String
        switch viewMode {
        case .stripes10Bit: tag = "stripes"
        case .pyr0A: tag = "pyr0a"
        case .pyr0CHalation: tag = "pyr0c"
        case .nanOverlay: tag = "nan"
        case .mockEncodeReadback: tag = "mockenc"
        case .normal: tag = "normal"
        }
        let url = directory.appendingPathComponent("m0_batch2_\(tag)_\(Int(Date().timeIntervalSince1970)).png")
        try png.write(to: url, options: .atomic)
        return url
    }
}
