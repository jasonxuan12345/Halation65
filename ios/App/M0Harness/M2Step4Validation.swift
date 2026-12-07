import Metal
import UIKit
import CryptoKit

// Camera is paused. All GPU waits are synchronous on a detached worker; no semaphore leases.
final class M2Step4Validation: @unchecked Sendable {
    struct Case: Codable {
        let tier: String
        let lutMaxError: Float
        let flatFieldMaxError: Float
        let finite: Bool
        let idleRecordingMaxError: Float
        let neutralMaxError: Float
        let masterRangeAndPackingPassed: Bool
        let noPreviewUntouched: Bool
        let masterPlanesUnchanged: Bool
        let passed: Bool
    }
    struct Result: Encodable {
        let cases: [Case]
        let passed: Bool
        let scope = "3 tiers; 256 nonlinear-LUT/flat-field probes each; full-4K three-mode shared production encoder, constant-field preview comparison, full-surface SHA-256 for NoPreviewWrite and master equality; not a camera, SLC hit-rate or performance certification."
    }
    private let device: MTLDevice
    private let progress: @Sendable (String) throws -> Void
    init(device: MTLDevice, progress: @escaping @Sendable (String) throws -> Void) {
        self.device = device; self.progress = progress
    }
    func run() throws -> Result {
        guard let queue = device.makeCommandQueue(), let library = device.makeDefaultLibrary() else { throw failure("Metal unavailable") }
        let optical = try OpticalPipeline(device: device, library: library)
        let resources = try MicroPyramidResources(device: device)
        let pass0 = try PyramidPipeline(device: device, library: library, resources: resources)
        func texture(_ format: MTLPixelFormat, _ width: Int, _ height: Int) throws -> MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
            d.storageMode = .shared; d.usage = [.shaderRead, .shaderWrite]
            guard let t = device.makeTexture(descriptor: d) else { throw failure("Texture allocation") }; return t
        }
        let lutDesc = MTLTextureDescriptor()
        lutDesc.textureType = .type3D; lutDesc.pixelFormat = .rgba16Float
        lutDesc.width = 33; lutDesc.height = 33; lutDesc.depth = 33; lutDesc.storageMode = .shared; lutDesc.usage = .shaderRead
        guard let lut = device.makeTexture(descriptor: lutDesc),
              let input = device.makeBuffer(length: 4096, options: .storageModeShared),
              let output = device.makeBuffer(length: 4096, options: .storageModeShared) else { throw failure("Buffer allocation") }
        func nodes(_ identity: Bool) -> [SIMD4<Float16>] {
            (0..<35937).map { i in
                let r = Float(i % 33) / 32, g = Float(i / 33 % 33) / 32, b = Float(i / 1089) / 32
                return SIMD4(Float16(identity ? r : r * r), Float16(identity ? g : r * g), Float16(identity ? b : b * b * b), 1)
            }
        }
        func upload(_ values: [SIMD4<Float16>]) {
            values.withUnsafeBytes { lut.replace(region: MTLRegionMake3D(0,0,0,33,33,33), mipmapLevel: 0, slice: 0,
                withBytes: $0.baseAddress!, bytesPerRow: 33 * 8, bytesPerImage: 33 * 33 * 8) }
        }
        func submit(_ encode: (MTLCommandBuffer) throws -> Void) throws {
            guard let cb = queue.makeCommandBuffer() else { throw failure("Command allocation") }
            try encode(cb); cb.commit(); cb.waitUntilCompleted()
            guard cb.status == .completed else { throw failure(cb.error?.localizedDescription ?? "GPU error") }
        }
        func digest(_ t: MTLTexture, bytes: Int) throws -> String {
            let row = (t.width * bytes + 255) / 256 * 256
            guard let buffer = device.makeBuffer(length: row * t.height, options: .storageModeShared) else { throw failure("Readback allocation") }
            try submit { cb in
                guard let blit = cb.makeBlitCommandEncoder() else { throw failure("Readback encoder") }
                blit.copy(from: t, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x:0,y:0,z:0),
                    sourceSize: MTLSize(width:t.width,height:t.height,depth:1), to: buffer, destinationOffset: 0,
                    destinationBytesPerRow: row, destinationBytesPerImage: row * t.height)
                blit.endEncoding()
            }
            var hash = SHA256()
            for y in 0..<t.height { hash.update(data: Data(bytes: buffer.contents().advanced(by:y*row), count:t.width*bytes)) }
            return hash.finalize().map { String(format:"%02x",$0) }.joined()
        }
        let nonlinear = nodes(false)
        let values = input.contents().bindMemory(to: SIMD4<Float>.self, capacity: 256)
        for i in 0..<256 {
            // Include all cube corners, equal-fraction boundaries and all six tetrahedra.
            let r = i < 8 ? Float(i & 1) : Float((i * 73) % 257) / 256
            let g = i < 8 ? Float((i >> 1) & 1) : Float((i * 151) % 257) / 256
            let b = i < 8 ? Float((i >> 2) & 1) : Float((i * 199) % 257) / 256
            values[i] = SIMD4(Float(Float16(r)), Float(Float16(g)), Float(Float16(b)), Float(Float16(Float(i) / 255)))
        }
        // Independent barycentric oracle: sort fractional axes and blend four vertices.
        func reference(_ v: SIMD4<Float>) -> SIMD3<Float> {
            let p = [Double(v.x)*32, Double(v.y)*32, Double(v.z)*32]
            var cell = p.map { min(31, Int($0)) }
            let f = (0..<3).map { p[$0] - Double(cell[$0]) }
            let order = (0..<3).sorted { f[$0] > f[$1] }
            let weights = [1-f[order[0]], f[order[0]]-f[order[1]], f[order[1]]-f[order[2]], f[order[2]]]
            var sum = SIMD3<Double>(repeating: 0)
            for vertex in 0..<4 {
                let n = nonlinear[cell[0] + cell[1]*33 + cell[2]*1089]
                sum += SIMD3(Double(n.x),Double(n.y),Double(n.z)) * weights[vertex]
                if vertex < 3 { cell[order[vertex]] += 1 }
            }
            return SIMD3(Float(sum.x), Float(sum.y), Float(sum.z))
        }
        var cases: [Case] = []
        for tier in CaptureTier.allCases {
            try progress("step4.synthetic.\(tier.rawValue)")
            upload(nonlinear)
            let constants = MTLFunctionConstantValues(); var base = UInt32(tier.idtMode)
            constants.setConstantValue(&base, type:.uint, index:0)
            let fn = try library.makeFunction(name:"m2Step4OpticalContract", constantValues:constants)
            let pso = try device.makeComputePipelineState(function:fn)
            let modulator = OpticalModulator()
            var uniforms = modulator.makeUniforms(tier:tier, topLeftChroma:tier != .b, params:.defaults(for:tier),
                rotationQuadrants:0, histSlot:0, frameSeq:0, debugViewMode:0)
            try submit { cb in
                guard let e = cb.makeComputeCommandEncoder() else { throw failure("Contract encoder") }
                e.setComputePipelineState(pso); e.setTexture(lut,index:0); e.setBuffer(input,offset:0,index:0); e.setBuffer(output,offset:0,index:1)
                e.setBytes(&uniforms,length:MemoryLayout<FrameUniforms>.stride,index:2)
                e.dispatchThreads(MTLSize(width:256,height:1,depth:1),threadsPerThreadgroup:MTLSize(width:64,height:1,depth:1)); e.endEncoding()
            }
            let actual = output.contents().bindMemory(to:SIMD4<Float>.self,capacity:256)
            var lutError: Float = 0, flatError: Float = 0, finite = true
            for i in 0..<256 {
                let expected = reference(values[i]); let a = actual[i]
                finite = finite && a.x.isFinite && a.y.isFinite && a.z.isFinite && a.w.isFinite
                lutError = max(lutError, max(abs(a.x-expected.x), max(abs(a.y-expected.y),abs(a.z-expected.z))))
                flatError = max(flatError, abs(a.w-values[i].w))
            }
            upload(nodes(true))
            let ten = tier != .b
            let y = try texture(ten ? .r16Unorm : .r8Unorm,3840,2160)
            let uv = try texture(ten ? .rg16Unorm : .rg8Unorm,1920,1080)
            let outY = try texture(ten ? .r16Unorm : .r8Unorm,3840,2160)
            let outUV = try texture(ten ? .rg16Unorm : .rg8Unorm,1920,1080)
            func fill(_ t: MTLTexture, _ code: UInt16, _ channels: Int) {
                if ten {
                    let data = [UInt16](repeating:code,count:t.width*t.height*channels)
                    data.withUnsafeBytes { t.replace(region:MTLRegionMake2D(0,0,t.width,t.height),mipmapLevel:0,withBytes:$0.baseAddress!,bytesPerRow:t.width*channels*2) }
                } else {
                    let data = [UInt8](repeating:UInt8(code),count:t.width*t.height*channels)
                    data.withUnsafeBytes { t.replace(region:MTLRegionMake2D(0,0,t.width,t.height),mipmapLevel:0,withBytes:$0.baseAddress!,bytesPerRow:t.width*channels) }
                }
            }
            fill(y,ten ? 502 << 6 : 126,1); fill(uv,ten ? 512 << 6 : 128,2)
            uniforms.desharpStrength = 0; uniforms.invLtmStrength = 0; uniforms.halationStrength = 0
            uniforms.vignetteStrength = 0; uniforms.grainSigma = 0
            let read = try device.makeComputePipelineState(function:library.makeFunction(name:"m2Step4ReadPreview")!)
            func run(_ mode: PipelineWorkMode) throws -> [SIMD4<Float>] {
                try submit { cb in
                    try pass0.encode(command:cb,luma:y,uniforms:&uniforms,mode:tier.idtMode,histogram:true,slot:0)
                    try optical.encode(command:cb,tier:tier,mode:mode,topLeft:tier != .b,serious:false,recordingTransfer:false,
                        uniforms:&uniforms,textures:[y,uv,lut,resources.texPyr0B,resources.texPyr0C,resources.texBlueNoise,resources.texPreview1080p,outY,outUV])
                    guard let e = cb.makeComputeCommandEncoder() else { throw failure("Preview encoder") }
                    e.setComputePipelineState(read); e.setTexture(resources.texPreview1080p,index:0); e.setBuffer(output,offset:0,index:0)
                    e.dispatchThreads(MTLSize(width:256,height:1,depth:1),threadsPerThreadgroup:MTLSize(width:64,height:1,depth:1)); e.endEncoding()
                }
                return Array(UnsafeBufferPointer(start:actual,count:256))
            }
            let idle = try run(.idle1080p), rec = try run(.recDualOut)
            var modeError: Float = 0, neutralError: Float = 0
            let neutral: Float = ten ? 0.5 : Float(110.0 / 219.0)
            var packingPassed = true
            // Independent absolute neutral-field oracle, including all four image corners.
            func raw(_ t: MTLTexture, x: Int, y: Int, channels: Int) -> [UInt16] {
                if ten {
                    var v = [UInt16](repeating:0,count:channels)
                    v.withUnsafeMutableBytes { t.getBytes($0.baseAddress!,bytesPerRow:channels*2,from:MTLRegionMake2D(x,y,1,1),mipmapLevel:0) }
                    return v
                }
                var v = [UInt8](repeating:0,count:channels)
                v.withUnsafeMutableBytes { t.getBytes($0.baseAddress!,bytesPerRow:channels,from:MTLRegionMake2D(x,y,1,1),mipmapLevel:0) }
                return v.map(UInt16.init)
            }
            for i in 0..<256 {
                finite = finite && rec[i].x.isFinite && rec[i].y.isFinite && rec[i].z.isFinite
                neutralError = max(neutralError, max(abs(rec[i].x-neutral),max(abs(rec[i].y-neutral),abs(rec[i].z-neutral))))
                let x = i < 4 ? (i & 1) * 3839 : (i * 240 + 15) % 3840
                let y = i < 4 ? (i >> 1) * 2159 : (i * 135 + 17) % 2160
                let yCode = raw(outY,x:x,y:y,channels:1)[0]
                let uvCodes = raw(outUV,x:x>>1,y:y>>1,channels:2)
                if ten {
                    packingPassed = packingPassed && (yCode & 63) == 0 && uvCodes.allSatisfy { ($0 & 63) == 0 } &&
                        abs(Int(yCode >> 6)-502) <= 2 && uvCodes.allSatisfy { abs(Int($0 >> 6)-512) <= 1 }
                } else {
                    packingPassed = packingPassed && abs(Int(yCode)-126) <= 2 && uvCodes.allSatisfy { abs(Int($0)-128) <= 1 }
                }
                modeError = max(modeError,max(abs(idle[i].x-rec[i].x),max(abs(idle[i].y-rec[i].y),abs(idle[i].z-rec[i].z))))
            }
            let before = try digest(resources.texPreview1080p,bytes:4)
            let yBefore = try digest(outY,bytes:ten ? 2 : 1), uvBefore = try digest(outUV,bytes:ten ? 4 : 2)
            _ = try run(.recNoPreviewWrite)
            let untouched = try before == digest(resources.texPreview1080p,bytes:4)
            let yAfter = try digest(outY,bytes:ten ? 2 : 1), uvAfter = try digest(outUV,bytes:ten ? 4 : 2)
            let masterSame = yBefore == yAfter && uvBefore == uvAfter
            cases.append(Case(tier:tier.rawValue,lutMaxError:lutError,flatFieldMaxError:flatError,finite:finite,
                idleRecordingMaxError:modeError,neutralMaxError:neutralError,masterRangeAndPackingPassed:packingPassed,noPreviewUntouched:untouched,masterPlanesUnchanged:masterSame,
                passed:finite && lutError < 0.003 && flatError < 0.001 && modeError < 0.004 && neutralError < 0.004 && packingPassed && untouched && masterSame))
        }
        return Result(cases:cases,passed:cases.count == 3 && cases.allSatisfy(\.passed))
    }
    private func failure(_ message: String) -> NSError {
        NSError(domain:"M2.Step4",code:1,userInfo:[NSLocalizedDescriptionKey:message])
    }
}

