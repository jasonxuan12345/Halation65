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
    private let pass0: PyramidPipeline
    private let pass1: OpticalPipeline
    private var focalScale = FocalBreathingScale()
    private var verifyMockEncodePipelines: [Int: MTLComputePipelineState] = [:]
    private let pass2: DisplayPipeline
    private var assistLut: MTLTexture?
    // Owned on main; the layer format is configured only while capture is drained.
    private var displayRefresh: DisplayRefreshController?
    private var surfaceMode: DisplaySurfaceMode = .sdr
    private var attachedSurfaceMode: DisplaySurfaceMode = .sdr // main only
    private var attachedLayer: CAMetalLayer? // main only; never transferred between actors
    // An immutable reference transfer, not permission to mutate the LUT storage.
    private struct AssistLutBinding: @unchecked Sendable {
        let texture: MTLTexture?
    }
    private var captureFPS = 30

    private let queue = DispatchQueue(label: "com.halation65.m0.render", qos: .userInteractive)
    private var layer: CAMetalLayer?
    private var recording: M0RecordingProbe?
    private var sleeping = false
    private var previewInterval = 0.0
    private var lastPreviewRequest = -Double.infinity
    private var displayAudit = M0DisplayAudit()
    private var presentationTraceEnabled = false
    private var presentationTrace: [DisplayPresentationEvent] = []
    private var displayPower = DisplayPowerState()
    private var cinema = false
    private var rotationQuadrants: UInt32 = 1
    private var cropMin = SIMD2<Float>(0, 0)
    private var cropMax = SIMD2<Float>(1, 1)
    private var lastPresentedTime: Double?
    private var lastCapturePTS: Double?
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
    private var profileFrameRequest: (id: UUID, reply: CheckedContinuation<Bool, Never>)?
    private var profileFrame: MappedCameraFrame?
    private var liveProfileCase: M2LiveGPUCase?
    private var inlineProbes: M2InlineProbes?
    private var liveProfileTargets: [MTLTexture] = []
    private var profilePrivateMaster: [(MTLTexture, MTLTexture)] = []
    private var pass1Replay: M2Pass1Replay?
    private var activeWindow: ActiveWindow?
    private var nextWindowId: UInt64 = 1
    private var frameSequenceId: UInt32 = 0
    private var routeAuditCaptured = false

    private let counterBuffer: MTLCounterSampleBuffer?
    private let calibrationStartCpu: UInt64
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
        var liveProfileFrames: [M2LiveGPUFrame]?
        var liveProfileDrops: [M2LiveGPUDrop]?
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
              let checksumFn = library.makeFunction(name: "m0LutChecksum"),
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
        self.pass0 = try PyramidPipeline(device: device, library: library, resources: pyramid)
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

        // Build static Pass 1 PSOs + Mock Encode Verification PSOs
        for tier in CaptureTier.allCases {
            let vValues = MTLFunctionConstantValues()
            var vMode = UInt32(tier.idtMode)
            vValues.setConstantValue(&vMode, type: .uint, index: Int(kFC_BaseplateMode.rawValue))
            let vFn = try library.makeFunction(name: "m0VerifyMockEncode", constantValues: vValues)
            verifyMockEncodePipelines[tier.idtMode] = try device.makeComputePipelineState(function: vFn)

        }
        self.pass1 = try OpticalPipeline(device: device, library: library)

        self.pass2 = try DisplayPipeline(device: device, library: library)

        // Optional per-pass stage-boundary counter sampling
        var resolvedCounterBuffer: MTLCounterSampleBuffer?
        if device.supportsCounterSampling(.atStageBoundary),
           let timestampSet = device.counterSets?.first(where: { $0.name == MTLCommonCounterSet.timestamp.rawValue }) {
            let csDesc = MTLCounterSampleBufferDescriptor()
            csDesc.counterSet = timestampSet
            csDesc.storageMode = .shared
            csDesc.sampleCount = 3 * 16
            resolvedCounterBuffer = try? device.makeCounterSampleBuffer(descriptor: csDesc)
        }
        self.counterBuffer = resolvedCounterBuffer
        self.telemetry.counterSamplingSupported = (resolvedCounterBuffer != nil)
        self.displayAudit.intervalMS.reserveCapacity(36_064)
        self.displayAudit.sourceIntervalMS.reserveCapacity(40_064)
        let clock = device.sampleTimestamps()
        self.calibrationStartCpu = clock.cpu
        self.calibrationStartGpu = clock.gpu

        self.quadValidation = try M0QuadValidation.run(
            device: device, queue: commands, library: library, shuffleFunction: quadTestFn,
            mapper: mapper, preview: pyramid.texPreview1080p,
            pool10Bit: mockPool10Bit, pool8Bit: mockPool8Bit)
    }

    private static func focalPixels(_ sample: CMSampleBuffer) -> Float? {
        guard let bytes = CMGetAttachment(sample, key: kCMSampleBufferAttachmentKey_CameraIntrinsicMatrix,
            attachmentModeOut: nil) as? Data, bytes.count >= MemoryLayout<simd_float3x3>.size else { return nil }
        var matrix = matrix_identity_float3x3
        _ = withUnsafeMutableBytes(of: &matrix) { bytes.copyBytes(to: $0) }
        return matrix.columns.0.x
    }

    func attach(_ layer: CAMetalLayer) {
        attachedLayer = layer
        layer.device = device
        layer.pixelFormat = attachedSurfaceMode == .sdr ? .bgr10a2Unorm : .rgba16Float
        layer.colorspace = CGColorSpace(name: attachedSurfaceMode == .sdr ? CGColorSpace.itur_709 : CGColorSpace.extendedLinearSRGB)
        layer.wantsExtendedDynamicRangeContent = attachedSurfaceMode != .sdr
        layer.framebufferOnly = false
        layer.drawableSize = CGSize(width: 1080, height: 1920)
        layer.maximumDrawableCount = 3
        layer.allowsNextDrawableTimeout = true
        displayRefresh = DisplayRefreshController()
        displayRefresh?.update(limited: false, captureFPS: 30)
        queue.async { self.layer = layer }
    }

    func configure(
        tier: CaptureTier,
        captureFPS: Int,
        workMode: PipelineWorkMode,
        debugViewMode: DebugViewMode,
        diagnosticAuditsEnabled: Bool,
        opticalParams: OpticalControlParams
    ) async {
        await withCheckedContinuation { continuation in
            queue.async {
                self.focalScale.reset()
                self.tier = tier
                self.captureFPS = captureFPS
                let limited = self.displayPower.limited
                DispatchQueue.main.async { self.displayRefresh?.update(limited: limited, captureFPS: captureFPS) }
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

    // Value-only runtime endpoint for M3/M5; the render queue owns mutation.
    func updateOpticalControls(_ controls: H65OpticalControls) {
        func bounded(_ value: Float, _ lower: Float, _ upper: Float) -> Float {
            CameraControlLimits.clamp(value,lower:lower,upper:upper)
        }
        let params = OpticalControlParams(desharpStrength: bounded(controls.desharp,0,1),
            invLtmStrength: bounded(controls.inverseLTM,0,1), halationStrength: bounded(controls.halation,0,1),
            halationDampRate: bounded(controls.halationDamping,0,16), vignetteStrength: bounded(controls.vignette,0,1),
            grainSigma: bounded(controls.grainSigma,0,0.04), previewGrainCompGain: bounded(controls.previewGrainCompensation,0.8,2),
            chromaOffsetScale: bounded(controls.chromaOffsetScale,0,2), seriousThermal1Tap: controls.seriousThermal1Tap != 0)
        queue.async { self.opticalParams = params }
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
            let changed = self.displayPower.limited != clampToSDR
            self.previewInterval = interval
            self.displayPower.update(limited: clampToSDR, cinema: self.cinema, at: CACurrentMediaTime())
            if changed {
                let fps = self.captureFPS
                DispatchQueue.main.async { self.displayRefresh?.update(limited: clampToSDR, captureFPS: fps) }
            }
        }
    }

    // Call only after stopping capture and drain(); never from a thermal policy.
    func configureDisplaySurface(_ mode: DisplaySurfaceMode) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            queue.async {
                guard self.sleeping, self.activeInFlight == 0, self.recording == nil else {
                    c.resume(throwing: NSError(domain: "M2.DisplaySurface", code: 1,
                        userInfo: [NSLocalizedDescriptionKey: "显示格式变更需先停止采集并排空 GPU，且不能正在录制"]))
                    return
                }
                c.resume()
            }
        }
        await MainActor.run {
            guard self.attachedSurfaceMode != mode else { return }
            self.attachedSurfaceMode = mode
            self.attachedLayer?.pixelFormat = mode == .sdr ? .bgr10a2Unorm : .rgba16Float
            self.attachedLayer?.colorspace = CGColorSpace(name: mode == .sdr ? CGColorSpace.itur_709 : CGColorSpace.extendedLinearSRGB)
            self.attachedLayer?.wantsExtendedDynamicRangeContent = mode != .sdr
        }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            queue.async {
                self.surfaceMode = mode
                self.displayAudit.extendedDynamicRangeEnabled = mode != .sdr
                c.resume()
            }
        }
    }

    // Monitor-only controls; never enter Pass 0/1 or encoded master buffers.
    func setMonitorControls(cinema: Bool, rotation: UInt32, aspect: Float?) {
        queue.async {
            self.cinema = cinema
            self.displayPower.update(limited: self.displayPower.limited, cinema: cinema, at: CACurrentMediaTime())
            self.rotationQuadrants = rotation & 3
            let height = aspect.map { min(1, (16.0 / 9.0) / max(1, $0)) } ?? 1
            self.cropMin = SIMD2(0, (1 - height) * 0.5)
            self.cropMax = SIMD2(1, (1 + height) * 0.5)
        }
    }

    // Caller supplies an immutable, shader-readable display-signal RGB LUT.
    // The command buffer retains the bound texture through GPU completion.
    func setAssistLut(_ texture: MTLTexture?) async throws {
        if let texture {
            guard texture.device.registryID == device.registryID, texture.textureType == .type3D,
                  texture.pixelFormat == .rgba16Float, texture.width == 33, texture.height == 33,
                  texture.depth == 33, texture.usage.contains(.shaderRead) else {
                throw NSError(domain: "M2.AssistLut", code: 1)
            }
        }
        let binding = AssistLutBinding(texture: texture)
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            queue.async { self.assistLut = binding.texture; c.resume() }
        }
    }

    func displaySnapshot() async -> M0DisplayAudit {
        await withCheckedContinuation { continuation in
            queue.async {
                var result = self.displayAudit
                result.requestedIntervalSeconds = self.previewInterval
                let values = self.displayPower.values(at: CACurrentMediaTime())
                result.displayClamp = values.x
                result.cinemaDimFactor = values.y
                result.surfaceMode = self.surfaceMode.rawValue
                continuation.resume(returning: result)
            }
        }
    }

    func resetDisplayIntervals() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            queue.async {
                self.displayAudit.intervalMS.removeAll(keepingCapacity: true)
                self.displayAudit.sourceIntervalMS.removeAll(keepingCapacity: true)
                self.lastPresentedTime = nil
                self.lastCapturePTS = nil
                c.resume()
            }
        }
    }

    func setPresentationTrace(_ enabled: Bool) async -> [DisplayPresentationEvent] {
        await withCheckedContinuation { c in
            queue.async {
                self.presentationTraceEnabled = enabled
                if enabled {
                    self.presentationTrace.removeAll(keepingCapacity: true)
                    self.presentationTrace.reserveCapacity(4096)
                }
                c.resume(returning: self.presentationTrace)
            }
        }
    }

    func displayVisibility() async -> DisplayVisibilitySample {
        await MainActor.run {
            let view = self.attachedLayer?.delegate as? UIView
            let window = view?.window
            var hidden = false
            var fraction = 0.0
            if let view, let window {
                let rect = view.convert(view.bounds, to: window)
                var clipped = rect.intersection(window.bounds)
                var ancestor: UIView? = view
                while let current = ancestor {
                    hidden = hidden || current.isHidden || current.alpha <= 0.01
                    if current.clipsToBounds {
                        clipped = clipped.intersection(current.convert(current.bounds, to: window))
                    }
                    ancestor = current.superview
                }
                let area = rect.width * rect.height
                if area > 0 && !clipped.isNull && !hidden {
                    fraction = Double(clipped.width * clipped.height / area)
                }
            }
            return DisplayVisibilitySample(hostTime: CACurrentMediaTime(),
                appState: UIApplication.shared.applicationState.rawValue,
                sceneState: window?.windowScene?.activationState.rawValue ?? -1,
                hasWindow: window != nil, visibleFraction: fraction, hidden: hidden,
                brightness: Double(window?.windowScene?.screen.brightness ?? 0),
                extendedRange: self.attachedLayer?.wantsExtendedDynamicRangeContent ?? false,
                pixelFormat: self.attachedLayer?.pixelFormat.rawValue ?? 0)
        }
    }

    func receive(_ sample: CMSampleBuffer) {
        let receivedHostTime = CACurrentMediaTime()
        let pts = CMSampleBufferGetPresentationTimeStamp(sample)
        queue.async {
            self.recording?.observeCapturePTS(pts)
            let time = CMTimeGetSeconds(pts)
            if time.isFinite {
                if let last = self.lastCapturePTS, time > last {
                    if self.displayAudit.sourceIntervalMS.count >= 40_000 { self.displayAudit.sourceIntervalMS.removeFirst() }
                    self.displayAudit.sourceIntervalMS.append((time-last)*1000)
                }
                self.lastCapturePTS = time
            }
        }
        guard frameFlow.tryBeginFrame() else {
            queue.async {
                self.telemetry.received += 1
                self.frameSequenceId &+= 1
                self.telemetry.inFlightDrops += 1
                self.activeWindow?.inFlightDrops += 1
                self.appendLiveProfileDrop(kind: "inFlight", hostTime: receivedHostTime, pts: pts, reason: nil)
            }
            return
        }
        queue.async { self.render(sample, receivedHostTime: receivedHostTime) }
    }

    func dropped(_ sample: CMSampleBuffer) {
        let hostTime = CACurrentMediaTime()
        let pts = CMSampleBufferGetPresentationTimeStamp(sample)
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
            self.appendLiveProfileDrop(kind: "capture", hostTime: hostTime, pts: pts, reason: reason)
        }
    }

    private func appendLiveProfileDrop(kind: String, hostTime: Double, pts: CMTime, reason: String?) {
        guard let window = activeWindow, let count = window.liveProfileDrops?.count, count < 1200 else { return }
        let source = CMTimeGetSeconds(pts)
        window.liveProfileDrops?.append(M2LiveGPUDrop(kind: kind, hostTime: hostTime,
            sourcePTS: source.isFinite ? source : nil, reason: reason))
    }

    func snapshot() async -> RenderTelemetry {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: self.telemetry) }
        }
    }

    func beginWindow(collectLiveProfile: Bool = false) async {
        await withCheckedContinuation { continuation in
            queue.async {
                let id = self.nextWindowId
                self.nextWindowId += 1
                self.activeWindow = ActiveWindow(
                    id: id,
                    startDate: Date(),
                    startMediaTime: CACurrentMediaTime(),
                    baseline: self.telemetry)
                if collectLiveProfile {
                    self.activeWindow?.liveProfileFrames = []
                    self.activeWindow?.liveProfileDrops = []
                }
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
            endSnapshot: self.telemetry,
            liveProfileFrames: window.liveProfileFrames,
            liveProfileDrops: window.liveProfileDrops)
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
        let clock = device.sampleTimestamps()
        if let ms = PyramidDiagnosticMath.millisecondsPerTick(cpuStart: calibrationStartCpu, cpuEnd: clock.cpu,
            gpuStart: calibrationStartGpu, gpuEnd: clock.gpu) { gpuSecondsPerTick = ms / 1000 }
    }

    private func render(_ sample: CMSampleBuffer, receivedHostTime: Double) {
        let windowRef = activeWindow
        let collectLiveProfile = windowRef?.liveProfileFrames != nil
        let renderStart = collectLiveProfile ? CACurrentMediaTime() : 0
        let profileCase = liveProfileCase
        let seq = frameSequenceId
        frameSequenceId &+= 1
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
        if let request = profileFrameRequest {
            profileFrameRequest = nil
            profileFrame = mapped
            request.reply.resume(returning: true)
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

        let currentRecording = recording
        let now = CACurrentMediaTime()
        let parityCadence = displayPower.limited && captureFPS == 60 && workMode == .recDualOut
        let previewDue = parityCadence
            ? !displayPower.skipsRecordingPreview(sequence: seq, captureFPS: captureFPS)
            : now - lastPreviewRequest >= previewInterval
        let currentWorkMode: PipelineWorkMode = profileCase?.output == .masterOnly ||
            (workMode == .recDualOut && !previewDue)
            ? .recNoPreviewWrite : workMode
        let needsDrawable = currentWorkMode != .recNoPreviewWrite && previewDue &&
            (profileCase == nil || profileCase?.output == .screen)
        let oddFairRecording = parityCadence && (seq & 1) == 1
        if oddFairRecording { displayAudit.oddFairRecordingFrames += 1 }
        if currentWorkMode == .recNoPreviewWrite { displayAudit.noPreviewFrames += 1 }
        if !previewDue { displayAudit.suppressedFrames += 1 }
        let drawable: CAMetalDrawable?
        let drawableRequest = collectLiveProfile && needsDrawable ? CACurrentMediaTime() : nil
        if needsDrawable {
            displayAudit.drawableRequests += 1
            if oddFairRecording { displayAudit.oddDrawableRequests += 1 }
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
        let drawableWaitMS = drawableRequest.map { (CACurrentMediaTime() - $0) * 1000 }

        var mockOut: MappedCameraFrame?
        let usesPrivateMaster = profileCase?.privateMaster == true && currentRecording == nil
        if currentWorkMode != .idle1080p && !usesPrivateMaster {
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

        let enableHist = (seq % 4) == 0
        // The frame owns its histogram slot through GPU completion + CPU read.
        let histSlot = bufferIndex

        let currentDebugView = debugViewMode
        let currentDiagnostics = diagnosticAuditsEnabled
        let topLeft = mapped.chromaTopLeft
        var uniforms = modulator.makeUniforms(
            tier: tier,
            topLeftChroma: topLeft,
            params: opticalParams,
            rotationQuadrants: rotationQuadrants,
            histSlot: UInt32(histSlot),
            frameSeq: seq,
            debugViewMode: currentDebugView.rawValue,
            focalLengthNormScale: focalScale.update(focalPixels: Self.focalPixels(sample)))

        let displayValues = displayPower.values(at: now)
        uniforms.maxEdrHeadroom = displayValues.x
        uniforms.cinemaDimFactor = displayValues.y
        let pendingScreenshot = drawable == nil ? nil : screenshot
        if drawable != nil { screenshot = nil }
        var captureTexture: MTLTexture?
        if pendingScreenshot != nil, let d = drawable {
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .bgra8Unorm, width: d.texture.width, height: d.texture.height, mipmapped: false)
            desc.storageMode = .shared
            desc.usage = [.renderTarget, .shaderRead]
            captureTexture = device.makeTexture(descriptor: desc)
        }

        let counterBase = bufferIndex * 16
        let frameCounters = profileCase?.sampleCounters == false ? nil : counterBuffer
        let hasCounters = frameCounters != nil
        let recordingTransfer = tier != .b && (profileCase?.recordingTransfer ?? (currentRecording != nil))
        let thermalOneTap = profileCase?.oneTap ?? opticalParams.seriousThermal1Tap
        let inputSurfaceID = collectLiveProfile ? mapped.ioSurfaceID : nil
        let outputSurfaceID = collectLiveProfile ? mockOut?.ioSurfaceID : nil
        let master = usesPrivateMaster ? profilePrivateMaster[bufferIndex] : nil

        // Pass 0 executes on EVERY encoded frame; only histogram work is 1/4.
        do {
            try pass0.encode(command: command, luma: mapped.luma, uniforms: &uniforms,
                mode: tier.idtMode, histogram: enableHist, slot: histSlot,
                counters: frameCounters, counterBase: counterBase)
        } catch {
            abortFrame(bufferIndex: bufferIndex, lease: lease, pendingScreenshot: pendingScreenshot)
            return
        }

        // Probe windows intentionally add load to the same command as the real frame.
        do {
            if profileCase?.inlineProbes == true {
                try inlineProbes?.encode(command, bandwidthOnly: false, slot: bufferIndex, sequence: seq,
                    counters: frameCounters, base: counterBase + 6)
            }
        } catch {
            abortFrame(bufferIndex: bufferIndex, lease: lease, pendingScreenshot: pendingScreenshot)
            return
        }
        // --- Pass 1: Spatial 3-band optical pipeline + LUT + IDLE / REC DualOut / NoPreviewWrite ---
        do {
            try pass1.encode(command: command, tier: tier, mode: currentWorkMode, topLeft: topLeft,
                serious: thermalOneTap, recordingTransfer: recordingTransfer,
                uniforms: &uniforms, textures: [mapped.luma, mapped.chroma, lease.texture,
                    pyramid.texPyr0B, pyramid.texPyr0C, pyramid.texBlueNoise, pyramid.texPreview1080p,
                    master?.0 ?? mockOut?.luma, master?.1 ?? mockOut?.chroma],
                counters: frameCounters, counterBase: counterBase + 2, variant: profileCase?.variant ?? .foundation)
            if profileCase?.pass1Copies == 2 {
                try pass1.encode(command: command, tier: tier, mode: currentWorkMode, topLeft: topLeft,
                    serious: thermalOneTap, recordingTransfer: recordingTransfer, uniforms: &uniforms,
                    textures: [mapped.luma, mapped.chroma, lease.texture, pyramid.texPyr0B, pyramid.texPyr0C,
                        pyramid.texBlueNoise, pyramid.texPreview1080p, master?.0 ?? mockOut?.luma, master?.1 ?? mockOut?.chroma],
                    counters: frameCounters, counterBase: counterBase + 10)
            }
            if profileCase?.inlineProbes == true {
                try inlineProbes?.encode(command, bandwidthOnly: true, slot: bufferIndex, sequence: seq,
                    counters: frameCounters, base: counterBase + 8)
            }
        } catch {
            abortFrame(bufferIndex: bufferIndex, lease: lease, pendingScreenshot: pendingScreenshot)
            return
        }

        // --- Pass 2: 1-Tap display (skipped in REC_NoPreviewWrite unless capturing PNG) ---
        // Apply monitor crop only after Pass 1 copied its uniforms: its grain
        // phase also uses cropGate, so changing it earlier would alter the master.
        uniforms.cropGateMinUV = cropMin
        uniforms.cropGateMaxUV = cropMax
        let useDebugPass2 = (currentDebugView != .normal)
        let offscreen = profileCase?.output == .offscreen && currentWorkMode == .recDualOut
            ? liveProfileTargets[bufferIndex] : nil
        let previewTarget = drawable?.texture ?? offscreen
        let encodedPreview = previewTarget != nil
        if let previewTarget {
            let p2Desc = MTLRenderPassDescriptor()
            p2Desc.colorAttachments[0].texture = previewTarget
            p2Desc.colorAttachments[0].loadAction = .dontCare
            p2Desc.colorAttachments[0].storeAction = .store
            if hasCounters {
                p2Desc.sampleBufferAttachments[0].sampleBuffer = frameCounters
                p2Desc.sampleBufferAttachments[0].startOfVertexSampleIndex = counterBase + 4
                p2Desc.sampleBufferAttachments[0].endOfVertexSampleIndex = MTLCounterDontSample
                p2Desc.sampleBufferAttachments[0].startOfFragmentSampleIndex = MTLCounterDontSample
                p2Desc.sampleBufferAttachments[0].endOfFragmentSampleIndex = counterBase + 5
            }
            guard let p2PSO = pass2.state(tier: tier, debug: useDebugPass2, assist: assistLut != nil,
                                        format: previewTarget.pixelFormat),
                  let p2Enc = command.makeRenderCommandEncoder(descriptor: p2Desc) else {
                abortFrame(bufferIndex: bufferIndex, lease: lease, pendingScreenshot: pendingScreenshot)
                return
            }
            encodePass2(
                encoder: p2Enc, pipeline: p2PSO, mapped: mapped,
                mockOut: mockOut, uniforms: &uniforms)
            p2Enc.endEncoding()
            displayAudit.pass2Encoded += 1
            if oddFairRecording { displayAudit.oddPass2Encoded += 1 }
        }
        if let drawable {
            if let captureTexture,
               let capPSO = pass2.state(tier: tier, debug: true, assist: assistLut != nil, format: .bgra8Unorm) {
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
            displayAudit.pendingPresentations += 1
            let sourcePTS = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sample))
            let traceThisFrame = presentationTraceEnabled
            drawable.addPresentedHandler { presented in
                // Snapshot in the callback, before hopping to the render queue.
                let time = presented.presentedTime
                let callbackTime = CACurrentMediaTime()
                self.queue.async {
                    self.displayAudit.pendingPresentations -= 1
                    self.displayAudit.presentationCallbacks += 1
                    if time <= 0 { self.displayAudit.nonPositivePresentationTimes += 1 }
                    if traceThisFrame {
                        if self.presentationTrace.count < 4096 {
                            self.presentationTrace.append(DisplayPresentationEvent(frameSequence: seq,
                                requestHostTime: now, sourcePTS: sourcePTS, callbackHostTime: callbackTime,
                                presentedHostTime: time, renderQueueHostTime: CACurrentMediaTime(),
                                deferredPresentedHostTime: presented.presentedTime))
                        } else { self.displayAudit.presentationTraceOverflow += 1 }
                    }
                    self.frameFlow.wakeGate.presented(wakeToken, visible: time > 0)
                    if time > 0 {
                        if let previous = self.lastPresentedTime, time > previous {
                            if self.displayAudit.intervalMS.count >= 36_000 { self.displayAudit.intervalMS.removeFirst() }
                            self.displayAudit.intervalMS.append((time - previous) * 1000)
                        }
                        self.lastPresentedTime = time
                        self.displayAudit.presentedFrames += 1
                    }
                }
            }
            if displayPower.limited {
                command.present(drawable, afterMinimumDuration: DisplayPowerState.minimumDuration)
                displayAudit.minimumDurationPresents += 1
            } else { command.present(drawable) }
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
        let masterOnly = currentWorkMode == .recNoPreviewWrite
        let hadMockOut = (mockOut != nil)
        let capturedTexture = captureTexture
        let capturePTS = CMSampleBufferGetPresentationTimeStamp(sample)
        let captureDuration = CMSampleBufferGetDuration(sample)

        let commitHostTime = collectLiveProfile ? CACurrentMediaTime() : 0
        command.addCompletedHandler { completed in
            let callbackHostTime = collectLiveProfile ? CACurrentMediaTime() : 0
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
                    var stageTicks: [String]?
                    if hasCounters, let cb = self.counterBuffer,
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
                                if collectLiveProfile {
                                    stageTicks = [t0, t1, t2, t3].map(String.init)
                                    if encodedPreview { stageTicks?.append(contentsOf: [t4, t5].map(String.init)) }
                                }
                                let err = UInt64.max
                                let d0 = (t0 != err && t1 != err && t1 >= t0) ? Double(t1 - t0) : 0
                                let d1 = (t2 != err && t3 != err && t3 >= t2) ? Double(t3 - t2) : 0
                                let d2 = (encodedPreview && t4 != err && t5 != err && t5 >= t4) ? Double(t5 - t4) : 0
                                if let secPerTick = self.gpuSecondsPerTick {
                                    p0MS = d0 * secPerTick * 1000.0
                                    p1MS = d1 * secPerTick * 1000.0
                                    p2MS = d2 * secPerTick * 1000.0
                                } else if !ranDiagnostics {
                                    let tLast = (encodedPreview && t5 != err && t5 > t0) ? t5 : t3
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

                    if let w = windowRef, let count = w.liveProfileFrames?.count, count < 1200 {
                        let pts = CMTimeGetSeconds(capturePTS)
                        let started = completed.gpuStartTime
                        let ended = completed.gpuEndTime
                        let validTiming = started.isFinite && ended.isFinite && started > 0 && ended > started
                        w.liveProfileFrames?.append(M2LiveGPUFrame(sequence: seq, capturePTS: pts.isFinite ? pts : nil,
                            receivedHostTime: receivedHostTime, renderStart: renderStart,
                            drawableWaitMS: drawableWaitMS, commitHostTime: commitHostTime,
                            gpuStart: validTiming ? started : nil, gpuEnd: validTiming ? ended : nil,
                            callbackHostTime: callbackHostTime, completionQueueHostTime: CACurrentMediaTime(),
                            completed: completed.status == .completed, sampledCounters: hasCounters,
                            stageTicks: stageTicks, gpuSecondsPerTick: hasCounters ? self.gpuSecondsPerTick : nil,
                            histogram: enableHist, encodedPreview: encodedPreview, drewToScreen: hadDrawable,
                            masterOnly: masterOnly, recordingTransfer: recordingTransfer,
                            thermalOneTap: thermalOneTap, histogramSlot: histSlot, lutGeneration: lease.generation,
                            displayHeadroom: displayValues.x, displayDimFactor: displayValues.y,
                            inputSurfaceID: inputSurfaceID, outputSurfaceID: outputSurfaceID,
                            probeTicks: profileCase?.inlineProbes == true ? M2InlineProbes.ticks(frameCounters,
                                range: (counterBase + 6)..<(counterBase + (profileCase?.pass1Copies == 2 ? 12 : 10))) : nil,
                            inlineProbeResult: profileCase?.inlineProbes == true ? self.inlineProbes?.result(slot: bufferIndex) : nil))
                    }
                    self.frameFlow.wakeGate.completed(wakeToken, success: completed.status == .completed)
                    if completed.status == .completed {
                        if let currentRecording, let mockOut {
                            currentRecording.submitFrame(mockOut, presentationTime: capturePTS, duration: captureDuration)
                        }
                        self.telemetry.rendered += 1
                        if enableHist {
                            let histogram = self.pyramid.readHistogram(slot: histSlot, frameSequenceId: seq)
                            self.telemetry.lastHistogram = histogram
                            windowRef?.lastHistogram = histogram
                            if histogram.totalPixels != MicroPyramidResources.expectedHistogramPixels {
                                self.telemetry.histogramErrors += 1
                            }
                        }
                        self.telemetry.lastGeneration = lease.generation
                        self.telemetry.lastPass0MS = p0MS
                        self.telemetry.lastPass1MS = p1MS
                        self.telemetry.lastPass2MS = p2MS
                        self.telemetry.lastTotalGpuMS = totalCmdMS

                        windowRef?.completed += 1
                        windowRef?.pass0Samples.append(p0MS)
                        windowRef?.pass1Samples.append(p1MS)
                        if encodedPreview { windowRef?.pass2Samples.append(p2MS) }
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

    func setLiveProfileCase(_ config: M2LiveGPUCase?) async throws {
        try await withCheckedThrowingContinuation { (reply: CheckedContinuation<Void, Error>) in
            queue.async {
                do {
                    if config?.inlineProbes == true && self.inlineProbes == nil {
                        self.inlineProbes = try M2InlineProbes(device: self.device, queue: self.commandQueue)
                    }
                    if config?.privateMaster == true && self.profilePrivateMaster.isEmpty {
                        self.profilePrivateMaster = try (0..<3).map { _ in
                            try M2Pass1Replay.makePrivateMaster(self.device)
                        }
                    }
                } catch {
                    reply.resume(throwing: error)
                    return
                }
                if config?.output == .offscreen && self.liveProfileTargets.isEmpty {
                    let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgr10a2Unorm,
                        width: 1080, height: 1920, mipmapped: false)
                    desc.storageMode = .private
                    desc.usage = .renderTarget
                    let targets = (0..<3).compactMap { _ in self.device.makeTexture(descriptor: desc) }
                    guard targets.count == 3 else {
                        reply.resume(throwing: NSError(domain: "M2.LiveGPUProfile", code: 1,
                            userInfo: [NSLocalizedDescriptionKey: "无法创建离屏预览纹理"]))
                        return
                    }
                    self.liveProfileTargets = targets
                }
                self.liveProfileCase = config
                if config == nil {
                    self.liveProfileTargets.removeAll()
                    self.profilePrivateMaster.removeAll()
                    self.inlineProbes = nil
                    self.pass1.clearProfileTextures()
                }
                reply.resume()
            }
        }
    }

    func preparePass1Replay() async throws {
        try await withCheckedThrowingContinuation { (reply: CheckedContinuation<Void, Error>) in
            queue.async {
                guard self.sleeping, self.activeInFlight == 0, self.tier == .s,
                      let source = self.profileFrame else {
                    reply.resume(throwing: M2Pass1Replay.failure("缺少已排空的 S 档相机帧"))
                    return
                }
                self.profileFrame = nil
                do {
                    self.pass1Replay = try M2Pass1Replay(device: self.device, queue: self.commandQueue,
                        mapper: self.mapper, source: source,
                        ring: self.ring, pyramid: self.pyramid, pass0: self.pass0, pass1: self.pass1, pass2: self.pass2)
                    reply.resume()
                } catch {
                    reply.resume(throwing: error)
                }
            }
        }
    }

    func runReplaySample(_ config: M2ReplayCase, number: Int) async throws -> M2ReplaySample {
        try await withCheckedThrowingContinuation { reply in
            queue.async {
                do {
                    guard self.sleeping, let replay = self.pass1Replay else {
                        throw M2Pass1Replay.failure("4K 重放未准备")
                    }
                    reply.resume(returning: try replay.measure(config, number: number))
                } catch {
                    reply.resume(throwing: error)
                }
            }
        }
    }

    func checkPass1Output(_ config: M2LiveGPUCase) async throws -> M2Pass1OutputCheck {
        try await withCheckedThrowingContinuation { reply in
            queue.async {
                do {
                    guard self.sleeping, let replay = self.pass1Replay else {
                        throw M2Pass1Replay.failure("输出比对未准备")
                    }
                    reply.resume(returning: try replay.checkOutput(config))
                } catch {
                    reply.resume(throwing: error)
                }
            }
        }
    }

    func releasePass1Replay() async {
        await withCheckedContinuation { (reply: CheckedContinuation<Void, Never>) in
            queue.async {
                self.pass1Replay = nil
                self.mapper.flushCache()
                reply.resume()
            }
        }
    }

    func captureProfileFrame() async -> Bool {
        await withCheckedContinuation { reply in
            queue.async {
                guard self.profileFrameRequest == nil else { reply.resume(returning: false); return }
                self.profileFrame = nil
                let id = UUID()
                self.profileFrameRequest = (id, reply)
                self.queue.asyncAfter(deadline: .now() + 3) {
                    guard self.profileFrameRequest?.id == id else { return }
                    self.profileFrameRequest = nil
                    reply.resume(returning: false)
                }
            }
        }
    }

    func discardProfileFrame() async {
        await withCheckedContinuation { (reply: CheckedContinuation<Void, Never>) in
            queue.async {
                self.profileFrame = nil
                reply.resume()
            }
        }
    }

    func profileGPU() async throws -> [M2ProfileMeasurement] {
        try await withCheckedThrowingContinuation { reply in
            queue.async {
                do {
                    guard let frame = self.profileFrame else {
                        throw NSError(domain: "M2.GPUProfile", code: 1,
                                      userInfo: [NSLocalizedDescriptionKey: "没有可用于测试的相机帧"])
                    }
                    self.profileFrame = nil
                    reply.resume(returning: try self.measureGPU(frame))
                }
                catch { reply.resume(throwing: error) }
            }
        }
    }

    // The caller pauses capture and drains the production queue before reusing its resources.
    private func measureGPU(_ frame: MappedCameraFrame) throws -> [M2ProfileMeasurement] {
        func failure(_ message: String) -> NSError {
            NSError(domain: "M2.GPUProfile", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
        }
        guard sleeping, activeInFlight == 0, frame.luma.width == 3840, frame.luma.height == 2160,
              let lease = ring.acquire() else { throw failure("4K 输入或 LUT 尚未就绪") }
        defer { ring.release(lease) }
        guard lease.tier == tier else { throw failure("LUT 与输入档位不一致") }
        let output = try (tier == .b ? mockPool8Bit : mockPool10Bit).acquireFrame(mapper)
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgr10a2Unorm,
            width: 1080, height: 1920, mipmapped: false)
        desc.storageMode = .private
        desc.usage = .renderTarget
        guard let target = device.makeTexture(descriptor: desc),
              let display = pass2.state(tier: tier, debug: false, assist: assistLut != nil, format: target.pixelFormat)
        else { throw failure("无法创建离屏预览") }
        let renderPass = MTLRenderPassDescriptor()
        renderPass.colorAttachments[0].texture = target
        renderPass.colorAttachments[0].loadAction = .dontCare
        renderPass.colorAttachments[0].storeAction = .store
        let params = OpticalControlParams.defaults(for: tier)
        let profileModulator = OpticalModulator()
        let textures = [frame.luma, frame.chroma, lease.texture, pyramid.texPyr0B, pyramid.texPyr0C,
                        pyramid.texBlueNoise, pyramid.texPreview1080p, output.luma, output.chroma]
        func measure(_ stage: M2ProfileStage, _ i: Int) throws -> Double {
            guard let cmd = commandQueue.makeCommandBuffer() else { throw failure("无法创建 GPU 命令") }
            let slot = i % 3
            var u = profileModulator.makeUniforms(tier: tier, topLeftChroma: frame.chromaTopLeft, params: params,
                rotationQuadrants: 1, histSlot: UInt32(slot), frameSeq: UInt32(i), debugViewMode: 0)
            u.maxEdrHeadroom = 1
            if stage == .pass0 || stage == .full {
                try pass0.encode(command: cmd, luma: frame.luma, uniforms: &u, mode: tier.idtMode,
                                 histogram: i % 4 == 0, slot: slot)
            }
            if stage == .pass1 || stage == .full {
                try pass1.encode(command: cmd, tier: tier, mode: .recDualOut, topLeft: frame.chromaTopLeft,
                    serious: false, recordingTransfer: tier != .b, uniforms: &u, textures: textures)
            }
            if stage == .pass2 || stage == .full {
                u.cropGateMinUV = cropMin
                u.cropGateMaxUV = cropMax
                guard let enc = cmd.makeRenderCommandEncoder(descriptor: renderPass) else { throw failure("预览编码失败") }
                encodePass2(encoder: enc, pipeline: display, mapped: frame, mockOut: output, uniforms: &u)
                enc.endEncoding()
            }
            cmd.commit()
            cmd.waitUntilCompleted()
            guard cmd.status == .completed, cmd.gpuStartTime > 0, cmd.gpuEndTime > cmd.gpuStartTime else {
                throw failure(cmd.error?.localizedDescription ?? "GPU 时间戳无效")
            }
            return (cmd.gpuEndTime - cmd.gpuStartTime) * 1000
        }
        // Seed the pyramid and preview before any isolated consumer. Rotate the
        // stage order to distribute clock/thermal drift over all four measurements.
        _ = try measure(.full, 0)
        let stages = M2ProfileStage.allCases
        var samples = Array(repeating: [Double](), count: stages.count)
        for round in 0..<68 {
            for offset in stages.indices {
                let index = (round + round / 4 + offset) % stages.count
                let ms = try measure(stages[index], round)
                if round >= 4 { samples[index].append(ms) }
            }
        }
        return withExtendedLifetime((frame, output)) {
            stages.indices.map { M2ProfileMeasurement(stage: stages[$0], milliseconds: samples[$0]) }
        }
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
        encoder.setFragmentTexture(assistLut, index: 7)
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
