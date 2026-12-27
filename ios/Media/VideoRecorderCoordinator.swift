import AVFoundation
import UIKit

private final class RecordingBackgroundBudget: @unchecked Sendable {
    private var identifier: UIBackgroundTaskIdentifier = .invalid // main only
    init() {
        precondition(Thread.isMainThread)
        identifier = UIApplication.shared.beginBackgroundTask(withName: "M3 Finish Recording") { [weak self] in
            // Expiration never dispatches synchronously to lifecycle/writer.
            NSLog("M3 recording background budget expired; retaining fragments")
            self?.endOnMain()
        }
    }
    func end() { DispatchQueue.main.async { self.endOnMain() } }
    private func endOnMain() {
        guard identifier != .invalid else { return }
        let id = identifier; identifier = .invalid; UIApplication.shared.endBackgroundTask(id)
    }
}

final class VideoRecorderCoordinator: @unchecked Sendable {
    struct Result: Codable {
        let id: UUID
        let reason: String
        let stopToIdleMS: Double
        let gpuDrainedWithin100MS: Bool
        let hasVideo: Bool
        let clip: M3VideoRenderHandoff.Snapshot
        let steps: [String]
        var fileBytes: Int64? = nil
        var diagnosticExportError: String? = nil
    }
    private final class Run: @unchecked Sendable {
        let id: UUID, url: URL
        let withAudio: Bool
        let exportDirectory: URL?
        var transport: M3VideoRenderHandoff?
        var diagnosticConfiguration: MediaDiagnosticConfiguration?
        let skipPhotosImport: Bool
        var controlToken: UInt64 = 0
        var storage: LocalStorageWatchdog?
        var budget: RecordingBackgroundBudget?
        var stopTime: UInt64 = 0
        var reason = "user"
        var steps: [String] = [] // lifecycle only after stop admission
        var callbacks: [(Result?) -> Void] = [] // control lock
        init(id: UUID, url: URL, withAudio: Bool, exportDirectory: URL?, skipPhotosImport: Bool = false) {
            self.id = id; self.url = url; self.withAudio = withAudio; self.exportDirectory = exportDirectory
            self.skipPhotosImport = skipPhotosImport
        }
    }
    private let lifecycleQueue = DispatchQueue(label: "com.halation65.recording.lifecycle", qos: .userInitiated)
    private let lock = NSLock()
    private var lifecycle = RecordingLifecycle()
    private var current: Run?
    private var lastResult: Result?
    private let camera: CameraSessionManager
    private let renderer: M0ProbeRenderer
    let recovery: PendingRecordingRecovery
    private var observers: [NSObjectProtocol] = []

