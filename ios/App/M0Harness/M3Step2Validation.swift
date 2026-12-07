import AVFoundation
import UIKit

struct M3Step2Report: Encodable {
    let schemaVersion = 1
    let timestamp = Date()
    let gitCommit: String
    let device = hardwareModel()
    let requestedChroma: String
    var state = "RUNNING"
    var phase = "initializing"
    var error: String?
    var gpu: [M3Step2GPUValidation.Case] = []
    var clips: [M3VideoRenderHandoff.Snapshot] = []
    var movieInspections: [[String:String]] = []
    var sdrLayer709 = false
    var automatedChecksPassed = false
    let hardwareChromaAndZeroCopyGate = "NOT_MEASURED: ffprobe VUI and Instruments VTPixelTransferSession audit required before selecting Center/Left"
    let scope = "Step2: production camera/Pass0/Pass1, independent six-slot IOSurface pool, GPU completion -> encode queue -> HEVC -> diagnostic passthrough MOV. One simulated first GPU failure and writerPending=8 interval per clip. CPU plane locks are synthetic readback only. No audio, production recorder or Step4 crash recovery."
}

extension M0Batch1Model {
    func runM3Step2() async {
        guard ready, !isRunningAction, !m3Step2Running, let renderer else { return }
        let oldLens=lensID, oldTier=tier, oldFPS=fps, oldMock=forceTierBMock, oldSurface=displaySurfaceMode
        let oldMode=workMode, oldDebug=debugViewMode, oldAudits=diagnosticAuditsEnabled, oldOptics=opticalParams
        let oldSleep=autoSleep, oldIdle=IdleTimerCoordinator.validationIdleDisabled
        let chroma: VideoChromaLocation = m3Step2UseLeft ? .left:.center
        var report = M3Step2Report(gitCommit:gitCommit,requestedChroma:m3Step2UseLeft ? "left":"center")
        m3Step2Running = true; m3Step2CancelRequested = false; busy = true
        autoSleep = false; motion.stop(); IdleTimerCoordinator.validationIdleDisabled = true
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        func checkpoint(_ text: String) throws {
            guard !m3Step2CancelRequested, !batch3InBackground, !Task.isCancelled else { throw CancellationError() }
            report.phase = text; status = "M3 Step2：\(text)"
            _ = try M0ReportStore.write(report,name:"m3_step2_report.json")
        }
        do {
            try checkpoint("全平面 float 量化与 Left 6-Tap 边界验证")
            await camera.stop(); await renderer.setSleeping(true); await renderer.drain()
            let gpuDevice = renderer.device
            report.gpu = try await withCheckedThrowingContinuation { c in
                DispatchQueue.global(qos:.userInitiated).async {
                    do { c.resume(returning:try M3Step2GPUValidation.run(device:gpuDevice)) }
                    catch { c.resume(throwing:error) }
                }
            }
            guard report.gpu.count == 4, report.gpu.allSatisfy(\.passed) else {
                throw NSError(domain:"M3.Step2",code:1,userInfo:[NSLocalizedDescriptionKey:"GPU 数值或边界检查失败，保留报告"])
            }
            if let wide=capability?.lenses.first(where:{$0.position=="back" && $0.type==AVCaptureDevice.DeviceType.builtInWideAngleCamera.rawValue}) { lensID=wide.id }
            for route in [CaptureTier.s,.b] {
                try checkpoint("\(route.rawValue) 4K60 实采与独立池编码")
                tier=route; fps=60; forceTierBMock=route == .b; displaySurfaceMode = .sdr
                workMode = .idle1080p; debugViewMode = .normal; diagnosticAuditsEnabled = false
                guard candidate != nil else { throw NSError(domain:"M3.Step2.UnsupportedRoute",code:1) }
                busy=false; await applyControls(); busy=true
                guard ready, let active=selection, active.tier==route else { throw MediaEncoderError.invalidProfile }
                await camera.stop(); await renderer.setSleeping(true); await renderer.drain()
                let physical: RecordingOrientation
                switch UIDevice.current.orientation {
                case .portraitUpsideDown: physical = .portraitUpsideDown
                case .landscapeLeft: physical = .landscapeLeft
                case .landscapeRight: physical = .landscapeRight
                default: physical = .portrait
                }
                let profile: VideoEncodingProfile = route == .b ? .hevc8BitSDR_1_1_1(width:3840,height:2160,fps:60) :
                    .hevc10BitSDR_1_1_1(width:3840,height:2160,fps:60)
                let file="m3_step2_\(route == .b ? "8bit":"10bit")_\(report.requestedChroma)_\(UUID().uuidString).mov"
                let url=try M0ReportStore.directory().appendingPathComponent(file)
                let session: M3VideoRenderHandoff = try await withCheckedThrowingContinuation { c in
                    DispatchQueue.global(qos:.userInitiated).async {
                        do { c.resume(returning:try M3VideoRenderHandoff(profile:profile,chroma:chroma,url:url,
                            orientation:physical,injectFirstGPUFailure:true)) }
                        catch { c.resume(throwing:error) }
                    }
                }
                m3Step2Session=session
                await renderer.setMediaRecording(session)
                workMode = .recDualOut; syncOpticalControls()
                await renderer.setSleeping(false)
                _ = try await camera.start(selection:active)
                await camera.setPowerState(.recordingDualOut)
                report.sdrLayer709 = await renderer.isSDRLayer709()
                for tick in 0..<120 {
                    guard !m3Step2CancelRequested, !batch3InBackground, !Task.isCancelled else { throw CancellationError() }
                    if tick%20==0 { try checkpoint("\(route.rawValue) 实录 \(tick/20)/6 秒\(tick>=40 && tick<60 ? " · 背压8":"")") }
                    if tick==40 { session.simulateWriterPending(8) }
                    if tick==60 { session.simulateWriterPending(-1) }
                    try await Task.sleep(for:.milliseconds(50))
                }
                session.block()
                await camera.stop(); await renderer.setSleeping(true); await renderer.drain()
                await renderer.setMediaRecording(nil)
                let snapshot=await session.finish(); m3Step2Session=nil
                report.clips.append(snapshot)
                report.movieInspections.append(await M0MovieInspector.inspect(url))
                _ = try M0ReportStore.write(report,name:"m3_step2_report.json")
            }
            report.state="COMPLETED"; report.phase="等待 ffprobe 和 Instruments 色度/零转换复核"
            report.automatedChecksPassed = report.sdrLayer709 && report.gpu.count==4 && report.gpu.allSatisfy(\.passed) &&
                report.movieInspections.count==2 && report.movieInspections.allSatisfy { $0["firstFrameDecoded"] == "true" } &&
                report.clips.count==2 && report.clips.allSatisfy { $0.passed && $0.preEncodeDroppedFrames>0 &&
                    $0.gpuFailed==1 && $0.idrPreservedOnGPUFailure==1 }
        } catch { report.state="FAILED"; report.error=String(describing:error) }
        if let session=m3Step2Session {
            session.block(); session.simulateWriterPending(-1)
            await camera.stop(); await renderer.setSleeping(true); await renderer.drain()
            await renderer.setMediaRecording(nil)
            report.clips.append(await session.finish()); m3Step2Session=nil
        }
        await camera.stop(); await renderer.setSleeping(true); await renderer.drain()
        lensID=oldLens; tier=oldTier; fps=oldFPS; forceTierBMock=oldMock; displaySurfaceMode=oldSurface
        workMode=oldMode; debugViewMode=oldDebug; diagnosticAuditsEnabled=oldAudits
        busy=false
        if !batch3InBackground { sleepStage="awake"; await applyControls(); opticalParams=oldOptics; syncOpticalControls() }
        autoSleep=oldSleep; IdleTimerCoordinator.validationIdleDisabled=oldIdle; m3Step2Running=false
        UIDevice.current.endGeneratingDeviceOrientationNotifications()
        do {
            _ = try M0ReportStore.write(report,name:"m3_step2_report.json")
            status="M3 Step2 \(report.state)，自动检查\(report.automatedChecksPassed ? "通过":"未通过")。导出 JSON 和两段 MOV；色度 VUI/零拷贝待外部复核。"
        } catch { status="Step2 报告保存失败：\(error.localizedDescription)" }
        lastActivity=Date(); lastActivityUptime=ProcessInfo.processInfo.systemUptime
    }
}
