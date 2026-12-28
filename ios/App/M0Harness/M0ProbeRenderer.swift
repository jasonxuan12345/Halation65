import AVFoundation
import CoreImage
import ImageIO
import Metal
import QuartzCore
import UIKit
import simd

struct StillPhotoPendingExport {
    let texture: MTLTexture
    let orientation: RecordingOrientation
    let xpan: Bool
    let directory: URL
    let assetIdentifier: String?
    let mirrored: Bool
    let pts: CMTime
}

struct S9StillPhotoPendingExport {
    let texture: MTLTexture
    let directory: URL
    let format: S9StillExportFormat
    let metadata: S9StillCaptureMetadata
    let assetIdentifier: String?
    let pts: CMTime
}

// Mutable rendering state is queue-confined. attach configures UIKit's layer on
// main before publishing it to queue. LUT ownership crosses queues via atomic leases.
final class M0ProbeRenderer: @unchecked Sendable {
    let device: MTLDevice
    let ring: LutTextureRing
    let quadValidation: M0QuadValidation
    private let frameFlow = MetalRenderer()
    // Installed before the first capture frame, like the camera callbacks.
    #if H65_LIVE_UI
    private var uiHistogramHandler: (([UInt32]) -> Void)?
    func installUIHistogramHandler(_ handler: @escaping ([UInt32]) -> Void) {
        queue.async { self.uiHistogramHandler = handler }
    }
    #endif
    var livePhotoSink: LivePhotoRecorder?
    var exposureAE: ExposureAEController?
    var retainedWarmMiredProvider: (@Sendable () -> Double)?
    var currentRetainedWarmMired: Float = 0.0
    var onAwbGridSample: (([SIMD4<Float>], CMTime) -> Void)?
    var opticalSync: StabilizationOpticalSync?
    weak var m4Telemetry: M4TelemetryRecorder?
    var onFirstFrameRendered: (() -> Void)?
    private var lastTelemetryDivisor = 0

    private let commandQueue: MTLCommandQueue
    private lazy var snapshotCIContext = CIContext(mtlCommandQueue: commandQueue, options: [.cacheIntermediates: false])
    private let mapper: MetalPipelineBridge
    private let pyramid: MicroPyramidResources
    private let modulator = OpticalModulator()
    private var mockPool10Bit: MockEncodeBufferPool?
    private var mockPool8Bit: MockEncodeBufferPool?
    private let metalLibrary: MTLLibrary
    private let validationHarnessEnabled: Bool

    private let checksumPipeline: MTLComputePipelineState
    private let auditPyramidPipeline: MTLComputePipelineState
    private let pass0: PyramidPipeline
    private let pass1: OpticalPipeline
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
    private var mediaRecording: M3VideoRenderHandoff?
    private let recordingCommitFence = RecordingCommitFence()
    private let allCaptureGPU = DispatchGroup()
    private var sleeping = false
    private var previewInterval = 0.0
    private var lastPreviewRequest = -Double.infinity
    private var displayAudit = M0DisplayAudit()
    private var presentationTraceEnabled = false
    private var presentationTrace: [DisplayPresentationEvent] = []
    private var displayPower = DisplayPowerState()
    private var effectivePower = EffectivePreviewPowerPolicy()
    private var powerRamp = PreviewPowerRamp()
    private var m4PowerEnabled = false
    private var s9RealtimeVLogLutEnabled = true
    func setS9RealtimeVLogLutEnabled(_ value: Bool) {
        queue.async { self.s9RealtimeVLogLutEnabled = value }
    }
    func setEffectivePreviewPowerPolicy(_ policy: EffectivePreviewPowerPolicy) {
        queue.async {
            self.m4PowerEnabled = true
            self.effectivePower = policy
            self.powerRamp.update(policy, at: CACurrentMediaTime())
        }
    }
    private var cinema = false
    private var rotationQuadrants: UInt32 = 1
    private var cropMin = SIMD2<Float>(0, 0)
    private var cropMax = SIMD2<Float>(1, 1)
    private var pass0CropRectUV = SIMD4<Float>(0, 0, 1, 1)
    private var lastPresentedTime: Double?
    private var didNotifyFirstFrame = false
    private var lastSnapshotPreviewTexture: MTLTexture?
    private var lastCapturePTS: Double?
    private var tier: CaptureTier = .b
    private var workMode: PipelineWorkMode = .idle1080p
    private var debugViewMode: DebugViewMode = .normal
    private var diagnosticAuditsEnabled = true
    private var opticalParams = OpticalControlParams.defaults(for: .b)
    private var chromaTnrPendingReset = true
    private let chromaTnrExternalLock = NSLock()
    private var pendingExternalChromaTnrReset = false
    private var chromaTnrWasBypassed = true
    private var chromaTnrLastISO: Float?
    private var chromaTnrLastSourceSize: (Int, Int)?
    private var chromaTnrLastTier: CaptureTier?

    private var telemetry = RenderTelemetry()
    private let checksums: [MTLBuffer]
    private let pyramidAuditBuffers: [MTLBuffer]
    private let mockAuditBuffers: [MTLBuffer]
    private var freeBuffers = [0, 1, 2]
    private var activeInFlight = 0
    private let slotLock = NSLock()
    private let recordingLiveLock = NSLock()
    private var recordingLive = false
    private var drainWaiters: [CheckedContinuation<Void, Never>] = []
    private var screenshot: ((Result<URL, Error>) -> Void)?
    private struct StillPhotoRequest {
        let id: UUID
        let orientation: RecordingOrientation
        let xpan: Bool
        let mirrored: Bool
        let directory: URL
        let assetIdentifier: String?
        let reply: CheckedContinuation<StillPhotoPendingExport, Error>
    }
    private var stillPhotoRequest: StillPhotoRequest?
    private var s9BurstEnabled = false
    private var s9BurstEntry: S9StillBurstPipelineEntry?
    private var s9Pass12: S9BurstMergePass12Pipeline?
    private var s9Pass25: S9PyramidBlurPass25Pipeline?
    private var s9Pass3: S9BurstMergePass3Pipeline?
    private var s9Pass4: S9UpscaleAndGrainPass4Pipeline?
    private var burstRingBuffer: PrivateBurstTextureRingBuffer?
    private var burstRingKey: (width: Int, height: Int)?
    private var s9StillBurstCaptureInFlight = false
    private var livePhotoEnabled = false
    private var photoPreviewP3 = false
    private var profileFrameRequest: (id: UUID, reply: CheckedContinuation<Bool, Never>)?
    private var profileFrame: MappedCameraFrame?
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

