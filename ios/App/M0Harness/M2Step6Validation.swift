import AVFoundation
import UIKit

struct M2Step6Route: Encodable {
    let tier: CaptureTier
    let selection: CaptureSelection?
    let cameraAudit: [String: String]
    let windows: [GpuBenchmarkRun]
    let stress: StressTelemetry?
    let memoryBytesBefore: UInt64
    let memoryBytesAfter: UInt64
    let error: String?
}

struct M2Step6Report: Encodable {
    let schemaVersion = 1
    let timestamp = Date()
    let gitCommit: String
    let deviceModel = hardwareModel()
    let iOSVersion = ProcessInfo.processInfo.operatingSystemVersionString
    var state = "RUNNING"
    var phase = "initializing"
    var error: String?
    var restorationError: String?
    var pass0: M2Step3Validation.Result?
    var pass1: M2Step4Validation.Result?
    var pass2: M2Step5Validation.Result?
    var routes: [M2Step6Route] = []
    var enduranceWindows: [WindowTelemetry] = []
    var wakes: [M0WakeEvidence] = []
    var memoryBytes: [UInt64] = []
    var facts = M2SuiteFacts()
    var thermalPolicies: [M0PolicyEvidence] = []
    var gates: [M2ExitGate] { M2ExitGatePolicy.evaluate(facts) }
    var automatedChecksPassed: Bool { M2ExitGatePolicy.automatedChecksPassed(facts) }
    let exitGatePassed = false
    let scope = "Production camera->Pass0/1/2->Mock pool, no MOV. Synthetic cubes exercise both opacity paths, 2D WB and optics at requested120Hz; achieved cadence reported. Sampled GPU audits and wrapper counts do not certify malloc/Leaks, full-pixel legality or human image appearance. DR-012 records owner-approved M2 closure and separate saturated/actual-recording budgets. This no-MOV run does not populate real-recording evidence. SystemTrace/SLC, real8s/45s sleep, long-duration pacing, power and Resolve checks retain their measured/unmeasured status."

    enum CodingKeys: String, CodingKey {
        case schemaVersion, timestamp, gitCommit, deviceModel, iOSVersion, state, phase, error, restorationError
        case pass0, pass1, pass2, routes, enduranceWindows, wakes, memoryBytes, facts, gates
        case automatedChecksPassed, exitGatePassed, scope, thermalPolicies
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(schemaVersion,forKey:.schemaVersion); try c.encode(timestamp,forKey:.timestamp)
        try c.encode(gitCommit,forKey:.gitCommit); try c.encode(deviceModel,forKey:.deviceModel)
        try c.encode(iOSVersion,forKey:.iOSVersion); try c.encode(state,forKey:.state); try c.encode(phase,forKey:.phase)
        try c.encodeIfPresent(error,forKey:.error); try c.encodeIfPresent(pass0,forKey:.pass0)
        try c.encodeIfPresent(restorationError,forKey:.restorationError)
        try c.encodeIfPresent(pass1,forKey:.pass1); try c.encodeIfPresent(pass2,forKey:.pass2)
        try c.encode(routes,forKey:.routes); try c.encode(enduranceWindows,forKey:.enduranceWindows)
        try c.encode(wakes,forKey:.wakes); try c.encode(memoryBytes,forKey:.memoryBytes)
        try c.encode(facts,forKey:.facts); try c.encode(gates,forKey:.gates)
        try c.encode(automatedChecksPassed,forKey:.automatedChecksPassed)
        try c.encode(exitGatePassed,forKey:.exitGatePassed); try c.encode(scope,forKey:.scope)
        try c.encode(thermalPolicies,forKey:.thermalPolicies)
    }
}

extension M0Batch1Model {
    private func step6Checkpoint(_ phase: String) throws {
        guard !step6CancelRequested, !batch3InBackground, !Task.isCancelled,
              ProcessInfo.processInfo.thermalState != .critical else { throw CancellationError() }
        step6Report?.phase = phase
        status = "Step6：\(phase)（不生成视频）"
        _ = try M0ReportStore.write(["state":"RUNNING","phase":phase,"gitCommit":gitCommit],name:"m2_step6_progress.json")
    }
    private func saveStep6() throws {
        if let report = step6Report { _ = try M0ReportStore.write(report,name:"m2_step6_report.json") }
    }
    private func step6Accumulate(_ w: WindowTelemetry) {
        guard step6Report != nil else { return }
        step6Report!.facts.completedFrames += w.completed
        step6Report!.facts.auditedFrames += w.checksumFrames
        step6Report!.facts.errors += w.gpuErrors + w.mappingErrors + w.formatErrors + w.tearingErrors + w.noDrawableDrops
        step6Report!.facts.errors += max(0,w.endSnapshot.histogramErrors-w.baselineSnapshot.histogramErrors)
        step6Report!.facts.opticalViolations += Int(w.pyramidAudit.nanCount + w.pyramidAudit.infCount + w.pyramidAudit.negCount)
        step6Report!.facts.encodeViolations += Int(w.mockEncodeAudit.rangeViolations + w.mockEncodeAudit.lsbAlignmentViolations)
        step6Report!.facts.captureDrops += w.captureDrops
        step6Report!.facts.inFlightDrops += w.inFlightDrops
        step6Report!.facts.worstCommandP95MS = max(step6Report!.facts.worstCommandP95MS,w.gpuTimings.totalGpuMS.p95)
    }

