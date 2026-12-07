import SwiftUI
import QuartzCore

#if !H65_LIVE_UI
@main
struct Halation65M0App: App {
    var body: some Scene { WindowGroup { M0Batch2View() } }
}

#endif

private struct M0Batch2View: View {
    @StateObject private var model = M0Batch1Model()
    @Environment(\.scenePhase) private var scenePhase
    @GestureState private var touchActive = false

    var body: some View {
        ScrollViewReader { proxy in
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("M4 · 一键真机验证").font(.title2.bold())
                    .id("monitorTop")
                Text("版本 \(model.gitCommit.prefix(7)) · 保持竖屏").font(.caption).foregroundStyle(.secondary)

                if let renderer = model.renderer {
                    M0MetalPreview(renderer: renderer, hardware: model.hardwareControls)
                        .aspectRatio(9.0 / 16.0, contentMode: .fit)
                        .frame(maxHeight: 340).frame(maxWidth: .infinity)
                        .background(.black)
                        .overlay {
                            ZStack {
                                Color.black
                                Button("轻触唤醒取景") { Task { await model.wakeBatch3() } }
                                    .foregroundStyle(.white)
                                    .disabled(model.batch3Busy)
                            }
                            .opacity(model.wakeMaskOpacity)
                            .allowsHitTesting(model.wakeMaskOpacity > 0)
                            .animation(.easeOut(duration: 0.12), value: model.wakeMaskOpacity)
                        }
                }

                M4OneClickPanel(model: model)
                    .opacity(Double(model.effectivePreviewPolicy.hudOpacity))
                    .animation(.easeOut(duration: model.hudTransitionSeconds), value: model.effectivePreviewPolicy.hudOpacity)
                if !model.hardwareToast.isEmpty { Text(model.hardwareToast).font(.callout).accessibilityAddTraits(.updatesFrequently) }
                Button(model.m4Recording ? "停止录制" : "录制") {
                    Task { await model.m4Shutter(source: "screen", at: ProcessInfo.processInfo.systemUptime) }
                }.disabled(model.m4QuickRunning || !model.ready || !model.effectivePreviewPolicy.recordingAllowed)
                DisclosureGroup("高级调试（通常不用）") {
                VStack(alignment: .leading, spacing: 12) {
                Text("\(hardwareModel()) · iOS \(UIDevice.current.systemVersion) · C++ -O\(model.cxxOptimizationLevel) · LTO \(model.ltoMode) · Thermal \(model.thermalState)")
                    .font(.caption)
                Text(model.status).font(.footnote).textSelection(.enabled)
                if model.exposureNDRecommended {
                    Text("建议加装外置 ND").font(.footnote).foregroundStyle(.orange)
                }
                Text(model.audioCaptureMode).font(.caption.bold())
                Group {
                    TextField("场景标签（window / night / neon / warm / sunset_ND）", text: $model.m4Scenario)
                        .textFieldStyle(.roundedBorder)
                        .onChange(of: model.m4Scenario) { _, value in model.camera.m4Telemetry.update(["scenario": value]) }
                    Text(model.m4OpticalStatus).font(.caption2.monospaced())
                    Picker("电网频率", selection: $model.m4MainsHz) {
                        Text("50 Hz").tag(50); Text("60 Hz").tag(60)
                    }.pickerStyle(.segmented).onChange(of: model.m4MainsHz) { _, _ in model.setM4Mains() }
                    Toggle("30fps / 50Hz 专业快门 1/100", isOn: $model.m4Professional50Hz)
                        .onChange(of: model.m4Professional50Hz) { _, _ in model.setM4Mains() }
                    Text("曝光偏移 \(model.m4ExposureBias, specifier: "%.2f") EV").font(.caption)
                    Slider(value: $model.m4ExposureBias, in: -2...2, step: 1.0/3)
                        .disabled(model.m4Recording)
                        .onChange(of: model.m4ExposureBias) { _, value in model.camera.exposureAE.setUserExposureBiasEV(value) }
                    Text("本物理镜头近焦倍率 \(model.m4NearScale, specifier: "%.4f")；默认1表示未标定").font(.caption)
                    Slider(value: Binding(get: { model.m4NearScale }, set: { model.setM4NearScale($0) }), in: 0.92...1.10)
                        .disabled(model.m4Recording)
                    HStack {
                        Button("近端对焦") { Task { await model.setM4Focus(0) } }
                        Button("远端对焦") { Task { await model.setM4Focus(1) } }
                        Button("恢复AF") { Task { await model.setM4Focus(nil) } }
                    }.disabled(model.m4Recording || !model.ready)
                    Button("加载合成对照双 LUT（可选）") { Task { await model.loadM4TestLUTs() } }
                        .disabled(model.isRunningAction || !model.ready)
                    Button(model.m4Recording ? "停止 M4 验证录像并导出 CSV" : "开始 M4 验证录像（竖屏）") {
                        Task { if model.m4Recording { await model.stopM4Recording() } else { await model.startM4Recording() } }
                    }.buttonStyle(.borderedProminent).disabled(model.m4Busy || !model.ready)
                    Button("导出当前 M4 CSV") { Task { await model.exportM4CSV() } }
                    Text(model.m4Status).font(.footnote)
                    Text("M0Reports/\(model.m4ExportName)").font(.caption2).textSelection(.enabled)
                }
                Group {
                    Button("Step5：当前方向双档样片（各6秒）") { Task { await model.runM3Step5(test: "orientation") } }
                    Button("Step5：4K60 20分钟 VFR 有声长录") { Task { await model.runM3Step5(test: "long") } }
                    Button("Step5：25秒 M4 活跃编码降载实测") { Task { await model.runM3Step5(test: "m4") } }
                    Button("Step5：真实低空间录至2GB红线") { Task { await model.runM3Step5(test: "storage") } }
                    Button("Step5：1.2GB录像移动入相册") { Task { await model.runM3Step5(test: "move") } }
                    Text("四个持机方向分别运行双档样片；长录需21GB即时空间，并拍摄毫秒光条/整秒蜂鸣源。报告和录像使用独立编号。")
                        .font(.caption)
                }.disabled(!model.ready || model.isRunningAction || model.m3Step5Running)
                if model.m3Step5Running {
                    Button("停止 Step5 并保存当前录像") { model.m3Step5StopRequested = true; model.m3Recorder?.requestStop(reason: "user") }
                        .tint(.red)
                }
                Group {
                    Button("Step4：30次极速启停 + 首帧前停止") { Task { await model.runM3Step4(test: "rapid") } }
                    Button("Step4：25秒分片实录（可切后台/来电）") { Task { await model.runM3Step4(test: "record") } }
                    Button("Step4：音频停流安全封包") { Task { await model.runM3Step4(test: "stall") } }
                    Button("Step4：模拟低空间看门狗") { Task { await model.runM3Step4(test: "storage") } }
                    Button("Step4：准备崩溃恢复测试") { Task { await model.runM3Step4(test: "recovery") } }
                    Text("测试录像和报告可按原方式导出；未成功保存到相册的原片会留在本机。")
                        .font(.caption)
                }.disabled(!model.ready || model.isRunningAction || model.m3Step4Running)
                Button("Step4：允许保存相册（可选）") { Task { await model.prepareM3PhotoLibrary() } }
                    .disabled(model.m3Step4Running)
                Button("Step4：扫描并导出待恢复录像") { Task { await model.scanM3Pending() } }
                    .disabled(model.m3Step4Running)
                if model.m3Step4Running {
                    Button("结束 Step4 并保存") { model.m3Step4StopRequested = true; model.m3Recorder?.requestStop(reason: "user") }
                    if model.m3Step4CrashReady {
                        Button("模拟进程崩溃：不封包退出 App") { model.crashM3Step4ForValidation() }.tint(.red)
                    }
                }
                Group {
                    Button("Step3：准备麦克风权限与预览") { Task { await model.prepareM3Step3Audio() } }
                    Button("Step3：标准 +6dB · 30秒原声") { Task { await model.runM3Step3(test: "standard") } }
                    Button("Step3：PAD 0dB · 30秒原声") { Task { await model.runM3Step3(test: "pad") } }
                    Button("Step3：模拟停流 · 验证安全封包") { Task { await model.runM3Step3(test: "stall") } }
                    Button("Step3：模拟无麦 · 静音实录") { Task { await model.runM3Step3(test: "videoOnly") } }
                    Text("先准备权限，再录标准/PAD；30秒内可戴摘 AirPods。真实拒绝权限需在系统设置关闭麦克风后冷启动，再录标准档。")
                        .font(.caption)
                }.disabled(!model.ready || model.isRunningAction || model.m3Step3Running)
                if model.m3Step3Running {
                    Button("结束 Step3 录制并保存") { model.m3Step3StopRequested = true }
                }
                Button("M3 Step 2：一键 GPU 回读与双档实录") { Task { await model.runM3Step2() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.ready || model.isRunningAction || model.m3Step2Running)
                Toggle("Step2 使用 Left 6-Tap（首次保持关闭，先验证 Center）",isOn:$model.m3Step2UseLeft)
                    .font(.caption).disabled(model.isRunningAction || model.m3Step2Running)
                Button("M3 Step 1：六帧池 / VT 预热与失效重建") { Task { await model.runM3Step1() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.ready || model.isRunningAction)
                Button("M3 Step 1：准备真实后台 Flush 验证") { Task { await model.armM3BackgroundPoolProbe() } }
                    .disabled(!model.ready || model.isRunningAction)
                Text("返回 App 时取景可自动唤醒；后台回收结果以 JSON 报告为准。")
                    .font(.caption)
                Button("M2：一键测 GPU 耗时") { Task { await model.runM2GPUProfile() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.ready || model.isRunningAction)
                Button("Step 6：一键完整验证（不生成视频）") { Task { await model.runM2Step6() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.ready || model.isRunningAction || model.step6Running)
                Button("Step 5：一键 30 秒 EDR 诊断") { Task { await model.runM2Step5ShortDiagnostic() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.ready || model.isRunningAction || model.shortDisplayDiagnosticRunning)

                M0Batch3Controls(model: model)
                Button("Step 4：数值回归（包含 Pass 0）") { Task { await model.validateM2Step4() } }
                    .disabled(!model.controlsMatchCapture || model.isRunningAction)
                Text("一次运行三档 Pass0 18项、四面体/平场、三模式及 NoPreview 写保护；无性能微基准。")
                    .font(.caption)
                Button("Step 4：本档 4K60 真实录制审计") { Task { await model.runM2Step4Live() } }
                    .disabled(!model.controlsMatchCapture || model.isRunningAction)
                Text("自动运行10秒 IDLE、真实 HEVC 录制性能/数值各10秒。S/A/B 分别应用后各运行一次。报告不会代替 Metal System Trace 或 SLC 实测。")
                    .font(.caption)
                if let capability = model.capability, !model.recordingActive, !model.batch3Busy, model.sleepStage == "awake" {
                    Group {
                        Picker("物理镜头", selection: $model.lensID) {
                            ForEach(capability.lenses) { lens in
                                Text("\(lens.name) · \(lens.position)").tag(lens.id)
                            }
                        }
                        Picker("4K 帧率", selection: $model.fps) {
                            ForEach([24, 30, 60], id: \.self) { Text("\($0) fps").tag($0) }
                        }.pickerStyle(.segmented)
                        Picker("底片档", selection: $model.tier) {
                            ForEach(CaptureTier.allCases) { Text($0.rawValue).tag($0) }
                        }
                        Toggle("forceTierBMock · 强制 sRGB 8-bit", isOn: $model.forceTierBMock)
                        Button(model.candidate == nil ? "此镜头 / 帧率 / 底片组合不支持" : "应用采集配置") {
                            Task { await model.applyControls() }
                        }
                        .disabled(model.candidate == nil || model.isRunningAction)
                        .buttonStyle(.borderedProminent)
                    }

                    Divider()

                    Group {
                        Text("Batch 2 渲染工作模式 & 调试图层").font(.subheadline.bold())
                        Picker("工作模式", selection: $model.workMode) {
                            ForEach(PipelineWorkMode.allCases) { Text($0.label).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .onChange(of: model.workMode) { _, _ in model.syncOpticalControls() }

                        Picker("调试视图", selection: $model.debugViewMode) {
                            ForEach(DebugViewMode.allCases) { Text($0.label).tag($0) }
                        }
                        .onChange(of: model.debugViewMode) { _, _ in model.syncOpticalControls() }

                        Toggle("开启逐帧诊断校验 (GPU 基准测试时建议关闭)", isOn: $model.diagnosticAuditsEnabled)
                            .font(.caption)
                            .onChange(of: model.diagnosticAuditsEnabled) { _, _ in model.syncOpticalControls() }
                    }

                    Divider()

                    Group {
                        Text("光学与相位实时标定滑块").font(.subheadline.bold())
                        CalibrationSlider(title: "chromaOffsetScale", value: $model.opticalParams.chromaOffsetScale, range: 0...2)
                            .onChange(of: model.opticalParams.chromaOffsetScale) { _, _ in model.syncOpticalControls() }
                        CalibrationSlider(title: "previewGrainCompGain", value: $model.opticalParams.previewGrainCompGain, range: 0.8...2.0)
                            .onChange(of: model.opticalParams.previewGrainCompGain) { _, _ in model.syncOpticalControls() }
                        CalibrationSlider(title: "desharpStrength", value: $model.opticalParams.desharpStrength, range: 0...1)
                            .onChange(of: model.opticalParams.desharpStrength) { _, _ in model.syncOpticalControls() }
                        CalibrationSlider(title: "invLtmStrength", value: $model.opticalParams.invLtmStrength, range: 0...1)
                            .onChange(of: model.opticalParams.invLtmStrength) { _, _ in model.syncOpticalControls() }
                        CalibrationSlider(title: "halationStrength", value: $model.opticalParams.halationStrength, range: 0...1)
                            .onChange(of: model.opticalParams.halationStrength) { _, _ in model.syncOpticalControls() }
                        CalibrationSlider(title: "grainSigma", value: $model.opticalParams.grainSigma, range: 0...0.04)
                            .onChange(of: model.opticalParams.grainSigma) { _, _ in model.syncOpticalControls() }
                        CalibrationSlider(title: "vignetteStrength", value: $model.opticalParams.vignetteStrength, range: 0...0.6)
                            .onChange(of: model.opticalParams.vignetteStrength) { _, _ in model.syncOpticalControls() }
                        Toggle("模拟 .serious 1-Tap 退化", isOn: $model.opticalParams.seriousThermal1Tap)
                            .font(.caption)
                            .onChange(of: model.opticalParams.seriousThermal1Tap) { _, _ in model.syncOpticalControls() }
                        Button("重置光学默认参数", action: model.resetOpticalDefaults)
                            .font(.caption)
                    }

                    Divider()

                    Group {
                        Text("LUT 烘焙与 PoC 3–4 压测").font(.subheadline.bold())
                        Button("M2 Step 1：10,000 次三槽 / 零拷贝专项验证") {
                            Task { await model.validateM2Step1() }
                        }.disabled(!model.controlsMatchCapture || model.isRunningAction)
                        Text("LUT 高频滑块 · 白平衡 \(model.strength, specifier: "%.2f")")
                            .font(.caption)
                        Slider(value: $model.strength, in: -1...1)
                            .disabled(!model.colorControlsAvailable)
                            .onChange(of: model.strength) { _, _ in Task { await model.updateStrength() } }
                        Toggle("保留环境暖光", isOn: $model.preserveAmbientWarmth)
                            .onChange(of: model.preserveAmbientWarmth) { _, _ in model.updateM4ColorControls() }
                        Picker("外置 ND 补偿", selection: $model.ndCompensationStops) {
                            ForEach(CameraColorControls.ndStops, id: \.self) { Text("\($0) EV").tag($0) }
                        }.onChange(of: model.ndCompensationStops) { _, _ in model.updateM4ColorControls() }
                        Text("Base LUT 强度 \(model.baseLutOpacity, specifier: "%.2f")").font(.caption)
                        Slider(value: $model.baseLutOpacity, in: 0...1)
                            .onChange(of: model.baseLutOpacity) { _, _ in model.updateM4ColorControls() }
                        Text("Look LUT 强度 \(model.lookLutOpacity, specifier: "%.2f")").font(.caption)
                        Slider(value: $model.lookLutOpacity, in: 0...1)
                            .onChange(of: model.lookLutOpacity) { _, _ in model.updateM4ColorControls() }
                        Text("白平衡 G–M \(model.whiteBalanceGM, specifier: "%.2f")").font(.caption)
                        Slider(value: $model.whiteBalanceGM, in: -1...1)
                            .onChange(of: model.whiteBalanceGM) { _, _ in model.updateM4ColorControls() }

                        Button(model.sweeping ? "60Hz LUT 自动扫频运行中…" : "10s / 60Hz LUT 热切压测 (复测 -O3 Bake)") {
                            Task { await model.sweep() }
                        }.disabled(!model.controlsMatchCapture || model.isRunningAction)

                        Button(model.benchmarking ? "GPU 基准跑测中…" : "PoC 3：10s 强光 NaN & 直方图校验 (REC DualOut + 诊断开)") {
                            Task {
                                await model.runGpuBenchmark(
                                    mode: .recDualOut,
                                    diagnosticsEnabled: true,
                                    durationSeconds: 10,
                                    label: "PoC3_Pyramid_NaN_Hist_Audit")
                            }
                        }.disabled(!model.controlsMatchCapture || model.isRunningAction)

                        Button(model.benchmarking ? "GPU 基准跑测中…" : "PoC 4：10s 纯 GPU 耗时基准 (REC DualOut · 目标 <5.5ms)") {
                            Task {
                                await model.runGpuBenchmark(
                                    mode: .recDualOut,
                                    diagnosticsEnabled: false,
                                    durationSeconds: 10,
                                    label: "PoC4_REC_DualOut_PureGPU")
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!model.controlsMatchCapture || model.isRunningAction)

                        Button(model.benchmarking ? "GPU 基准跑测中…" : "PoC 4：10s IDLE 1080p 纯 GPU 基准") {
                            Task {
                                await model.runGpuBenchmark(
                                    mode: .idle1080p,
                                    diagnosticsEnabled: false,
                                    durationSeconds: 10,
                                    label: "PoC4_IDLE_1080p_PureGPU")
                            }
                        }.disabled(!model.controlsMatchCapture || model.isRunningAction)
                    }

                    if let stress = model.lastStress {
                        Text("Bake ms · P50 \(stress.bakeMS.p50, specifier: "%.3f") / P95 \(stress.bakeMS.p95, specifier: "%.3f") / max \(stress.bakeMS.max, specifier: "%.3f")\n发布 \(stress.published) · 跳过 \(stress.slotContentionAttempts) · 窗内帧 \(stress.window?.completed ?? 0)/\(stress.window?.submitted ?? 0) · 尾排 \(stress.window?.drainTailSeconds ?? 0, specifier: "%.3f")s")
                            .font(.caption.monospaced())
                    }

                    if let bench = model.lastBenchmark {
                        let g = bench.window.gpuTimings
                        Text("[\(bench.label)]\nTotal ms P50 \(g.totalGpuMS.p50, specifier: "%.3f") / P95 \(g.totalGpuMS.p95, specifier: "%.3f") / max \(g.totalGpuMS.max, specifier: "%.3f")\nPass0 P50 \(g.pass0MS.p50, specifier: "%.3f") · Pass1 P50 \(g.pass1MS.p50, specifier: "%.3f") · Pass2 P50 \(g.pass2MS.p50, specifier: "%.3f")\n完成 \(bench.window.completed)/\(bench.window.submitted) · 采集丢帧 \(bench.window.captureDrops) · 在途丢帧 \(bench.window.inFlightDrops) · NaN/Inf \(bench.window.pyramidAudit.nanCount)/\(bench.window.pyramidAudit.infCount) · 编码越界 \(bench.window.mockEncodeAudit.rangeViolations)/LSB \(bench.window.mockEncodeAudit.lsbAlignmentViolations)")
                            .font(.caption.monospaced())
                    }

                    Group {
                        Text("实时遥测 · 帧 \(model.telemetry.rendered) · 丢帧 \(model.telemetry.droppedFrames) (采集 \(model.telemetry.captureDrops) / 在途 \(model.telemetry.inFlightDrops) / Drawable \(model.telemetry.noDrawableDrops))\nGPU Total \(model.telemetry.lastTotalGpuMS, specifier: "%.2f") ms (P0 \(model.telemetry.lastPass0MS, specifier: "%.2f") · P1 \(model.telemetry.lastPass1MS, specifier: "%.2f") · P2 \(model.telemetry.lastPass2MS, specifier: "%.2f"))\nNaN \(model.telemetry.pyramidAudit.nanCount) · Inf \(model.telemetry.pyramidAudit.infCount) · MaxHal \(model.telemetry.pyramidAudit.maxHalation, specifier: "%.2f") · 编码违例 \(model.telemetry.mockEncodeAudit.rangeViolations)/\(model.telemetry.mockEncodeAudit.lsbAlignmentViolations)\nHist Y_p99 \(model.telemetry.lastHistogram?.yP99 ?? 0, specifier: "%.3f") · px \(model.telemetry.lastHistogram?.totalPixels ?? 0) · 读耗时 \(model.telemetry.lastHistogram?.readbackMicroseconds ?? 0, specifier: "%.1f") µs")
                            .font(.caption.monospaced())
                    }

                    Button("保存当前调试视图 PNG") { Task { await model.saveScreenshot() } }
                        .disabled(!model.ready || model.isRunningAction)

                    Button("导出 Batch 2 报告 (m0_batch2_report.json)") { Task { await model.exportReport() } }
                        .buttonStyle(.borderedProminent)
                        .disabled(!model.ready || model.isRunningAction)

                    Button("导出 Batch 0 自检测试文件", action: model.exportBatch0)
                        .font(.caption).disabled(model.isRunningAction)

                    Text("文件 App → 我的 iPhone → Halation65 M0 → M0Reports")
                        .font(.caption).foregroundStyle(.secondary)
                }
                }
                }.disabled(model.m4QuickRunning)
            }
            .padding()
        }
        .scrollDisabled(model.shortDisplayDiagnosticRunning || model.step6Running)
        .disabled(model.step6Running || model.m3Step2Running)
        .overlay(alignment: .topTrailing) {
            if model.m3Step2Running {
                Button("停止 Step2") { model.m3Step2CancelRequested = true }
                    .buttonStyle(.borderedProminent).padding()
            }
            if model.step6Running {
                Button("停止 Step6") { model.step6CancelRequested = true; model.wakeLoopCancelled = true }
                    .buttonStyle(.borderedProminent).padding()
            }
        }
        .onChange(of: model.step6Running) { _, running in
            if running { proxy.scrollTo("monitorTop", anchor: .top) }
        }
        .onChange(of: model.m3Step5Running) { _, running in
            if running { proxy.scrollTo("monitorTop", anchor: .top) }
        }
        .onChange(of: model.shortDisplayDiagnosticRunning) { _, running in
            if running { proxy.scrollTo("monitorTop", anchor: .top) }
        }
        .overlay {
            if model.tripodDimmed {
                Color.black.opacity(0.001).ignoresSafeArea()
                    .contentShape(Rectangle()).onTapGesture { model.wakeM4Tripod() }
                    .accessibilityLabel("轻触唤醒取景，继续录制")
            }
        }
        .simultaneousGesture(DragGesture(minimumDistance: 0)
            .updating($touchActive) { _, active, _ in active = true }
            .onChanged { _ in model.touchBatch3() })
        .onChange(of: touchActive) { _, active in
            model.touchActive = active
            model.touchBatch3()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { Task { await model.batch3Background() } }
            else if phase == .active {
                model.batch3InBackground = false; model.touchBatch3()
                Task { await model.scanM3Pending() }
            }
        }
        .alert("设备温度过高", isPresented: $model.thermalAlert) {
            Button("知道了", role: .cancel) {}
        } message: { Text("录像已安全收尾，降温前无法开始新的录制。") }
        .task { await model.initialize() }
        .task {
            while !Task.isCancelled {
                await model.batch3Tick()
                try? await Task.sleep(for: .milliseconds(32))
            }
        }
        .task {
            while !Task.isCancelled {
                await model.refreshTelemetry()
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
        }
    }
}

private struct CalibrationSlider: View {
    let title: String
    @Binding var value: Float
    let range: ClosedRange<Float>

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(title): \(value, specifier: "%.3f")").font(.caption2.monospaced())
            Slider(value: $value, in: range)
        }
    }
}

private struct M0MetalPreview: UIViewRepresentable {
    let renderer: M0ProbeRenderer
    let hardware: HardwareControlCoordinator
    func makeUIView(context: Context) -> MetalView {
        let view = MetalView()
        renderer.attach(view.layer as! CAMetalLayer)
        hardware.attach(to: view)
        return view
    }
    func updateUIView(_ uiView: MetalView, context: Context) {}
    final class MetalView: UIView {
        override class var layerClass: AnyClass { CAMetalLayer.self }
    }
}