    init(enableValidationHarness: Bool = true) throws {
        guard let device = MTLCreateSystemDefaultDevice(),
              let commands = device.makeCommandQueue(),
              let mapper = MetalPipelineBridge(device: device),
              let library = device.makeDefaultLibrary(),
              let checksumFn = library.makeFunction(name: "m0LutChecksum"),
              let auditPyrFn = library.makeFunction(name: "m0AuditPyramid") else {
            throw NSError(domain: "Halation65.Metal", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Metal 初始化失败"])
        }
        if enableValidationHarness, library.makeFunction(name: "m0QuadShuffleSelfTest") == nil {
            throw NSError(domain: "Halation65.Metal", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Metal 初始化失败"])
        }
        self.device = device
        self.commandQueue = commands
        self.mapper = mapper
        self.metalLibrary = library
        self.validationHarnessEnabled = enableValidationHarness
        self.ring = try LutTextureRing(device: device)
        let pyramid = try MicroPyramidResources(device: device)
        self.pyramid = pyramid
        if enableValidationHarness {
            self.mockPool10Bit = try MockEncodeBufferPool(
                width: 3840, height: 2160,
                pixelFormat: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)
            self.mockPool8Bit = try MockEncodeBufferPool(
                width: 3840, height: 2160,
                pixelFormat: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        }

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

        if enableValidationHarness {
            for tier in CaptureTier.allCases {
                let vValues = MTLFunctionConstantValues()
                var vMode = UInt32(tier.idtMode)
                vValues.setConstantValue(&vMode, type: .uint, index: Int(kFC_BaseplateMode.rawValue))
                let vFn = try library.makeFunction(name: "m0VerifyMockEncode", constantValues: vValues)
                verifyMockEncodePipelines[tier.idtMode] = try device.makeComputePipelineState(function: vFn)
            }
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
            csDesc.sampleCount = 3 * 8
            resolvedCounterBuffer = try? device.makeCounterSampleBuffer(descriptor: csDesc)
        }
        self.counterBuffer = resolvedCounterBuffer
        self.telemetry.counterSamplingSupported = (resolvedCounterBuffer != nil)
        self.displayAudit.intervalMS.reserveCapacity(36_064)
        self.displayAudit.sourceIntervalMS.reserveCapacity(40_064)
        let clock = device.sampleTimestamps()
        self.calibrationStartCpu = clock.cpu
        self.calibrationStartGpu = clock.gpu

        if enableValidationHarness, let mockPool10Bit, let mockPool8Bit,
           let quadTestFn = library.makeFunction(name: "m0QuadShuffleSelfTest") {
            self.quadValidation = try M0QuadValidation.run(
                device: device, queue: commands, library: library, shuffleFunction: quadTestFn,
                mapper: mapper, preview: pyramid.texPreview1080p,
                pool10Bit: mockPool10Bit, pool8Bit: mockPool8Bit)
        } else {
            self.quadValidation = .skipped
        }
    }

    func warmUpS9BurstPipelinesIfNeeded() {
        queue.async { try? self.ensureS9BurstPipelines() }
    }

    private func ensureS9BurstPipelines() throws {
        guard s9BurstEntry == nil else { return }
        let library = metalLibrary
        s9BurstEntry = S9StillBurstPipelineEntry(device: device)
        s9Pass12 = try S9BurstMergePass12Pipeline(device: device, library: library)
        s9BurstEntry?.pass12Pipeline = s9Pass12
        s9Pass25 = try S9PyramidBlurPass25Pipeline(device: device, library: library)
        s9Pass3 = try S9BurstMergePass3Pipeline(device: device, library: library)
        s9Pass4 = try S9UpscaleAndGrainPass4Pipeline(device: device, library: library)
    }

    private func mockEncodePool(for tier: CaptureTier) throws -> MockEncodeBufferPool {
        if tier == .b {
            if let mockPool8Bit { return mockPool8Bit }
            let pool = try MockEncodeBufferPool(
                width: 3840, height: 2160,
                pixelFormat: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
            mockPool8Bit = pool
            return pool
        }
        if let mockPool10Bit { return mockPool10Bit }
        let pool = try MockEncodeBufferPool(
            width: 3840, height: 2160,
            pixelFormat: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)
        mockPool10Bit = pool
        return pool
    }

    static func renderLightweightSnapshot(from texture: MTLTexture, rotationQuadrants: UInt32,
                                          ciContext: CIContext) -> UIImage? {
        guard texture.width > 0, texture.height > 0,
              let space = CGColorSpace(name: CGColorSpace.itur_709),
              var ci = CIImage(mtlTexture: texture, options: [.colorSpace: space]) else { return nil }
        ci = ci.oriented(.downMirrored)
        switch rotationQuadrants & 3 {
        case 1: ci = ci.oriented(.right)
        case 2: ci = ci.oriented(.down)
        case 3: ci = ci.oriented(.left)
        default: break
        }
        if (rotationQuadrants & 4) != 0 {
            ci = ci.oriented(.upMirrored)
        }
        let maxEdge = max(ci.extent.width, ci.extent.height)
        if maxEdge > 360 {
            let scale = 360.0 / maxEdge
            ci = ci.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        }
        ci = ci.transformed(by: CGAffineTransform(translationX: -ci.extent.origin.x, y: -ci.extent.origin.y))
        let width = max(1, Int(ci.extent.width.rounded()))
        let height = max(1, Int(ci.extent.height.rounded()))
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        guard let cgImage = ciContext.createCGImage(ci, from: rect, format: .BGRA8, colorSpace: space) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }

    func captureLightweightSnapshot() -> UIImage? {
        queue.sync {
            guard let texture = lastSnapshotPreviewTexture else { return nil }
            return Self.renderLightweightSnapshot(
                from: texture, rotationQuadrants: rotationQuadrants, ciContext: snapshotCIContext)
        }
    }

    private func notifyFirstFrameRenderedIfNeeded(presented: Bool) {
        guard presented, !didNotifyFirstFrame else { return }
        didNotifyFirstFrame = true
        if let handler = onFirstFrameRendered {
            DispatchQueue.main.async(execute: handler)
        }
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
                self.tier = tier
                self.captureFPS = captureFPS
                let limited = self.displayPower.limited
                DispatchQueue.main.async { self.displayRefresh?.update(limited: limited, captureFPS: captureFPS) }
                self.workMode = workMode
                self.debugViewMode = debugViewMode
                self.diagnosticAuditsEnabled = diagnosticAuditsEnabled
                self.opticalParams = opticalParams
                self.routeAuditCaptured = false
                self.chromaTnrPendingReset = true
                continuation.resume()
            }
        }
    }

    func requestChromaTnrReset(reason: String) {
        chromaTnrExternalLock.lock()
        pendingExternalChromaTnrReset = true
        chromaTnrExternalLock.unlock()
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
            mistStrength: 0,
            halationDampRate: bounded(controls.halationDamping,0,16), vignetteStrength: bounded(controls.vignette,0,1),
            grainSigma: bounded(controls.grainSigma,0,0.04), previewGrainCompGain: bounded(controls.previewGrainCompensation,0.8,2),
            chromaOffsetScale: bounded(controls.chromaOffsetScale,0,2), seriousThermal1Tap: controls.seriousThermal1Tap != 0)
        queue.async { self.opticalParams = params }
    }

    func setRecording(_ probe: M0RecordingProbe?) async {
        setRecordingLive(probe != nil)
        exposureAE?.setRecording(probe != nil)
        await withCheckedContinuation { continuation in
            queue.async { self.recording = probe; continuation.resume() }
        }
    }

    func setMediaRecording(_ session: M3VideoRenderHandoff?) async {
        setRecordingLive(session != nil)
        exposureAE?.setRecording(session != nil)
        await withCheckedContinuation { c in
            queue.async {
                precondition(self.gpuSlotsIdle() && self.recording == nil, "Detach capture and drain before changing media ownership")
                self.mediaRecording = session
                c.resume()
            }
        }
    }
    func isSDRLayer709() async -> Bool {
        await MainActor.run { self.attachedLayer?.colorspace?.name == CGColorSpace.itur_709 }
    }
    func completedPreviewFrames() async -> Int {
        await withCheckedContinuation { c in queue.async { c.resume(returning: self.telemetry.rendered) } }
    }

    func receiveAudio(_ sample: CMSampleBuffer) {
        // Media recording receives PCM directly from its armed consumer. Preview
        // PCM must not re-enter media after endRecording's producer barrier.
        queue.async { self.recording?.receiveAudio(sample) }
    }

    func blockRecordingGPUCommits() { recordingCommitFence.block() }
    func recordingQueueBarrier() { queue.sync { sleeping = true } }
    func waitCaptureGPU(until deadline: DispatchTime) -> Bool { allCaptureGPU.wait(timeout: deadline) == .success }
    func notifyCaptureGPU(queue: DispatchQueue, completion: @escaping () -> Void) { allCaptureGPU.notify(queue: queue, execute: completion) }
    func installRecordingSynchronously(_ media: M3VideoRenderHandoff?) {
        // Production admission/release belongs to VideoRecorderCoordinator;
        // detaching a GPU sink must not release the recording control lease.
        setRecordingLive(media != nil)
        queue.sync {
            precondition(gpuSlotsIdle() && recording == nil)
            mediaRecording = media
        }
    }
    func activateRecordingSynchronously() {
        queue.sync { workMode = .recDualOut; sleeping = false; recordingCommitFence.resume() }
    }

    func setSleeping(_ value: Bool) async {
        if value { recordingCommitFence.block() }
        await withCheckedContinuation { continuation in
            queue.async {
                self.sleeping = value
                if !value { self.recordingCommitFence.resume() }
                if value { self.frameFlow.wakeGate.cancel() }
                continuation.resume()
            }
        }
    }

    func beginWake() async -> UInt64 {
        await withCheckedContinuation { c in
            queue.async { self.sleeping = false; self.recordingCommitFence.resume(); c.resume(returning: self.frameFlow.wakeGate.begin()) }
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
                guard self.sleeping, self.gpuSlotsIdle(), self.recording == nil, self.mediaRecording == nil else {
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

    func setPass0CropRectUV(_ rect: SIMD4<Float>) {
        queue.async { self.pass0CropRectUV = rect }
    }

    // Monitor-only controls; never enter Pass 0/1 or encoded master buffers.
    func setMonitorControls(cinema: Bool, rotation: UInt32, aspect: Float?) {
        queue.async {
            self.cinema = cinema
            self.displayPower.update(limited: self.displayPower.limited, cinema: cinema, at: CACurrentMediaTime())
            self.rotationQuadrants = rotation & 7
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
                result.requestedIntervalSeconds = self.m4PowerEnabled ? self.effectivePower.minimumPresentDuration : self.previewInterval
                let values = self.powerRamp.values(at: CACurrentMediaTime())
                let legacy = self.displayPower.values(at: CACurrentMediaTime())
                result.displayClamp = self.m4PowerEnabled ? values.x : legacy.x
                result.cinemaDimFactor = self.m4PowerEnabled ? values.y : legacy.y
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
        let admitted = frameFlow.tryBeginFrame()
        if RecordingPreviewGate.shouldDropCameraFrame(recording: isRecordingLive(), admitted: admitted) {
            queue.async {
                self.telemetry.received += 1
                self.frameSequenceId &+= 1
                self.telemetry.inFlightDrops += 1
                self.activeWindow?.inFlightDrops += 1
            }
            return
        }
        queue.async { self.render(sample, holdingPermit: admitted) }
    }

    private static func exposureProductFromSample(_ sample: CMSampleBuffer) -> Double? {
        guard let attachments = CMCopyDictionaryOfAttachments(
            allocator: kCFAllocatorDefault, target: sample, attachmentMode: kCMAttachmentMode_ShouldPropagate) as? [String: Any],
              let exif = attachments["{Exif}"] as? [String: Any] else { return nil }
        let exposureKey = kCGImagePropertyExifExposureTime as String
        let isoKey = kCGImagePropertyExifISOSpeedRatings as String
        guard let exposureTime = (exif[exposureKey] as? NSNumber)?.doubleValue ?? exif[exposureKey] as? Double,
              let isoList = exif[isoKey] as? [NSNumber], let iso = isoList.first?.doubleValue else { return nil }
        return exposureTime * iso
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
                if self.gpuSlotsIdle() {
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

    func setLivePhotoEnabled(_ enabled: Bool) {
        queue.async { self.livePhotoEnabled = enabled }
    }

    func setPhotoPreviewP3(_ enabled: Bool) {
        queue.async {
            self.photoPreviewP3 = enabled
            if !self.s9StillBurstCaptureInFlight {
                self.burstRingBuffer = nil
                self.burstRingKey = nil
            }
        }
    }

    func setS9BurstCaptureEnabled(_ enabled: Bool) {
        if enabled { warmUpS9BurstPipelinesIfNeeded() }
        queue.async {
            self.s9BurstEnabled = enabled
            if !enabled && !self.s9StillBurstCaptureInFlight {
                self.burstRingBuffer = nil
                self.burstRingKey = nil
            }
        }
    }

    func captureS9StillBurst(
        aspect: S9CameraAspect,
        metadata: S9StillCaptureMetadata,
        format: S9StillExportFormat = .heic,
        directory: URL,
        grainStrength: Float,
        halationStrength: Float,
        mistStrength: Float,
        microContrastAmount: Float,
        assetIdentifier: String? = nil,
        opticalFilter: OpticalFilterState = .off,
        mirrored: Bool = false,
        orientation: RecordingOrientation = .portrait
    ) async throws -> S9StillPhotoPendingExport {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do { try self.ensureS9BurstPipelines() }
                catch { continuation.resume(throwing: error); return }
                guard !self.s9StillBurstCaptureInFlight else {
                    continuation.resume(throwing: NSError(
                        domain: "Halation65.S9Burst", code: 3,
                        userInfo: [NSLocalizedDescriptionKey: "正在处理上一张 S9 连拍静态图"]))
                    return
                }
                guard let entry = self.s9BurstEntry,
                      let pass12 = self.s9Pass12,
                      let pass25 = self.s9Pass25,
                      let pass3 = self.s9Pass3,
                      let pass4 = self.s9Pass4,
                      let ring = self.burstRingBuffer,
                      !ring.snapshotSlots().isEmpty else {
                    continuation.resume(throwing: S9DualPathError.noBurstFramesAvailable)
                    return
                }
                self.s9StillBurstCaptureInFlight = true
                var finalTexture: MTLTexture?
                let exposure = self.exposureAE?.currentExposureSnapshot() ?? AEExposure(seconds: 1 / 60, iso: 100)
                entry.enqueueStillBurstCapture(
                    from: ring,
                    aspect: aspect,
                    currentISO: Float(exposure.iso),
                    workQueue: self.queue
                ) { frozen, cmd in
                    guard let lease = self.ring.acquire() else {
                        throw NSError(
                            domain: "Halation65.S9Burst", code: 1,
                            userInfo: [NSLocalizedDescriptionKey: "LUT 租约不可用"])
                    }
                    do {
                        let uniforms = frozen.makePass12Uniforms(
                            activeTier: lease.tier.s9ActiveTier,
                            currentISO: Float(exposure.iso),
                            desharpStrength: self.opticalParams.desharpStrength)
                        let linear = try pass12.encode(snapshot: frozen, uniforms: uniforms, commandBuffer: cmd)
                        let pyramidOut = try pass25.encode(
                            croppedLinearTex: linear, halationThreshold: 0.85, commandBuffer: cmd)
                        let currentISO = Float(exposure.iso)
                        let tIso = min(max((currentISO - 200.0) / (800.0 - 200.0), 0.0), 1.0)
                        let isoGate = tIso * tIso * (3.0 - 2.0 * tIso)
                        let retainedWarmMired = Float(self.retainedWarmMiredProvider?() ?? Double(self.currentRetainedWarmMired))
                        let ncw = self.exposureAE?.currentNightContrastWeight ?? 0
                        let effectiveHalation = OpticalModulator.computeEffectiveHalationStrength(
                            base: halationStrength, nightContrastWeight: ncw)
                        var frozenFilter = opticalFilter
                        if frozenFilter.diffusionKind == .off && mistStrength > 0 {
                            frozenFilter.diffusionKind = .blackMist
                            frozenFilter.diffusionStrength = min(max(mistStrength, 0), 1)
                        }
                        let rotation = Self.s9StillRotationQuadrants(orientation: orientation, mirrored: mirrored)
                        let srcAspect = Float(linear.width) / Float(max(linear.height, 1))
                        let displayAspect = (rotation & 1) != 0 ? (1 / srcAspect) : srcAspect
                        let s9Filters = OpticalModulator.makeOpticalFilterUniforms(
                            state: frozenFilter,
                            cropOriginUV: SIMD2<Float>(0, 0),
                            cropSpanUV: SIMD2<Float>(1, 1),
                            rotationQuadrants: rotation,
                            mirrored: mirrored,
                            displayAspect: displayAspect)
                        let s9Lens = OpticalModulator.makeLensOpticsUniforms(
                            state: self.opticalParams.lensOptics,
                            aspect: srcAspect,
                            rotationQuadrants: rotation)
                        let graded = try pass3.encode(
                            croppedLinearTex: linear,
                            pyramidOutputs: pyramidOut,
                            nativeLumixCubeLUT: lease.vlogTexture,
                            microContrastAmount: microContrastAmount,
                            halationStrength: effectiveHalation,
                            mistStrength: mistStrength,
                            shadowLiftParam: frozen.shadowLiftParam(from: self.exposureAE),
                            vignetteStrength: self.opticalParams.vignetteStrength,
                            vignetteAspect: Float(linear.width) / Float(linear.height),
                            retainedWarmMired: retainedWarmMired,
                            isoGate: isoGate,
                            opticalFilters: s9Filters,
                            lensOptics: s9Lens,
                            commandBuffer: cmd)
                        let grainPhase = self.modulator.nextGrainPhase()
                        finalTexture = try pass4.encode(
                            gradedCroppedTex: graded,
                            aspect: aspect,
                            lutGrainTexture: self.pyramid.texLutGrain,
                            grainStrength: grainStrength,
                            grainPhaseOffset: grainPhase,
                            frameSeed: UInt32(truncatingIfNeeded: frozen.captureReferenceTimestamp.bitPattern),
                            useLutBrightnessGrain: self.s9RealtimeVLogLutEnabled,
                            commandBuffer: cmd)
                        cmd.addCompletedHandler { _ in
                            self.queue.async {
                                defer { self.ring.release(lease) }
                                self.s9StillBurstCaptureInFlight = false
                                guard cmd.status == .completed, let finalTexture else {
                                    continuation.resume(throwing: NSError(
                                        domain: "Halation65.S9Burst", code: 2,
                                        userInfo: [NSLocalizedDescriptionKey: "连拍静态渲染失败"]))
                                    return
                                }
                                let pts = CMTime(seconds: frozen.captureReferenceTimestamp, preferredTimescale: 600)
                                pass4.detachFinalTextureHandoff(finalTexture)
                                continuation.resume(returning: S9StillPhotoPendingExport(
                                    texture: finalTexture, directory: directory, format: format, metadata: metadata,
                                    assetIdentifier: assetIdentifier, pts: pts))
                            }
                        }
                    } catch {
                        self.ring.release(lease)
                        throw error
                    }
                } completion: { result in
                    if case .failure(let error) = result {
                        self.s9StillBurstCaptureInFlight = false
                        continuation.resume(throwing: error)
                    }
                }
            }
        }
    }

    func captureStillPhoto(orientation: RecordingOrientation, xpan: Bool, directory: URL,
                           assetIdentifier: String? = nil, mirrored: Bool = false) async throws -> StillPhotoPendingExport {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                guard self.stillPhotoRequest == nil else {
                    continuation.resume(throwing: NSError(domain: "Halation65.StillPhoto", code: 1,
                        userInfo: [NSLocalizedDescriptionKey: "正在处理上一张照片"]))
                    return
                }
                let id = UUID()
                self.stillPhotoRequest = StillPhotoRequest(
                    id: id, orientation: orientation, xpan: xpan, mirrored: mirrored, directory: directory,
                    assetIdentifier: assetIdentifier, reply: continuation)
                self.queue.asyncAfter(deadline: .now() + 5) {
                    guard self.stillPhotoRequest?.id == id else { return }
                    self.stillPhotoRequest = nil
                    continuation.resume(throwing: NSError(
                        domain: "Halation65.StillPhoto", code: 2,
                        userInfo: [NSLocalizedDescriptionKey: "5 秒内未收到可拍照的相机帧"]))
                }
            }
        }
    }

    private func updateGpuClockCalibrationIfNeeded() {
        let clock = device.sampleTimestamps()
        if let ms = PyramidDiagnosticMath.millisecondsPerTick(cpuStart: calibrationStartCpu, cpuEnd: clock.cpu,
            gpuStart: calibrationStartGpu, gpuEnd: clock.gpu) { gpuSecondsPerTick = ms / 1000 }
    }

    private func render(_ sample: CMSampleBuffer, holdingPermit: Bool) {
        if !holdingPermit, !frameFlow.waitForRecordingSlot() {
            telemetry.received += 1
            frameSequenceId &+= 1
            telemetry.inFlightDrops += 1
            activeWindow?.inFlightDrops += 1
            return
        }
        guard recordingCommitFence.beginSubmission() else { frameFlow.endFrame(); return }
        defer { recordingCommitFence.endSubmission() }
        let windowRef = activeWindow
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
        let sourceFormat = CVPixelBufferGetPixelFormatType(pixelBuffer)
        let format420v = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        if photoPreviewP3 {
            guard sourceFormat == format420v else {
                frameFlow.endFrame()
                return
            }
        } else {
            guard sourceFormat == tier.pixelFormat else {
                if sourceFormat == format420v {
                    frameFlow.endFrame()
                    return
                }
                telemetry.formatErrors += 1
                windowRef?.formatErrors += 1
                frameFlow.endFrame()
                return
            }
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
        if photoPreviewP3 {
            guard lease.tier == .s else {
                ring.release(lease)
                frameFlow.endFrame()
                return
            }
        } else {
            guard lease.tier == tier else {
                if lease.tier == .s {
                    ring.release(lease)
                    frameFlow.endFrame()
                    return
                }
                telemetry.formatErrors += 1
                windowRef?.formatErrors += 1
                ring.release(lease)
                frameFlow.endFrame()
                return
            }
        }
        let photo420v = photoPreviewP3
        let previewTex = mapped.luma.width * 3 == mapped.luma.height * 4
            ? pyramid.texPreviewPhoto4x3 : pyramid.texPreview1080p
        lastSnapshotPreviewTexture = previewTex

        let currentRecording = recording
        let currentMedia = mediaRecording
        let now = CACurrentMediaTime()
        let parityCadence = !m4PowerEnabled && displayPower.limited && captureFPS == 60 && workMode == .recDualOut
        let divisor = m4PowerEnabled ? effectivePower.divisor : (parityCadence ? 2 : 1)
        let previousDivisor = lastTelemetryDivisor
        if divisor != lastTelemetryDivisor { lastTelemetryDivisor = divisor; m4Telemetry?.update(["previewDivisor": String(divisor)]) }
        let previewDue = m4PowerEnabled ? (seq % UInt32(max(1, divisor)) == 0) : parityCadence
            ? !displayPower.skipsRecordingPreview(sequence: seq, captureFPS: captureFPS)
            : now - lastPreviewRequest >= previewInterval
        var currentWorkMode: PipelineWorkMode = workMode == .recDualOut && !previewDue
            ? .recNoPreviewWrite : workMode
        var mockOut: MappedCameraFrame?
        if currentWorkMode != .idle1080p {
            do {
                if let currentMedia {
                    mockOut = try currentMedia.acquire(mapper)
                    // Pressure drops only the raw recording frame. The same
                    // camera sample still runs the normal preview-only path.
                    if mockOut == nil { currentWorkMode = .idle1080p }
                } else if let currentRecording { mockOut = try currentRecording.acquireFrame(mapper) }
                else { mockOut = try mockEncodePool(for: tier).acquireFrame(mapper) }
            } catch {
                telemetry.mappingErrors += 1; windowRef?.mappingErrors += 1
                if telemetry.errors.count < 20 { telemetry.errors.append(error.localizedDescription) }
                ring.release(lease); frameFlow.endFrame(); return
            }
        }
        let hasMaster = mockOut != nil && (currentMedia != nil || currentRecording != nil)
        if RecordingPreviewGate.shouldSkipPreview(
            recording: hasMaster,
            previewDue: previewDue,
            occupiedSlots: gpuInFlightCount(),
            pendingPresentations: displayAudit.pendingPresentations,
            previousDivisor: previousDivisor,
            currentDivisor: divisor
        ) {
            currentWorkMode = .recNoPreviewWrite
        }
        let needsDrawable = currentWorkMode != .recNoPreviewWrite && previewDue
        let oddFairRecording = parityCadence && (seq & 1) == 1
        if oddFairRecording { displayAudit.oddFairRecordingFrames += 1 }
        if currentWorkMode == .recNoPreviewWrite { displayAudit.noPreviewFrames += 1 }
        if !previewDue { displayAudit.suppressedFrames += 1 }
        let drawable: CAMetalDrawable?
        if needsDrawable {
            displayAudit.drawableRequests += 1
            if oddFairRecording { displayAudit.oddDrawableRequests += 1 }
            drawable = layer?.nextDrawable()
            if drawable != nil { lastPreviewRequest = now }
            else {
                displayAudit.drawableUnavailable += 1
                if currentWorkMode == .idle1080p && stillPhotoRequest == nil {
                    telemetry.noDrawableDrops += 1
                    windowRef?.noDrawableDrops += 1
                    ring.release(lease); frameFlow.endFrame(); return
                }
            }
        } else { drawable = nil }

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

        slotLock.lock()
        let bufferIndex = freeBuffers.removeLast()
        activeInFlight += 1
        let inFlight = activeInFlight
        slotLock.unlock()
        if inFlight > telemetry.inFlightHighWaterMark {
            telemetry.inFlightHighWaterMark = inFlight
        }

        let recordingNow = currentRecording != nil || currentMedia != nil
        let histStride: UInt32 = (!recordingNow && workMode == .idle1080p)
            ? MetalRenderer.pass0AHistogramStride(activeCaptureFPS: captureFPS)
            : (captureFPS <= 30 ? 2 : 4)
        let aeContext = exposureAE?.frameContext
        #if H65_LIVE_UI
        let histogramConsumer = aeContext != nil || uiHistogramHandler != nil
        #else
        let histogramConsumer = aeContext != nil
        #endif
        let liveRecordingMeter = (currentRecording != nil || currentMedia != nil)
            && histogramConsumer && !diagnosticAuditsEnabled
        let enableHist = (workMode == .idle1080p || liveRecordingMeter) && (seq % histStride) == 0
        let enableAwbGrid = (workMode == .idle1080p || liveRecordingMeter) && onAwbGridSample != nil && (seq % 4 == 0)
        let enableGrid = enableAwbGrid || (enableHist && aeContext != nil)
        let pass0Crop = pass0CropRectUV
        let expectedHistPixels = UInt64(Double(mapped.luma.width * mapped.luma.height)
            * Double(pass0Crop.z * pass0Crop.w))
        // The frame owns its histogram slot through GPU completion + CPU read.
        let histSlot = bufferIndex

        let currentDebugView = debugViewMode
        let currentDiagnostics = diagnosticAuditsEnabled
        let topLeft = mapped.chromaTopLeft
        let samplePTS = CMSampleBufferGetPresentationTimeStamp(sample)
        let ptsSec = samplePTS.isNumeric ? samplePTS.seconds : 0
        let recordingNowForBurst = currentRecording != nil || currentMedia != nil
        if s9BurstEnabled && !photo420v && !recordingNowForBurst && workMode == .idle1080p
            && mapped.luma.pixelFormat == .r16Unorm {
            if burstRingKey?.0 != mapped.luma.width || burstRingKey?.1 != mapped.luma.height {
                burstRingBuffer = PrivateBurstTextureRingBuffer(
                    device: device, width: mapped.luma.width, height: mapped.luma.height)
                burstRingKey = (mapped.luma.width, mapped.luma.height)
            }
            if let burstRingBuffer {
                let motion = MotionTelemetryService.shared.snapshot(at: ptsSec)
                let attitude = motion?.attitudeQuat ?? simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
                let intrinsics = CameraSessionManager.extractCameraIntrinsicMatrix(from: sample)
                    ?? matrix_identity_float3x3
                _ = burstRingBuffer.ingestMappedFrame(
                    luma: mapped.luma, chroma: mapped.chroma, commandBuffer: command,
                    timestamp: ptsSec, attitudeQuat: attitude, intrinsics: intrinsics)
            }
        }
        let actualExposureProduct = Self.exposureProductFromSample(sample)
        let shadowLift: Float = (!currentDiagnostics && exposureAE != nil)
            ? (exposureAE?.shadowLiftSample(at: ptsSec, idtMode: tier.idtMode) ?? 0) : 0
        let exposure = exposureAE?.currentExposureSnapshot() ?? AEExposure(seconds: 1 / 60, iso: 100)
        let currentISO = Float(exposure.iso)
        let chromaTnrStrength = OpticalModulator.computeChromaTnrStrength(currentISO: currentISO)
        var chromaTnrReset: UInt32 = 0
        chromaTnrExternalLock.lock()
        if pendingExternalChromaTnrReset {
            chromaTnrReset = 1
            pendingExternalChromaTnrReset = false
        }
        chromaTnrExternalLock.unlock()
        if chromaTnrPendingReset {
            chromaTnrReset = 1
            chromaTnrPendingReset = false
        } else if chromaTnrStrength > 0 {
            if chromaTnrWasBypassed { chromaTnrReset = 1 }
            let sourceSize = (mapped.luma.width, mapped.luma.height)
            if chromaTnrLastSourceSize.map({ $0 != sourceSize }) == true || chromaTnrLastTier != tier {
                chromaTnrReset = 1
            }
            if let lastISO = chromaTnrLastISO, lastISO > 0 {
                let ratio = currentISO / lastISO
                if ratio > 2 || ratio < 0.5 { chromaTnrReset = 1 }
            }
        }
        chromaTnrWasBypassed = chromaTnrStrength <= 0
        chromaTnrLastISO = currentISO
        chromaTnrLastSourceSize = (mapped.luma.width, mapped.luma.height)
        chromaTnrLastTier = tier
        let softToeF = OpticalModulator.computeSoftBlackToeFactor(currentISO: currentISO, tier: tier)
        let retainedWarmMired = Float(retainedWarmMiredProvider?() ?? Double(currentRetainedWarmMired))
        var previewOpticalParams = opticalParams
        let ncw = exposureAE?.currentNightContrastWeight ?? 0
        previewOpticalParams.halationStrength = OpticalModulator.computeEffectiveHalationStrength(
            base: opticalParams.halationStrength,
            nightContrastWeight: ncw)
        let nightOpticsPacked = OpticalModulator.packNightOptics(
            retainedWarmMired: retainedWarmMired, softToeF: softToeF)
        let opticalFilters = makeLiveOpticalFilterUniforms(
            params: previewOpticalParams,
            sourceWidth: mapped.luma.width,
            sourceHeight: mapped.luma.height,
            cropOriginUV: cropMin,
            cropSpanUV: cropMax - cropMin)
        let lensOptics = makeLiveLensOpticsUniforms(
            params: previewOpticalParams,
            sourceWidth: mapped.luma.width,
            sourceHeight: mapped.luma.height,
            cropSpanUV: cropMax - cropMin)
        var uniforms = modulator.makeUniforms(
            tier: tier,
            topLeftChroma: topLeft,
            params: previewOpticalParams,
            rotationQuadrants: rotationQuadrants,
            histSlot: UInt32(histSlot),
            frameSeq: seq,
            shadowLiftParam: shadowLift,
            debugViewMode: currentDebugView.rawValue,
            focalLengthNormScale: opticalSync?.snapshot.focalScale ?? 1,
            sourceWidth: mapped.luma.width,
            sourceHeight: mapped.luma.height,
            captureFPS: captureFPS,
            chromaTnrStrength: chromaTnrStrength,
            chromaTnrMotionThresh: 0.035,
            chromaTnrReset: chromaTnrReset,
            nightOpticsPacked: nightOpticsPacked)

        let displayValues = displayPower.values(at: now)
        let resolvedValues = powerRamp.values(at: now)
        uniforms.maxEdrHeadroom = m4PowerEnabled ? resolvedValues.x : displayValues.x
        uniforms.cinemaDimFactor = m4PowerEnabled ? resolvedValues.y : displayValues.y
        // A UNORM SDR surface has no EDR headroom. Use the same undimmed SDR
        // shoulder as photo/recording output, independent of thermal headroom.
        // M0 diagnostics retain their original headroom/bit-exact test path.
        if surfaceMode == .sdr && !currentDiagnostics { uniforms.maxEdrHeadroom = 1.0 }
        let pendingScreenshot = drawable == nil ? nil : screenshot
        if drawable != nil { screenshot = nil }
        let captureRequest = stillPhotoRequest
        var stillTexture: MTLTexture?
        var stillSource: MTLTexture?
        if captureRequest != nil {
            let stillDesc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .bgra8Unorm, width: mapped.luma.width, height: mapped.luma.height, mipmapped: false)
            stillDesc.storageMode = .shared
            stillDesc.usage = [.renderTarget, .shaderRead]
            stillTexture = device.makeTexture(descriptor: stillDesc)
            let sourceDesc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba16Float, width: mapped.luma.width, height: mapped.luma.height, mipmapped: false)
            sourceDesc.storageMode = .private
            sourceDesc.usage = [.shaderWrite, .shaderRead]
            stillSource = device.makeTexture(descriptor: sourceDesc)
            if stillSource == nil { stillTexture = nil }
            if stillTexture == nil, let captureRequest {
                stillPhotoRequest = nil
                captureRequest.reply.resume(throwing: NSError(domain: "Halation65.StillPhoto", code: 3,
                    userInfo: [NSLocalizedDescriptionKey: "无法创建静帧纹理"]))
            }
        }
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

        // Pass 0 executes on EVERY encoded frame; only histogram work is 1/4.
        do {
            try pass0.encode(command: command, luma: mapped.luma, uniforms: &uniforms,
                mode: photo420v ? 1 : tier.idtMode, histogram: enableHist, slot: histSlot,
                meteringPoint: aeContext?.meteringPoint,
                chroma: mapped.chroma, awbGrid: enableGrid, cropRectUV: pass0CropRectUV,
                counters: counterBuffer, counterBase: counterBase)
        } catch {
            abortFrame(bufferIndex: bufferIndex, lease: lease, pendingScreenshot: pendingScreenshot,
                       pendingStill: stillTexture == nil ? nil : captureRequest)
            return
        }

        if chromaTnrStrength > 0 {
            pyramid.swapChromaHist()
            do {
                try pass0.encodeChromaTNR(
                    command: command, luma: mapped.luma, chroma: mapped.chroma,
                    uniforms: &uniforms, mode: photo420v ? 1 : tier.idtMode)
            } catch {
                abortFrame(bufferIndex: bufferIndex, lease: lease, pendingScreenshot: pendingScreenshot,
                           pendingStill: stillTexture == nil ? nil : captureRequest)
                return
            }
        }

        // --- Pass 1: Spatial 3-band optical pipeline + LUT + IDLE / REC DualOut / NoPreviewWrite ---
        do {
            try pass1.encode(command: command, tier: photoPreviewP3 ? .b : tier, mode: currentWorkMode, topLeft: topLeft,
                serious: m4PowerEnabled ? effectivePower.serious1Tap : opticalParams.seriousThermal1Tap,
                // Output semantics depend on the sink, never on the input IDT
                // or output bit depth. Mock M0 packing remains raw/bit-exact.
                recordingTransfer: !currentDiagnostics && currentWorkMode != .idle1080p && (currentMedia != nil || currentRecording != nil),
                uniforms: &uniforms, textures: [mapped.luma, mapped.chroma, lease.texture,
                    pyramid.texPyr0B, pyramid.texPyr0C, pyramid.texBlueNoise, previewTex,
                    mockOut?.luma, mockOut?.chroma], counters: counterBuffer, counterBase: counterBase + 2,
                outputChromaLeft: currentWorkMode != .idle1080p && currentMedia?.outputChromaLeft == true,
                isPhotoPreviewP3: photoPreviewP3,
                useS9VLogLut: s9RealtimeVLogLutEnabled && !currentDiagnostics,
                vLogLut: lease.vlogTexture,
                filmGrainTexture: pyramid.texFilmGrain,
                lutGrainTexture: pyramid.texLutGrain,
                chromaTnrTexture: chromaTnrStrength > 0 ? pyramid.texChromaHistCurr : nil,
                opticalFilters: opticalFilters,
                lensOptics: lensOptics)
        } catch {
            abortFrame(bufferIndex: bufferIndex, lease: lease, pendingScreenshot: pendingScreenshot,
                       pendingStill: stillTexture == nil ? nil : captureRequest)
            return
        }

        var liveBuffer: CVPixelBuffer?
        var liveTexture: MTLTexture?
        if livePhotoEnabled && currentWorkMode == .idle1080p && currentMedia == nil && currentRecording == nil
            && (captureFPS <= 30 || (seq & 1) == 0) {
            liveBuffer = livePhotoSink?.acquirePixelBuffer()
            if let liveBuffer {
                liveTexture = Self.bgraTexture(device: device, buffer: liveBuffer)
            }
        }

        if let stillTexture, let stillSource {
            do {
                try pass1.encode(command: command, tier: photoPreviewP3 ? .b : tier, mode: .idle1080p, topLeft: topLeft,
                    serious: m4PowerEnabled ? effectivePower.serious1Tap : opticalParams.seriousThermal1Tap,
                    recordingTransfer: false, uniforms: &uniforms,
                    textures: [mapped.luma, mapped.chroma, lease.texture,
                        pyramid.texPyr0B, pyramid.texPyr0C, pyramid.texBlueNoise, stillSource,
                        nil, nil],
                    isPhotoPreviewP3: photoPreviewP3,
                    useS9VLogLut: s9RealtimeVLogLutEnabled && !currentDiagnostics,
                    vLogLut: lease.vlogTexture,
                    filmGrainTexture: pyramid.texFilmGrain,
                    lutGrainTexture: pyramid.texLutGrain,
                    chromaTnrTexture: chromaTnrStrength > 0 ? pyramid.texChromaHistCurr : nil,
                    opticalFilters: opticalFilters,
                    lensOptics: lensOptics)
                try encodePhotoSDR(command: command, destination: stillTexture, source: stillSource,
                    mapped: mapped, uniforms: uniforms)
            } catch {
                abortFrame(bufferIndex: bufferIndex, lease: lease, pendingScreenshot: pendingScreenshot,
                           pendingStill: captureRequest)
                return
            }
        }

        // --- Pass 2: 1-Tap display (skipped in REC_NoPreviewWrite unless capturing PNG) ---
        // Apply monitor crop only after Pass 1 copied its uniforms: its grain
        // phase also uses cropGate, so changing it earlier would alter the master.
        uniforms.cropGateMinUV = cropMin
        uniforms.cropGateMaxUV = cropMax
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
            guard let p2PSO = pass2.state(tier: tier, debug: useDebugPass2, assist: assistLut != nil,
                                        format: drawable.texture.pixelFormat),
                  let p2Enc = command.makeRenderCommandEncoder(descriptor: p2Desc) else {
                abortFrame(bufferIndex: bufferIndex, lease: lease, pendingScreenshot: pendingScreenshot,
                           pendingStill: stillTexture == nil ? nil : captureRequest)
                return
            }
            encodePass2(
                encoder: p2Enc, pipeline: p2PSO, mapped: mapped,
                mockOut: mockOut, uniforms: &uniforms, previewTexture: previewTex)
            p2Enc.endEncoding()
            displayAudit.pass2Encoded += 1
            if oddFairRecording { displayAudit.oddPass2Encoded += 1 }

            if let captureTexture,
               let capPSO = pass2.state(tier: tier, debug: true, assist: assistLut != nil, format: .bgra8Unorm) {
                let capPass = MTLRenderPassDescriptor()
                capPass.colorAttachments[0].texture = captureTexture
                capPass.colorAttachments[0].loadAction = .dontCare
                capPass.colorAttachments[0].storeAction = .store
                if let capEnc = command.makeRenderCommandEncoder(descriptor: capPass) {
                    encodePass2(
                        encoder: capEnc, pipeline: capPSO, mapped: mapped,
                        mockOut: mockOut, uniforms: &uniforms, previewTexture: previewTex)
                    capEnc.endEncoding()
                }
            }
            displayAudit.pendingPresentations += 1
            let sourcePTS = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sample))
            let traceThisFrame = presentationTraceEnabled
#if targetEnvironment(simulator)
            command.present(drawable)
            frameFlow.wakeGate.presented(wakeToken, visible: true)
            displayAudit.pendingPresentations -= 1
            displayAudit.presentedFrames += 1
            notifyFirstFrameRenderedIfNeeded(presented: true)
#else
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
                        self.notifyFirstFrameRenderedIfNeeded(presented: true)
                    }
                }
            }
            if m4PowerEnabled ? effectivePower.divisor > 1 : displayPower.limited {
                command.present(drawable, afterMinimumDuration: m4PowerEnabled ? effectivePower.minimumPresentDuration : DisplayPowerState.minimumDuration)
                displayAudit.minimumDurationPresents += 1
            } else { command.present(drawable) }
