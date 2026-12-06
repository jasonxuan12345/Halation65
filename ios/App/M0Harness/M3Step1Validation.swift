import AVFoundation
import Metal
import UIKit

enum M3Step1Validation {
    struct PoolResult: Encodable {
        let bitDepth: Int
        let acquired: Int
        let uniqueSurfaces: Int
        let seventhWasNil: Bool
        let recoveredAfterRelease: Bool
        let metalPlanesMapped: Bool
        let surfaceAllocationBytes: UInt64
        let footprintBefore: UInt64
        let footprintHeld: UInt64
        let footprintBeforeFlush: UInt64
        let footprintAfterFlush: UInt64
        var passed: Bool {
            acquired == 6 && uniqueSurfaces == 6 && seventhWasNil && recoveredAfterRelease && metalPlanesMapped
        }
    }
    struct EncoderResult: Encodable {
        let bitDepth: Int
        let fps: Int
        let encodedSamples: Int
        let firstWasIDR: Bool
        let recoveryWasIDR: Bool
        let generationBefore: Int
        let generationAfter: Int
        let rec709Attachments: Bool
        let decodeOrderValid: Bool
        let speedStatus: Int32
        let bitRateStatus: Int32
        let hardwareVerified: Bool?
        let pendingFramesAfterFlush: Int
        let recoveryDiagnostics: [String]
        let encodedPTS: [Double]
        let errors: [String]
        var passed: Bool {
            encodedSamples == 2 && firstWasIDR && recoveryWasIDR &&
                generationAfter == generationBefore + 1 && rec709Attachments && decodeOrderValid &&
                hardwareVerified != false && pendingFramesAfterFlush == 0 && encodedPTS.count == 2 &&
                abs(encodedPTS[0]) < 1e-6 && abs(encodedPTS[1] - 1.0 / Double(fps)) < 1e-6 && errors.isEmpty
        }
    }
    struct Report: Encodable {
        let schemaVersion = 2
        let timestamp = Date()
        let gitCommit: String
        let device = hardwareModel()
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        var state = "RUNNING"
        var pools: [PoolResult] = []
        var encoders: [EncoderResult] = []
        var error: String?
        var automatedChecksPassed = false
        // Physical footprint is a noisy process-level measurement. An explicit
        // foreground/background Instruments check is still required for signoff.
        let backgroundMemoryGate = "NOT_MEASURED: inspect real background flush and memory fall in Instruments"
        let zeroCopyGate = "NOT_MEASURED: Step 2 must inspect implicit VT pixel transfer and chroma VUI"
    }
    private static func failure(_ message: String) -> NSError {
        NSError(domain: "M3.Step1", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    static func testPool(profile: VideoEncodingProfile) throws -> PoolResult {
        guard let device = MTLCreateSystemDefaultDevice(), let mapper = MetalPipelineBridge(device: device) else {
            throw failure("Metal unavailable")
        }
        let pool = try BoundedIOSurfaceBufferPool(profile: profile)
        let before = LutEngineBridge.physicalFootprintBytes()
        var held: [CVPixelBuffer] = []
        var ids = Set<UInt32>()
        var bytes: UInt64 = 0
        var planesMapped = true
        try autoreleasepool {
            for _ in 0..<6 {
                guard let buffer = try pool.acquire() else { throw failure("Pool exhausted before six buffers") }
                held.append(buffer)
                let mapped = try mapper.mapPixelBuffer(buffer, writable: true)
                ids.insert(mapped.ioSurfaceID)
                bytes += (mapped.buildAuditDictionary()["ioSurfaceAllocSize"] as? NSNumber)?.uint64Value ?? 0
                planesMapped = planesMapped && mapped.hasIOSurface &&
                    mapped.luma.pixelFormat == (profile.is10Bit ? .r16Unorm : .r8Unorm) &&
                    mapped.chroma.pixelFormat == (profile.is10Bit ? .rg16Unorm : .rg8Unorm)
                // Touch owned buffers so physical footprint isn't just lazy VM.
                try fillBlack(buffer, tenBit: profile.is10Bit)
            }
        }
        let heldMemory = LutEngineBridge.physicalFootprintBytes()
        let seventhNil = try pool.acquire() == nil
        _ = held.popLast()
        let recovered = try autoreleasepool { () throws -> Bool in
            guard let replacement = try pool.acquire() else { return false }
            return CVPixelBufferGetIOSurface(replacement) != nil
        }
        held.removeAll()
        mapper.flushCache()
        let beforeFlush = LutEngineBridge.physicalFootprintBytes()
        pool.flushAfterRecordingStopped()
        let afterFlush = LutEngineBridge.physicalFootprintBytes()
        return PoolResult(bitDepth: profile.is10Bit ? 10 : 8, acquired: 6, uniqueSurfaces: ids.count,
            seventhWasNil: seventhNil, recoveredAfterRelease: recovered, metalPlanesMapped: planesMapped,
            surfaceAllocationBytes: bytes, footprintBefore: before, footprintHeld: heldMemory,
            footprintBeforeFlush: beforeFlush, footprintAfterFlush: afterFlush)
    }

    static func fillBlack(_ buffer: CVPixelBuffer, tenBit: Bool) throws {
        let status = CVPixelBufferLockBaseAddress(buffer, [])
        guard status == kCVReturnSuccess else { throw MediaEncoderError.coreVideo(status) }
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        for plane in 0..<2 {
            guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, plane) else { throw failure("Missing plane") }
            let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane)
            let height = CVPixelBufferGetHeightOfPlane(buffer, plane)
            if tenBit {
                base.bindMemory(to: UInt16.self, capacity: stride * height / 2)
                    .initialize(repeating: UInt16((plane == 0 ? 64 : 512) << 6), count: stride * height / 2)
            } else {
                base.bindMemory(to: UInt8.self, capacity: stride * height)
                    .initialize(repeating: plane == 0 ? 16 : 128, count: stride * height)
            }
        }
    }