struct M2Step4Report: Encodable {
    let schemaVersion = 1
    let step = 4
    let timestamp = Date()
    let gitCommit: String
    let deviceModel = hardwareModel()
    let productionPass0 = "coop_gather_1bank"
    let step3ReleaseStatus = "CONDITIONAL; final real-camera Trace remains Step6"
    let pass0Regression: M2Step3Validation.Result?
    let synthetic: M2Step4Validation.Result?
    let quadOutput: M0QuadValidation
    let liveRuns: [GpuBenchmarkRun]
    let recordings: [M0RecordingEvidence]
    let finalAcceptanceEvaluated = false
    let slcCacheHitRateStatus = "NOT_MEASURED: Instruments/device GPU counters required; private storage is not proof of SLC residency"
    let pending = "Metal System Trace IDLE Pass1 <1.1ms, REC Pass1 <3.6ms, SLC >92%, full pipeline <5ms; S/A/B actual 4K60; 30 visual mode switches with 400% inspection."
}

extension M0Batch1Model {
    func validateM2Step4() async {
        guard ready, !isRunningAction, let renderer, let selection else { return }
        busy = true; ready = false; autoSleep = false; step4Synthetic = nil; step3Synthetic = nil
        let previousIdle = IdleTimerCoordinator.validationIdleDisabled
        IdleTimerCoordinator.validationIdleDisabled = true
        defer { IdleTimerCoordinator.validationIdleDisabled = previousIdle; busy = false }
        let runCommit = gitCommit
        let progress: @Sendable (String) throws -> Void = { phase in
            _ = try M0ReportStore.write(["status":"RUNNING","phase":phase,"gitCommit":runCommit],name:"m2_step4_progress.json")
        }
        do { try progress("stopping.camera") }
        catch { status = "Step4 进度文件创建失败：\(error.localizedDescription)"; ready = true; return }
        await renderer.setSleeping(true); await camera.stop(); await renderer.drain()
        do {
            let results = try await Task.detached(priority:.userInitiated) {
                let pass0 = try M2Step3Validation(device:renderer.device,progress:progress).run()
                let pass1 = try M2Step4Validation(device:renderer.device,progress:progress).run()
                return (pass0,pass1)
            }.value
            step3Synthetic = results.0; step4Synthetic = results.1
            try exportM2Step3(); try exportM2Step4()
            _ = try M0ReportStore.write(["status":"COMPLETED","gitCommit":runCommit],name:"m2_step4_progress.json")
            status = "Step4 数值包已导出：Pass0 \(results.0.correctnessPassed)，Pass1 \(results.1.passed)，quad 输出 \(renderer.quadValidation.outputs.allSatisfy(\.passed))。尚需真实录制和 Trace。"
        } catch {
            status = "Step4 数值测试失败：\(error.localizedDescription)"
            _ = try? M0ReportStore.write(["status":"FAILED","error":error.localizedDescription,"gitCommit":runCommit],name:"m2_step4_progress.json")
            _ = try? M0ReportStore.write(["status":"FAILED","error":error.localizedDescription,"gitCommit":runCommit],name:"m2_step4_report.json")
        }
        if !batch3InBackground {
            do {
                _ = try await camera.start(selection:selection)
                if batch3InBackground { await camera.stop() }
                else { await renderer.setSleeping(false); ready = true; sleepStage = "awake"; wakeMaskOpacity = 0 }
            } catch { status += "；相机恢复失败：\(error.localizedDescription)" }
        }
        lastActivity = Date(); lastActivityUptime = ProcessInfo.processInfo.systemUptime
    }