    func runM2Step6() async {
        guard ready, !isRunningAction, !step6Running, let renderer, let original = selection else { return }
        let originalSurface = displaySurfaceMode, originalLens = lensID
        let originalOptical = opticalParams, originalStrength = strength
        let originalThermal = simulatedThermal, originalMode = workMode, originalDebug = debugViewMode
        let originalDiagnostic = diagnosticAuditsEnabled
        let previousIdle = IdleTimerCoordinator.validationIdleDisabled
        IdleTimerCoordinator.validationIdleDisabled = true
        step6Running = true; step6CancelRequested = false; autoSleep = false; motion.stop()
        camera.colorController.setAutomaticSuspended(true)
        step6Report = M2Step6Report(gitCommit:gitCommit)
        defer {
            IdleTimerCoordinator.validationIdleDisabled = previousIdle
            step6Running = false; busy = false; benchmarking = false; batch3Busy = false
            camera.colorController.setAutomaticSuspended(false)
            updateM4ColorControls()
        }
        do {
            // Replace a previous run immediately, including if this process is
            // later terminated during the synthetic phase.
            try saveStep6()
            try step6Checkpoint("合成回归 Pass0/1/2")
            busy = true; ready = false
            await renderer.setSleeping(true); await camera.stop(); await renderer.drain()
            let tests = try await Task.detached(priority:.userInitiated) {
                let zero = try M2Step3Validation(device:renderer.device,progress:{ _ in }).run()
                let one = try M2Step4Validation(device:renderer.device,progress:{ _ in }).run()
                let two = try M2Step5Validation.run(device:renderer.device)
                return (zero,one,two)
            }.value
            step6Report!.pass0 = tests.0; step6Report!.pass1 = tests.1; step6Report!.pass2 = tests.2
            step6Report!.facts.syntheticPassed = tests.0.correctnessPassed && tests.1.passed && tests.2.passed
            guard step6Report!.facts.syntheticPassed else { throw step6Failure("合成数值检查失败，已保存结果") }
            guard await prepareStep6Recipes() == 0 else { throw step6Failure("双LUT合成配方加载失败") }
            busy = false
            // Routes must be configured through the same production camera path.
            if let wide = capability?.lenses.first(where: { $0.position == "back" && $0.type == AVCaptureDevice.DeviceType.builtInWideAngleCamera.rawValue }) { lensID = wide.id }
            for route in CaptureTier.allCases {
                try step6Checkpoint("\(route.rawValue) 4K60 定配")
                fps = 60; tier = route; forceTierBMock = route == .b
                displaySurfaceMode = .sdr; simulatedThermal = "system"
                workMode = .idle1080p; debugViewMode = .normal; diagnosticAuditsEnabled = false
                guard candidate != nil else {
                    step6Report!.routes.append(M2Step6Route(tier:route,selection:nil,cameraAudit:[:],windows:[],stress:nil,
                        memoryBytesBefore:0,memoryBytesAfter:0,error:"UNSUPPORTED_4K60_ROUTE"))
                    continue
                }
                busy = false; await applyControls()
                guard ready, let active = selection, active.tier == route else { throw step6Failure("相机定配失败：\(route.rawValue)") }
                let cameraAudit = await camera.powerAudit()
                guard cameraAudit["activeColorSpace"] == String(describing:route.colorSpace) else {
                    throw step6Failure("底片色彩空间未按路由锁定")
                }
                let beforeMemory = LutEngineBridge.physicalFootprintBytes()
                var windows: [GpuBenchmarkRun] = []
                let routeIndex = step6Report!.routes.count
                step6Report!.routes.append(M2Step6Route(tier:route,selection:active,cameraAudit:cameraAudit,
                    windows:[],stress:nil,memoryBytesBefore:beforeMemory,memoryBytesAfter:0,error:"RUNNING"))
                for (mode,audit,label) in [(PipelineWorkMode.idle1080p,false,"IDLE"),(.recDualOut,false,"REC_Performance"),(.recDualOut,true,"REC_Audit")] {
                    try step6Checkpoint("\(route.rawValue) \(label) 10秒")
                    let start = Date()
                    await runGpuBenchmark(mode:mode,diagnosticsEnabled:audit,durationSeconds:10,label:"Step6_\(label)")
                    guard let run = lastBenchmark, run.window.startTimestamp >= start else { throw step6Failure("未生成有效窗口") }
                    windows.append(run); step6Accumulate(run.window)
                    if audit && (run.window.checksumFrames != run.window.completed || run.window.mockEncodeAudit.auditedFrames != run.window.completed) {
                        step6Report!.facts.errors += 1
                    }
                    step6Report!.routes[routeIndex] = M2Step6Route(tier:route,selection:active,cameraAudit:cameraAudit,
                        windows:windows,stress:nil,memoryBytesBefore:beforeMemory,memoryBytesAfter:0,error:"RUNNING")
                    try saveStep6()
                }
                try step6Checkpoint("\(route.rawValue) 双LUT/2D白平衡/三频段 120Hz 压测")
                workMode = .recDualOut; diagnosticAuditsEnabled = true; syncOpticalControls()
                benchmarking = true
                await renderer.beginWindow()
                var stress = await sweepStep6Recipes(tier:route)
                let stressWindow = await renderer.endWindow()
                benchmarking = false; step6Accumulate(stressWindow)
                if stressWindow.checksumFrames != stressWindow.completed || stressWindow.mockEncodeAudit.auditedFrames != stressWindow.completed { step6Report!.facts.errors += 1 }
                stress?.window = stressWindow
                if let s = stress, s.completed, s.bakeErrors == 0, s.published > 0,
                   Double(s.ticks)/s.elapsedSeconds >= 119, Double(s.published)/s.elapsedSeconds >= 119 {
                    step6Report!.facts.stressRoutes += 1
                }
                await camera.stop(); await renderer.setSleeping(true); await renderer.drain()
                try await Task.sleep(for:.milliseconds(100))
                step6Report!.memoryBytes.append(LutEngineBridge.physicalFootprintBytes())
                step6Report!.facts.liveMappingsAfterDrain = max(step6Report!.facts.liveMappingsAfterDrain,MappedCameraFrame.liveInstanceCount())
                step6Report!.routes[routeIndex] = M2Step6Route(tier:route,selection:active,cameraAudit:cameraAudit,
                    windows:windows,stress:stress,memoryBytesBefore:beforeMemory,
                    memoryBytesAfter:LutEngineBridge.physicalFootprintBytes(),error:nil)
                step6Report!.facts.routesCompleted += 1
                try saveStep6()
            }
            guard let last = step6Report!.routes.last(where: { $0.selection != nil })?.selection else { throw step6Failure("无可用三轨路由") }
            fps = 60; tier = last.tier; forceTierBMock = last.forceTierBMock
            busy = false; await applyControls()
            guard ready else { throw step6Failure("耐久测试相机恢复失败") }
            await clearStep6Recipes(tier:last.tier)
            workMode = .idle1080p; diagnosticAuditsEnabled = false; syncOpticalControls()
            try step6Checkpoint("50轮 IDLE↔REC 切换")
            benchmarking = true; await renderer.beginWindow()
            for _ in 0..<50 {
                try step6Checkpoint("IDLE↔REC \(step6Report!.facts.switches+1)/50")
                for mode in [PipelineWorkMode.recDualOut,.idle1080p] {
                    workMode = mode; syncOpticalControls()
                    let baseline = await renderer.snapshot(); let start = ProcessInfo.processInfo.systemUptime
                    while (await renderer.snapshot()).rendered < baseline.rendered+2 {
                        try Task.checkCancellation()
                        guard ProcessInfo.processInfo.systemUptime-start < 3 else { throw step6Failure("切换后GPU无进展") }
                        try await Task.sleep(for:.milliseconds(20))
                    }
                }
                step6Report!.facts.switches += 1
            }
            let switches = await renderer.endWindow(); step6Accumulate(switches)
            step6Report!.enduranceWindows.append(switches); benchmarking = false
            try step6Checkpoint("50次深睡眠与第二帧揭幕")
            let wakeStart = wakeEvidence.count
            await runWakeCycles()
            step6Report!.wakes = Array(wakeEvidence.dropFirst(wakeStart))
            step6Report!.facts.successfulWakes = step6Report!.wakes.filter {
                $0.error == nil && $0.validPresentedFrames >= 2 && $0.gpuErrorDelta == 0 &&
                $0.captureAudit["automaticControlsRestored"] == "true" && $0.captureAudit["configurationUnchangedAcrossWake"] == "true"
            }.count
            try step6Checkpoint("补足10000个已完成帧")
            guard ready else { throw step6Failure("唤醒测试未恢复取景") }
            workMode = .recDualOut; diagnosticAuditsEnabled = true; syncOpticalControls()
            let burnStart = ProcessInfo.processInfo.systemUptime
            while step6Report!.facts.completedFrames < 10_000 {
                try step6Checkpoint("耐久完成帧 \(step6Report!.facts.completedFrames)/10000")
                guard ProcessInfo.processInfo.systemUptime-burnStart < 240 else { throw step6Failure("补帧240秒超时，保留实际计数") }
                benchmarking = true; await renderer.beginWindow()
                try await Task.sleep(for:.seconds(5))
                let burn = await renderer.endWindow(); benchmarking = false
                step6Accumulate(burn); step6Report!.enduranceWindows.append(burn)
                step6Report!.memoryBytes.append(LutEngineBridge.physicalFootprintBytes())
            }
            await camera.stop(); await renderer.setSleeping(true); await renderer.drain()
            try await Task.sleep(for:.milliseconds(100))
            step6Report!.facts.liveMappingsAfterDrain = max(step6Report!.facts.liveMappingsAfterDrain,MappedCameraFrame.liveInstanceCount())
            step6Report!.facts.complete = true; step6Report!.state = "COMPLETED"
            step6Report!.phase = "自动取数完成，硬门禁待复核"
        } catch {
            let unfinished = await renderer.endWindow()
            if unfinished.windowId != 0 {
                step6Accumulate(unfinished); step6Report?.enduranceWindows.append(unfinished)
            }
            step6Report?.state = (step6CancelRequested || batch3InBackground || Task.isCancelled) ? "INTERRUPTED" : "FAILED"
            step6Report?.error = error.localizedDescription
        }
        busy = false; benchmarking = false; batch3Busy = false
        await camera.stop(); await renderer.setSleeping(true); await renderer.drain()
        await clearStep6Recipes(tier:original.tier)
        lensID = originalLens; fps = original.fps; tier = original.tier; forceTierBMock = original.forceTierBMock
        displaySurfaceMode = originalSurface; simulatedThermal = originalThermal
        workMode = originalMode; debugViewMode = originalDebug; diagnosticAuditsEnabled = originalDiagnostic
        strength = originalStrength
        if !batch3InBackground {
            let masked = wakeMaskOpacity > 0
            sleepStage = "awake"; await applyControls()
            try? await camera.finishWake()
            opticalParams = originalOptical; syncOpticalControls()
            if ready && masked {
                let epoch = await renderer.beginWake()
                let deadline = ProcessInfo.processInfo.systemUptime + 5
                var revealed = false
                while ProcessInfo.processInfo.systemUptime < deadline && !batch3InBackground {
                    let gate = await renderer.wakeSnapshot()
                    if gate.epoch == epoch && gate.ready { revealed = true; break }
                    // Recovery must yield even when the test task was cancelled.
                    await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                        DispatchQueue.main.asyncAfter(deadline:.now()+0.01) { c.resume() }
                    }
                }
                if revealed { wakeMaskOpacity = 0; sleepRestoreMode = nil }
                else { ready = false }
            }
            if !ready {
                step6Report?.restorationError = "原采集配置恢复失败或未完成第二帧有效揭幕"
                step6Report?.facts.errors += 1
                wakeMaskOpacity = 1; sleepStage = "deep"
                await camera.suspendForDeepSleep(); await renderer.setSleeping(true); await renderer.drain()
            }
        }
        do {
            step6Report?.thermalPolicies = policyEvidence
            try saveStep6()
            _ = try M0ReportStore.write(["state":step6Report?.state ?? "FAILED","phase":step6Report?.phase ?? "unknown","gitCommit":gitCommit],name:"m2_step6_progress.json")
            status = "Step6 \(step6Report?.state ?? "未知")：导出 m2_step6_report.json；是否通过需复核，Trace/功耗/观感未自动签字。"
        } catch { status = "Step6报告保存失败：\(error.localizedDescription)" }
        lastActivity = Date(); lastActivityUptime = ProcessInfo.processInfo.systemUptime
    }
    private func step6Failure(_ message: String) -> NSError {
        NSError(domain:"M2.Step6",code:1,userInfo:[NSLocalizedDescriptionKey:message])
    }
}