    // VT callbacks may use a different thread. Collect there, then inspect only
    // after CompleteFrames returns; NSLock protects diagnostics, not audio DSP.
    private final class OutputCollector {
        let lock = NSLock()
        var samples = 0
        var idrs: [Bool] = []
        var presentationTimes: [Double] = []
        var colors = true
        var timing = true
        var errors: [String] = []
        func receive(_ sample: CMSampleBuffer, _ idr: Bool) {
            lock.lock(); defer { lock.unlock() }
            samples += 1; idrs.append(idr)
            let pts = CMSampleBufferGetPresentationTimeStamp(sample)
            let seconds = CMTimeGetSeconds(pts)
            presentationTimes.append(seconds.isFinite ? seconds : -1)
            let dts = CMSampleBufferGetDecodeTimeStamp(sample)
            timing = timing && (!dts.isValid || CMTimeCompare(dts, pts) == 0)
            guard let format = CMSampleBufferGetFormatDescription(sample) else { colors = false; return }
            for (key, expected) in [
                (kCMFormatDescriptionExtension_ColorPrimaries, kCVImageBufferColorPrimaries_ITU_R_709_2),
                (kCMFormatDescriptionExtension_TransferFunction, kCVImageBufferTransferFunction_ITU_R_709_2),
                (kCMFormatDescriptionExtension_YCbCrMatrix, kCVImageBufferYCbCrMatrix_ITU_R_709_2)
            ] {
                let value = CMFormatDescriptionGetExtension(format, extensionKey: key)
                colors = colors && (value as? String == expected as String)
            }
        }
        func recordError(_ error: Error) {
            lock.lock(); defer { lock.unlock() }; errors.append(String(describing: error))
        }
    }
    static func testEncoder(profile: VideoEncodingProfile) throws -> EncoderResult {
        let pool = try BoundedIOSurfaceBufferPool(profile: profile)
        let queue = DispatchQueue(label: "com.halation65.m3.step1.encode")
        let sink = VTPrewarmEncoderSink(queue: queue)
        let output = OutputCollector()
        return try queue.sync {
            sink.onEncodedSampleBuffer = { output.receive($0, $1) }
            sink.onEncodingError = { output.recordError($0) }
            defer { sink.invalidate() }
            try sink.prewarm(profile: profile)
            let before = sink.sessionGeneration
            let duration = CMTime(value: 1, timescale: Int32(profile.dimensions.fps))
            try autoreleasepool {
                guard let buffer = try pool.acquire() else { throw failure("No source buffer") }
                try fillBlack(buffer, tenBit: profile.is10Bit)
                try sink.encode(pixelBuffer: buffer, pts: .zero, duration: duration, forceKeyFrame: false)
                try sink.flushPendingFrames(until: .invalid)
                sink.invalidateSessionForValidation()
                try sink.encode(pixelBuffer: buffer, pts: duration, duration: duration, forceKeyFrame: false)
                try sink.flushPendingFrames(until: .invalid)
            }
            _ = sink.setPrioritizeEncodingSpeed(true)
            let speedStatus = sink.lastSpeedStatus
            let bitRateStatus = sink.lastBitRateStatus
            _ = sink.setPrioritizeEncodingSpeed(false)
            output.lock.lock(); defer { output.lock.unlock() }
            return EncoderResult(bitDepth: profile.is10Bit ? 10 : 8, fps: profile.dimensions.fps,
                encodedSamples: output.samples, firstWasIDR: output.idrs.first ?? false,
                recoveryWasIDR: output.idrs.count == 2 && output.idrs.last == true, generationBefore: before,
                generationAfter: sink.sessionGeneration, rec709Attachments: output.colors,
                decodeOrderValid: output.timing, speedStatus: speedStatus, bitRateStatus: bitRateStatus,
                hardwareVerified: sink.hardwareVerified, pendingFramesAfterFlush: sink.pendingFrameCount,
                recoveryDiagnostics: sink.recoveryDiagnostics, encodedPTS: output.presentationTimes, errors: output.errors)
        }
    }