#endif
        }

        if let liveTexture {
            do {
                // The pool dimensions describe the actual XPAN center crop in
                // unrotated sensor space, not a 16:9 frame with black bars.
                let crop = CGRect(x: (previewTex.width - liveTexture.width) / 2,
                    y: (previewTex.height - liveTexture.height) / 2,
                    width: liveTexture.width, height: liveTexture.height)
                try encodePhotoSDR(command: command, destination: liveTexture, source: previewTex,
                    mapped: mapped, uniforms: uniforms, sourceCrop: crop)
            } catch { liveBuffer = nil }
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

                if let mockOut, let verifyPSO = verifyMockEncodePipelines[mockOut.luma.pixelFormat == .r8Unorm ? 1 : 2] {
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
        let stillRequest = stillTexture == nil ? nil : captureRequest
        if stillTexture != nil { stillPhotoRequest = nil }
        let capturedStillTexture = stillTexture
        let capturedLiveBuffer = liveTexture == nil ? nil : liveBuffer
        let capturePTS = CMSampleBufferGetPresentationTimeStamp(sample)
        let captureDuration = CMSampleBufferGetDuration(sample)
        let awbGridEnabled = enableAwbGrid
        let gridEnabled = enableGrid
        let awbCallback = onAwbGridSample

        if !enableHist, let aeContext {
            exposureAE?.tickFrame(pts: capturePTS, context: aeContext)
        }

        let hasMediaOutput = currentMedia != nil && mockOut != nil
        if hasMediaOutput { currentMedia?.gpuWillCommit() }
        allCaptureGPU.enter()
        command.addCompletedHandler { completed in
            defer { self.allCaptureGPU.leave() }
            let diagnostics = currentMedia?.diagnostics
            let token = mockOut.flatMap { diagnostics?.token(surface: $0.ioSurfaceID) }
            let releaseEarly = currentMedia?.diagnosticConfiguration?.releaseRendererEarly == true
            let queuedLegacyOutput = releaseEarly ? nil : mockOut
            let queuedCommand = releaseEarly ? nil : completed
            let succeeded = completed.status == .completed
            let completionError = completed.error?.localizedDescription
            let gpuStart = completed.gpuStartTime, gpuEnd = completed.gpuEndTime
            let flushInterval = currentMedia?.diagnosticConfiguration?.cacheFlushInterval ?? 60
            defer { if releaseEarly { diagnostics?.mark(token) { $0.rendererReleaseNS = MediaDiagnosticRecorder.now } } }
            let histogramReadStart = CACurrentMediaTime()
            let histogramCounts = enableHist && completed.status == .completed
                ? self.frameFlow.copyHistogram(self.pyramid.histRingBuffers[histSlot], pts: capturePTS,
                    context: aeContext, controller: self.exposureAE,
                    spotBuffer: aeContext?.meteringPoint == nil ? nil : self.pyramid.spotHistRingBuffers[histSlot],
                    gridBuffer: gridEnabled ? self.pyramid.awbGridRingBuffers[histSlot] : nil,
                    actualExposureProduct: actualExposureProduct) : nil
            let histogramReadUS = (CACurrentMediaTime() - histogramReadStart) * 1_000_000
            if awbGridEnabled, completed.status == .completed, let awbCallback {
                let ptr = self.pyramid.awbGridRingBuffers[histSlot].contents()
                    .bindMemory(to: SIMD4<Float>.self, capacity: MicroPyramidResources.awbGridCount)
                let grid = Array(UnsafeBufferPointer(start: ptr, count: MicroPyramidResources.awbGridCount))
                awbCallback(grid, capturePTS)
            }
            if let currentMedia, let mockOut {
                currentMedia.gpuCompleted(mockOut, pts:capturePTS, duration:captureDuration,
                    success:completed.status == .completed)
            }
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

                self.ring.release(lease)
                self.recycleGPUSlot(bufferIndex)
                if !releaseEarly { diagnostics?.mark(token) { $0.rendererReleaseNS = MediaDiagnosticRecorder.now } }

                if let stillRequest, let capturedStillTexture {
                    if completed.status == .completed {
                        stillRequest.reply.resume(returning: StillPhotoPendingExport(
                            texture: capturedStillTexture, orientation: stillRequest.orientation,
                            xpan: stillRequest.xpan, directory: stillRequest.directory,
                            assetIdentifier: stillRequest.assetIdentifier, mirrored: stillRequest.mirrored,
                            pts: capturePTS))
                    } else {
                        stillRequest.reply.resume(throwing: NSError(domain: "Halation65.StillPhoto", code: 3,
                            userInfo: [NSLocalizedDescriptionKey: "拍照 GPU 命令失败"]))
                    }
                }
                if completed.status == .completed, let capturedLiveBuffer {
                    self.livePhotoSink?.appendVideo(capturedLiveBuffer, pts: capturePTS, duration: captureDuration)
                }

                self.queue.async {
                    self.updateGpuClockCalibrationIfNeeded()
                    let totalCmdMS = max(0, ((queuedCommand?.gpuEndTime ?? gpuEnd) - (queuedCommand?.gpuStartTime ?? gpuStart)) * 1000.0)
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

                    self.frameFlow.wakeGate.completed(wakeToken, success: succeeded)
                    if succeeded {
                        if let currentRecording, let queuedLegacyOutput {
                            currentRecording.submitFrame(queuedLegacyOutput, presentationTime: capturePTS, duration: captureDuration)
                        }
                        self.telemetry.rendered += 1
                        if let histogramCounts {
                            #if H65_LIVE_UI
                            self.uiHistogramHandler?(histogramCounts)
                            #endif
                            let summary = histogramCounts.withUnsafeBufferPointer { HistogramStatistics.evaluate($0) }
                            let histogram = HistogramSnapshot(frameSequenceId: seq, slotIndex: histSlot,
                                totalPixels: summary.total, yP50: summary.values[0], yP95: summary.values[1],
                                yP99: summary.values[2], yP999: summary.values[3], readbackMicroseconds: histogramReadUS)
                            self.telemetry.lastHistogram = histogram
                            windowRef?.lastHistogram = histogram
                            if histogram.totalPixels != expectedHistPixels {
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
                        if hadDrawable { windowRef?.pass2Samples.append(p2MS) }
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
                            self.telemetry.errors.append(completionError ?? "GPU command failed")
                        }
                    }

                    if flushInterval > 0 && self.telemetry.rendered % flushInterval == 0 {
                        let start = diagnostics?.frameTracingEnabled == true ? MediaDiagnosticRecorder.now : 0
                        self.mapper.flushCache()
                        if start > 0 { diagnostics?.cacheFlushed(ms: Double(MediaDiagnosticRecorder.now - start) / 1_000_000) }
                    }
                    if let w = windowRef {
                        w.pendingSubmitted -= 1
                        if w.pendingSubmitted == 0, let cont = w.endContinuation {
                            w.endContinuation = nil
                            cont.resume(returning: self.finalizeWindow(w))
                        }
                    }
                    if self.gpuSlotsIdle() {
                        if flushInterval > 0 {
                            let start = diagnostics?.frameTracingEnabled == true ? MediaDiagnosticRecorder.now : 0
                            self.mapper.flushCache()
                            if start > 0 { diagnostics?.cacheFlushed(ms: Double(MediaDiagnosticRecorder.now - start) / 1_000_000) }
                        }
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
        guard sleeping, gpuSlotsIdle(), frame.luma.width == 3840, frame.luma.height == 2160,
              let lease = ring.acquire() else { throw failure("4K 输入或 LUT 尚未就绪") }
        defer { ring.release(lease) }
        guard lease.tier == tier else { throw failure("LUT 与输入档位不一致") }
        let output = try mockEncodePool(for: tier).acquireFrame(mapper)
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
                rotationQuadrants: 1, histSlot: UInt32(slot), frameSeq: UInt32(i), debugViewMode: 0,
                sourceWidth: frame.luma.width, sourceHeight: frame.luma.height)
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
        uniforms: inout FrameUniforms,
        previewTexture: MTLTexture? = nil
    ) {
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(previewTexture ?? pyramid.texPreview1080p, index: 0)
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

    private static func s9StillRotationQuadrants(orientation: RecordingOrientation, mirrored: Bool) -> UInt32 {
        let base: UInt32
        switch orientation {
        case .portrait: base = 1
        case .portraitUpsideDown: base = 3
        case .landscapeLeft: base = 0
        case .landscapeRight: base = 2
        }
        return mirrored ? base | 4 : base
    }

    private func makeLiveOpticalFilterUniforms(
        params: OpticalControlParams,
        sourceWidth: Int,
        sourceHeight: Int,
        cropOriginUV: SIMD2<Float>,
        cropSpanUV: SIMD2<Float>
    ) -> OpticalFilterUniforms {
        let srcAspect = Float(sourceWidth) / Float(max(sourceHeight, 1))
        let croppedAspect = srcAspect * cropSpanUV.x / max(cropSpanUV.y, 1e-6)
        let displayAspect = (rotationQuadrants & 1) != 0 ? (1 / croppedAspect) : croppedAspect
        return OpticalModulator.makeOpticalFilterUniforms(
            state: params.resolvedOpticalFilter,
            cropOriginUV: cropOriginUV,
            cropSpanUV: cropSpanUV,
            rotationQuadrants: rotationQuadrants,
            mirrored: (rotationQuadrants & 4) != 0,
            displayAspect: displayAspect)
    }

    private func makeLiveLensOpticsUniforms(
        params: OpticalControlParams,
        sourceWidth: Int,
        sourceHeight: Int,
        cropSpanUV: SIMD2<Float>
    ) -> LensOpticsUniforms {
        let srcAspect = Float(sourceWidth) / Float(max(sourceHeight, 1))
        let croppedAspect = srcAspect * cropSpanUV.x / max(cropSpanUV.y, 1e-6)
        let displayAspect = (rotationQuadrants & 1) != 0 ? (1 / croppedAspect) : croppedAspect
        return OpticalModulator.makeLensOpticsUniforms(
            state: params.lensOptics,
            aspect: displayAspect,
            rotationQuadrants: rotationQuadrants)
    }

    // Stills and Live Photos share Pass2's SDR finish, without monitor dimming,
    // rotation or debug overlays. FP16 Pass1 -> UNORM Pass2 quantizes only once.
    private func encodePhotoSDR(command: MTLCommandBuffer, destination: MTLTexture, source: MTLTexture,
                                mapped: MappedCameraFrame, uniforms: FrameUniforms, sourceCrop: CGRect? = nil) throws {
        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = destination
        descriptor.colorAttachments[0].loadAction = .dontCare
        descriptor.colorAttachments[0].storeAction = .store
        guard let state = pass2.state(tier: tier, debug: false, assist: assistLut != nil, format: .bgra8Unorm),
              let encoder = command.makeRenderCommandEncoder(descriptor: descriptor) else {
            throw NSError(domain: "Halation65.PhotoSDR", code: 1)
        }
        var photoUniforms = uniforms
        photoUniforms.rotationQuadrants = 0
        photoUniforms.cropGateMinUV = SIMD2(0, 0)
        photoUniforms.cropGateMaxUV = SIMD2(1, 1)
        photoUniforms.cinemaDimFactor = 1.0
        photoUniforms.maxEdrHeadroom = 1.0
        if let crop = sourceCrop {
            let scaleX = Double(destination.width) / Double(crop.width)
            let scaleY = Double(destination.height) / Double(crop.height)
            encoder.setViewport(MTLViewport(originX: -Double(crop.minX) * scaleX, originY: -Double(crop.minY) * scaleY,
                width: Double(source.width) * scaleX, height: Double(source.height) * scaleY, znear: 0, zfar: 1))
            photoUniforms.cropGateMinUV = SIMD2(Float(crop.minX) / Float(source.width), Float(crop.minY) / Float(source.height))
            photoUniforms.cropGateMaxUV = SIMD2(Float(crop.maxX) / Float(source.width), Float(crop.maxY) / Float(source.height))
        }
        encodePass2(encoder: encoder, pipeline: state, mapped: mapped, mockOut: nil,
            uniforms: &photoUniforms, previewTexture: source)
        encoder.endEncoding()
    }

    private func abortFrame(
        bufferIndex: Int,
        lease: LutTextureRing.Lease,
        pendingScreenshot: ((Result<URL, Error>) -> Void)?,
        pendingStill: StillPhotoRequest? = nil
    ) {
        ring.release(lease)
        recycleGPUSlot(bufferIndex)
        telemetry.gpuErrors += 1
        activeWindow?.gpuErrors += 1
        pendingScreenshot?(.failure(NSError(domain: "Halation65.Render", code: 3)))
        if let pendingStill {
            stillPhotoRequest = nil
            pendingStill.reply.resume(throwing: NSError(domain: "Halation65.StillPhoto", code: 3,
                userInfo: [NSLocalizedDescriptionKey: "拍照渲染失败"]))
        }
    }

    private func setRecordingLive(_ value: Bool) {
        recordingLiveLock.lock(); recordingLive = value; recordingLiveLock.unlock()
    }
    private func isRecordingLive() -> Bool {
        recordingLiveLock.lock(); defer { recordingLiveLock.unlock() }; return recordingLive
    }
    private func gpuInFlightCount() -> Int {
        slotLock.lock(); defer { slotLock.unlock() }; return activeInFlight
    }
    private func gpuSlotsIdle() -> Bool {
        slotLock.lock(); defer { slotLock.unlock() }
        return freeBuffers.count == 3 && activeInFlight == 0
    }
    private func recycleGPUSlot(_ bufferIndex: Int) {
        slotLock.lock()
        freeBuffers.append(bufferIndex)
        activeInFlight -= 1
        slotLock.unlock()
        frameFlow.endFrame()
    }

    private static func bgraTexture(device: MTLDevice, buffer: CVPixelBuffer) -> MTLTexture? {
        guard let surface = CVPixelBufferGetIOSurface(buffer)?.takeUnretainedValue() else { return nil }
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: CVPixelBufferGetWidth(buffer),
            height: CVPixelBufferGetHeight(buffer),
            mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .shared
        return device.makeTexture(descriptor: desc, iosurface: surface, plane: 0)
    }

    private static func writePNG(_ texture: MTLTexture, viewMode: DebugViewMode) throws -> URL {
        let row = texture.width * 4
        var bytes = [UInt8](repeating: 0, count: row * texture.height)
        texture.getBytes(&bytes, bytesPerRow: row,
                         from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
        let data = Data(bytes) as CFData
        guard let provider = CGDataProvider(data: data),
              let space = CGColorSpace(name: CGColorSpace.itur_709),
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