    init(camera: CameraSessionManager, renderer: M0ProbeRenderer, recovery: PendingRecordingRecovery) {
        self.camera = camera; self.renderer = renderer; self.recovery = recovery
        let center = NotificationCenter.default
        for name in [UIApplication.willResignActiveNotification, AVCaptureSession.wasInterruptedNotification] {
            observers.append(center.addObserver(forName: name, object: name == AVCaptureSession.wasInterruptedNotification ? camera.session : nil,
                queue: nil) { [weak self] _ in self?.requestStop(reason: "\(name.rawValue)") })
        }
        observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil) { [weak self] _ in
            guard let self else { return }
            self.requestStop(reason: "didEnterBackground")
            if !self.renderer.waitCaptureGPU(until: .now() + .milliseconds(50)) {
                NSLog("M3 GPU still in flight after background 50ms fence")
            }
        })
        observers.append(center.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: nil) { [weak self] _ in
            if ProcessInfo.processInfo.thermalState == .critical { self?.requestStop(reason: "thermalCritical") }
        })
    }
    deinit { for observer in observers { NotificationCenter.default.removeObserver(observer) } }
    var state: RecordingLifecycle.State { lock.lock(); defer { lock.unlock() }; return lifecycle.state }
    var result: Result? { lock.lock(); defer { lock.unlock() }; return lastResult }
    var activeFileName: String? { lock.lock(); defer { lock.unlock() }; return current?.url.lastPathComponent }
    var activeFileBytes: Int64? {
        lock.lock(); let url = current?.url; lock.unlock()
        guard let url, let bytes = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return nil }
        return Int64(bytes)
    }
    private var activeTransport: M3VideoRenderHandoff? {
        lock.lock(); defer { lock.unlock() }
        guard lifecycle.state == .recording || lifecycle.state == .waitingFirstIDR else { return nil }
        return current?.transport
    }
    func simulateWriterPending(_ value: Int32) { activeTransport?.simulateWriterPending(value) }
    func timingSnapshot() async -> MediaTimingAudit? { await activeTransport?.timingSnapshot() }
    func probeEncodingSpeed(_ enabled: Bool) async -> VTPrewarmEncoderSink.SpeedProbe? {
        await activeTransport?.probeEncodingSpeed(enabled)
    }
    var isDiagnosticRecording: Bool { lock.lock(); defer { lock.unlock() }; return current?.diagnosticConfiguration != nil }
    var activeRecordingID: UUID? {
        lock.lock(); defer { lock.unlock() }
        return lifecycle.state != .idle && lifecycle.state != .finalizing ? current?.id : nil
    }
    func diagnosticCheckpoint() -> MediaDiagnosticCheckpoint? {
        activeTransport?.diagnostics?.checkpoint(footprint: LutEngineBridge.physicalFootprintBytes(), thermal: ProcessInfo.processInfo.thermalState.rawValue)
    }
    func simulateLowStorage() { lock.lock(); let storage = current?.storage; lock.unlock(); storage?.simulateInsufficientStorage() }

    func start(profile: VideoEncodingProfile, orientation: RecordingOrientation, withAudio: Bool,
               mirrored: Bool = false, exportDirectory: URL? = nil, omitVideoForValidation: Bool = false,
               diagnosticConfiguration: MediaDiagnosticConfiguration? = nil,
               skipPhotosImport: Bool = false) async throws -> UUID {
        guard ProcessInfo.processInfo.thermalState != .critical else {
            throw NSError(domain: "M4.ThermalCritical", code: 1, userInfo: [NSLocalizedDescriptionKey: "设备温度过高，禁止开始录制"])
        }
        return try await withCheckedThrowingContinuation { c in
            // Admit and invalidate AE at the trigger, before queueing any slow
            // preflight or encoder work. A rejected duplicate never gets a lease.
            self.lock.lock()
            guard let id = self.lifecycle.start() else {
                self.lock.unlock(); c.resume(throwing: NSError(domain: "M3.RecorderBusy", code: 1)); return
            }
            let token = self.camera.beginRecordingControlLock()
            let run = Run(id: id, url: self.recovery.registry.reserve(), withAudio: withAudio, exportDirectory: exportDirectory,
                          skipPhotosImport: skipPhotosImport)
            run.controlToken = token
            run.diagnosticConfiguration = MediaDiagnosticConfiguration.enabled ? diagnosticConfiguration : nil
            self.current = run; self.lock.unlock()
            self.camera.lockRecordingControls(token: token) { controlError in
              self.lifecycleQueue.async { [self] in
                do {
                    if let controlError { throw controlError }
                    self.lock.lock()
                    let cancelledBeforePrepare = self.current !== run || self.lifecycle.state == .finalizing
                    self.lock.unlock()
                    if cancelledBeforePrepare { c.resume(returning: id); return }
                    switch LocalStorageWatchdog.classify(LocalStorageWatchdog.actualAvailableBytes(at: self.recovery.registry.directory)) {
                    case .sufficient: break
                    default: throw NSError(domain: "M3.StoragePreflight", code: 2,
                        userInfo: [NSLocalizedDescriptionKey: "可用存储空间不足（需至少 2 GB），无法开始录制"])
                    }
                    do {
                        let transport = try M3VideoRenderHandoff(profile: profile, chroma: .center, url: run.url,
                            orientation: orientation, mirrored: mirrored,
                            audioSettings: withAudio ? self.camera.audioPipeline?.outputSettings() : nil,
                            fragmented: run.diagnosticConfiguration?.fragmented ?? true,
                            diagnosticConfiguration: run.diagnosticConfiguration)
                        transport.onAcceptedIDR = { [weak self] in
                            self?.lifecycleQueue.async { [weak self] in
                                guard let self else { return }
                                self.lock.lock(); self.lifecycle.firstIDR(id); self.lock.unlock()
                            }
                        }
                        transport.onEncodedGap = { [weak self] in
                            self?.lifecycleQueue.async { [weak self] in
                                guard let self else { return }
                                self.lock.lock(); self.lifecycle.encodedGap(id); self.lock.unlock()
                            }
                        }
                        transport.onFailure = { [weak self] _ in self?.requestStop(reason: "mediaError", epoch: id) }
                        if omitVideoForValidation { transport.block() }
                        self.lock.lock(); run.transport = transport
                        let cancelled = self.lifecycle.state == .finalizing
                        self.lock.unlock()
                        if cancelled { transport.block(); c.resume(returning: id); return }
                        self.renderer.blockRecordingGPUCommits()
                        self.camera.recordingCaptureBarrier(); self.renderer.recordingQueueBarrier()
                        guard self.renderer.waitCaptureGPU(until: .now() + .milliseconds(100)) else {
                            throw NSError(domain: "M3.StartGPUFence", code: 100)
                        }
                        self.renderer.installRecordingSynchronously(transport)
                        // Linearize activation against stop. No await/GPU wait/IPC
                        // under this short lock, and callbacks never sync to it.
                        self.lock.lock()
                        if self.lifecycle.state != .finalizing {
                            if withAudio {
                                self.camera.audioPipeline?.beginRecording(pad: false,
                                    onPCM: { [weak transport] in transport?.receiveAudio($0) },
                                    onFailure: { [weak self] in self?.requestStop(reason: $0, epoch: id) })
                            }
                            self.renderer.activateRecordingSynchronously()
                            run.storage = LocalStorageWatchdog(url: self.recovery.registry.directory) { [weak self] in self?.requestStop(reason: $0, epoch: id) }
                        }
                        self.lock.unlock(); c.resume(returning: id)
                    } catch {
                        self.requestStop(reason: "startFailed", epoch: id); c.resume(throwing: error)
                    }
                } catch {
                    self.requestStop(reason: "startFailed", epoch: id)
                    c.resume(throwing: error)
                }
              }
            }
        }
    }
    // Synchronous admission/fence at the trigger point, not a later main task.
    func requestStop(reason: String, epoch: UUID? = nil) {
        lock.lock()
        if let epoch, lifecycle.epoch != epoch { lock.unlock(); return }
        guard lifecycle.stop(reason) != nil, let run = current else { lock.unlock(); return }
        run.reason = reason; run.stopTime = DispatchTime.now().uptimeNanoseconds
        run.transport?.block(); camera.audioPipeline?.tap.blockRecordingCapture()
        lock.unlock()
        let begin = {
            run.budget = RecordingBackgroundBudget()
            self.renderer.blockRecordingGPUCommits()
            self.lifecycleQueue.async { self.finalize(run) }
        }
        if Thread.isMainThread { begin() }
        else {
            renderer.blockRecordingGPUCommits()
            DispatchQueue.main.async(execute: begin)
        }
    }
    func stop(reason: String = "user") async -> Result? {
        await withCheckedContinuation { c in
            lock.lock()
            guard let run = current else { let value = lastResult; lock.unlock(); c.resume(returning: value); return }
            run.callbacks.append { c.resume(returning: $0) }; lock.unlock()
            requestStop(reason: reason)
        }
    }
    private func finalize(_ run: Run) {
        run.steps.append("1:blockVideoAudio+backgroundBudget")
        run.storage?.cancel(); run.storage = nil
        camera.recordingCaptureBarrier(); renderer.recordingQueueBarrier()
        run.steps.append("2:captureAudioRenderBarriers")
        let fast = renderer.waitCaptureGPU(until: .now() + .milliseconds(100))
        run.steps.append(fast ? "3:GPUDrainedWithin100ms" : "3:GPUTimeoutRetainUntilCompletion")
        if !fast {
            renderer.notifyCaptureGPU(queue: lifecycleQueue) { self.afterGPU(run, fast: false) }
        } else { afterGPU(run, fast: true) }
    }
    private func afterGPU(_ run: Run, fast: Bool) {
        guard let transport = run.transport else {
            // A failed constructor cannot have submitted GPU work or created a
            // movie. Preserve any unexpected file through the recovery path.
            finishWithoutTransport(run); return
        }
        transport.inFlightRecordGpuGroup.notify(queue: lifecycleQueue) {
            transport.drainEncoder(); run.steps.append("4:VTQueueBarrier+Flush+Invalidate")
            self.camera.audioPipeline?.endRecording()
            _ = transport.sealWriter(); run.steps.append("5:WriterFIFOSeal")
            self.renderer.installRecordingSynchronously(nil)
            let clip = transport.finishSealedOnLifecycle()
            run.steps.append("6:FinishWritingOnLifecycle")
            let hasVideo = clip.appended > 0 && clip.writerResult == "COMPLETED"
            let claimed = self.recovery.claimClosed(run.url)
            let fileBytes = (try? run.url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { Int64($0) }
            let exportDirectlyWithoutPhotos = (run.diagnosticConfiguration != nil) || run.skipPhotosImport
            var exportError: String?
            if claimed, hasVideo, exportDirectlyWithoutPhotos {
                do {
                    guard let folder = run.exportDirectory else { throw CocoaError(.fileNoSuchFile) }
                    try FileManager.default.moveItem(at: run.url, to: folder.appendingPathComponent(run.url.lastPathComponent))
                } catch { exportError = error.localizedDescription }
            }
            let savedExportError = exportError
            self.camera.endRecordingControls(token: run.controlToken) {
              self.lifecycleQueue.async {
                let elapsed = Double(DispatchTime.now().uptimeNanoseconds - run.stopTime)/1_000_000
                let result = Result(id: run.id, reason: run.reason, stopToIdleMS: elapsed,
                    gpuDrainedWithin100MS: fast, hasVideo: hasVideo, clip: clip,
                    steps: run.steps + ["7:IdleBeforeAsyncPhotosImport"],
                    fileBytes: fileBytes, diagnosticExportError: savedExportError)
                self.lock.lock()
                run.transport = nil
                _ = self.lifecycle.finish(run.id); self.current = nil; self.lastResult = result
                let callbacks = run.callbacks; self.lock.unlock()
                callbacks.forEach { $0(result) }
                let budget = run.budget // Photos must not retain a whole GPU/VT run.
                if claimed {
                    if exportDirectlyWithoutPhotos {
                        self.recovery.registry.releaseClaim(run.url); budget?.end()
                    } else if hasVideo {
                        self.recovery.importClosed(run.url, exportDirectory: run.exportDirectory) { budget?.end() }
                    } else {
                        // NO_IDR has no production writer/file. Retain any
                        // unexpected positive fragment for recovery.
                        if let size = try? run.url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size == 0 {
                            try? FileManager.default.removeItem(at: run.url)
                        }
                        self.recovery.registry.releaseClaim(run.url); run.budget?.end()
                    }
                } else { run.budget?.end() }
              }
            }
        }
    }
    private func finishWithoutTransport(_ run: Run) {
        camera.audioPipeline?.endRecording()
        if recovery.claimClosed(run.url) { recovery.registry.releaseClaim(run.url) }
        camera.endRecordingControls(token: run.controlToken) {
            // finalize's render barrier sleeps even when preflight failed before
            // creating a transport. Release it before publishing idle/callbacks.
            Task { @MainActor in
                if UIApplication.shared.applicationState == .active {
                    await self.renderer.setSleeping(false)
                }
                self.lifecycleQueue.async {
                    self.lock.lock(); _ = self.lifecycle.finish(run.id); self.current = nil
                    let callbacks = run.callbacks; self.lock.unlock()
                    callbacks.forEach { $0(nil) }; run.budget?.end()
                }
            }
        }
    }
}