    static func run(commit: String) throws -> Report {
        var report = Report(gitCommit: commit)
        _ = try M0ReportStore.write(report, name: "m3_step1_report.json")
        do {
            for tenBit in [true, false] {
                let p: VideoEncodingProfile = tenBit ? .hevc10BitSDR_1_1_1(width: 3840, height: 2160, fps: 60)
                    : .hevc8BitSDR_1_1_1(width: 3840, height: 2160, fps: 60)
                report.pools.append(try testPool(profile: p))
                _ = try M0ReportStore.write(report, name: "m3_step1_report.json")
                for fps in [30, 60] {
                    let profile: VideoEncodingProfile = tenBit ? .hevc10BitSDR_1_1_1(width: 3840, height: 2160, fps: fps)
                        : .hevc8BitSDR_1_1_1(width: 3840, height: 2160, fps: fps)
                    report.encoders.append(try testEncoder(profile: profile))
                    _ = try M0ReportStore.write(report, name: "m3_step1_report.json")
                }
            }
            report.state = "COMPLETED"
            report.automatedChecksPassed = report.pools.count == 2 && report.pools.allSatisfy(\.passed) &&
                report.encoders.count == 4 && report.encoders.allSatisfy(\.passed)
        } catch { report.state = "FAILED"; report.error = String(describing: error) }
        _ = try M0ReportStore.write(report, name: "m3_step1_report.json")
        return report
    }
}

extension M0Batch1Model {
    func armM3BackgroundPoolProbe() async {
        guard ready, !isRunningAction else { return }
        busy = true
        m3BackgroundPoolProbe = nil
        status = "M3：准备后台六帧池回收验证…"
        let commit = gitCommit
        let result = await withCheckedContinuation { (c: CheckedContinuation<Result<M3BackgroundPoolProbe, Error>, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                c.resume(returning: Result { try M3BackgroundPoolProbe(commit: commit) })
            }
        }
        busy = false
        switch result {
        case let .success(probe):
            m3BackgroundPoolProbe = probe
            status = "M3 后台池已就绪：切到桌面约 2 秒后返回；取景可自动唤醒。导出 m3_step1_background_pool.json 核验回收结果。"
        case let .failure(error): status = "M3 后台池准备失败：\(error.localizedDescription)"
        }
    }