    func runM2Step4Live() async {
        guard ready, controlsMatchCapture, !isRunningAction, let renderer, let selection else { return }
        guard selection.fps == 60, !forceTierBMock, simulatedThermal == "system" else {
            status = "Step4 实采：请选真实 S/A/B、4K60，关闭 forceTierBMock，温控选 system，并应用采集配置。"; return
        }
        autoSleep = false
        let previousIdle = IdleTimerCoordinator.validationIdleDisabled
        IdleTimerCoordinator.validationIdleDisabled = true
        let previousCodec = probeCodec, previousAudio = recordAudio
        defer {
            IdleTimerCoordinator.validationIdleDisabled = previousIdle
            probeCodec = previousCodec; recordAudio = previousAudio
            busy = false; batch3Busy = false
        }
        let start = Date()
        await runGpuBenchmark(mode:.idle1080p,diagnosticsEnabled:false,durationSeconds:10,label:"M2Step4_IDLE_4K60")
        if let run = lastBenchmark, run.label == "M2Step4_IDLE_4K60", run.window.startTimestamp >= start { step4LiveRuns.append(run) }
        guard !batch3InBackground, ready else { status = "Step4 被后台中断；未判定通过"; return }
        probeCodec = "HEVC"; recordAudio = false
        await startBatch3Recording()
        guard recordingActive else { status = "Step4 真实 HEVC 录制未启动：\(batch3Status)"; return }
        busy = true
        do {
            try Task.checkCancellation()
            try await Task.sleep(for:.seconds(1))
            _ = await renderer.endWindow() // Record-start warmup is excluded, never silently trimmed from a measured window.
            for audit in [false,true] {
                guard !batch3InBackground, recordingActive else { throw CancellationError() }
                diagnosticAuditsEnabled = audit; syncOpticalControls()
                status = "Step4 真实 4K60 HEVC：10秒\(audit ? "数值审计" : "性能窗口")…"
                await renderer.beginWindow()
                try await Task.sleep(for:.seconds(10))
                let window = await renderer.endWindow()
                guard !batch3InBackground, recordingActive else { throw CancellationError() }
                step4LiveRuns.append(GpuBenchmarkRun(label:audit ? "M2Step4_HEVC_Audit" : "M2Step4_HEVC_Performance",
                    selection:selection,workMode:.recDualOut,diagnosticsEnabled:audit,
                    seriousThermal1Tap:opticalParams.seriousThermal1Tap,calibration:opticalParams,
                    thermalState:thermalStateString(ProcessInfo.processInfo.thermalState),window:window))
                try exportM2Step4() // Preserve the first complete window if a later phase is interrupted.
            }
            batch3Busy = false
            await stopBatch3Recording(reason:"m2_step4_suite")
            try exportM2Step4()
            status = "Step4 本档实采完成：m2_step4_report.json、m0_batch3_report.json 和 HEVC MOV 已保存。Trace/SLC 与观感仍需核验。"
        } catch {
            batch3Busy = false
            await stopBatch3Recording(reason:"m2_step4_interrupted")
            _ = try? exportM2Step4()
            status = "Step4 实采中断，完整窗口已保留，未判定通过：\(error.localizedDescription)"
        }
    }
    func exportM2Step4() throws {
        guard let renderer else { return }
        _ = try M0ReportStore.write(M2Step4Report(gitCommit:gitCommit,pass0Regression:step3Synthetic,
            synthetic:step4Synthetic,quadOutput:renderer.quadValidation,liveRuns:step4LiveRuns,recordings:recordingEvidence),name:"m2_step4_report.json")
    }
}