    func runM3Step1() async {
        guard ready, !isRunningAction, let renderer else { return }
        busy = true
        let previousAutoSleep = autoSleep
        autoSleep = false
        status = "M3 Step1：暂停预览，验证独立六帧池与 HEVC 预热/失效重建…"
        await camera.stop(); await renderer.setSleeping(true); await renderer.drain()
        let commit = gitCommit
        let result = await withCheckedContinuation { (c: CheckedContinuation<Result<M3Step1Validation.Report, Error>, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                c.resume(returning: Result { try M3Step1Validation.run(commit: commit) })
            }
        }
        busy = false
        if !batch3InBackground { await applyControls() }
        autoSleep = previousAutoSleep
        switch result {
        case let .success(report):
            status = "M3 Step1 \(report.state)，自动检查 \(report.automatedChecksPassed ? "通过" : "未通过")；已保存 m3_step1_report.json。真实后台显存与零拷贝 Trace 待核验。"
        case let .failure(error): status = "M3 Step1 报告错误：\(error.localizedDescription)"
        }
        lastActivity = Date(); lastActivityUptime = ProcessInfo.processInfo.systemUptime
    }
}

// Dedicated idle pool: no GPU or VT can retain its frames. Forward the real
// platform background event through the pool's injectable NotificationCenter
// so snapshots bracket the gated observer itself, independent of observer order.
final class M3BackgroundPoolProbe {
    struct Report: Encodable {
        let gitCommit: String
        var state = "ARMED"
        let footprintWithSixHeld: UInt64
        var footprintBeforeFlush: UInt64 = 0
        var footprintAfterFlush: UInt64 = 0
        var didReceiveBackground = false
        var stoppedGateChecks = 0
        var observedDecrease = false
        let scope = "Actual UIApplication background event, dedicated stopped x420 six-frame pool. Process footprint is noisy; confirm pool VM/IOSurface release in Instruments. This does not certify live recording shutdown."
    }
    private let pool: BoundedIOSurfaceBufferPool
    private let forwardedCenter: NotificationCenter
    private var observer: NSObjectProtocol?
    private var report: Report
    private final class Gate {
        var checks = 0 // Only accessed synchronously on the notification thread.
        func stopped() -> Bool { checks += 1; return true }
    }
    private let gate: Gate
    init(commit: String) throws {
        let gate = Gate()
        self.gate = gate
        let center = NotificationCenter()
        forwardedCenter = center
        let constructedPool = try BoundedIOSurfaceBufferPool(
            profile: .hevc10BitSDR_1_1_1(width: 3840, height: 2160, fps: 60),
            notificationCenter: center, isRecordingFullyStopped: { gate.stopped() })
        pool = constructedPool
        var held: [CVPixelBuffer] = []
        try autoreleasepool {
            for _ in 0..<6 {
                guard let buffer = try constructedPool.acquire() else { throw MediaEncoderError.invalidFrame }
                try M3Step1Validation.fillBlack(buffer, tenBit: true)
                held.append(buffer)
            }
        }
        report = Report(gitCommit: commit, footprintWithSixHeld: LutEngineBridge.physicalFootprintBytes())
        held.removeAll()
        _ = try M0ReportStore.write(report, name: "m3_step1_background_pool.json")
        observer = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.receivedBackground() }
    }
    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }
    private func receivedBackground() {
        guard !report.didReceiveBackground else { return }
        report.didReceiveBackground = true
        report.footprintBeforeFlush = LutEngineBridge.physicalFootprintBytes()
        forwardedCenter.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        report.footprintAfterFlush = LutEngineBridge.physicalFootprintBytes()
        report.stoppedGateChecks = gate.checks
        report.observedDecrease = report.footprintAfterFlush < report.footprintBeforeFlush
        report.state = "MEASURED"
        let snapshot = report
        // The event and flush complete synchronously; disk IO runs off main.
        DispatchQueue.global(qos: .utility).async {
            _ = try? M0ReportStore.write(snapshot, name: "m3_step1_background_pool.json")
        }
    }
}
