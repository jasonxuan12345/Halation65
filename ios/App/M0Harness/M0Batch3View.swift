import SwiftUI

struct M0Batch3Controls: View {
    @ObservedObject var model: M0Batch1Model

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Step 2 · 8s / 45s 流控与锁参唤醒").font(.headline)
            Text(model.batch3Status).font(.footnote).textSelection(.enabled)
            Text("状态 \(model.sleepStage) · 唤醒记录 \(model.wakeEvidence.count) · MOV 记录 \(model.recordingEvidence.count)")
                .font(.caption.monospaced())
            Toggle("8 秒轻睡眠 / 45 秒深睡眠（空闲计时）", isOn: $model.autoSleep)
                .disabled(model.isRunningAction)
                .onChange(of: model.autoSleep) { _, _ in model.configureAutomaticSleep() }
            Text("轻睡眠需 60fps 且陀螺仪静止 8 秒；45 秒无活动或机身朝下进入深睡眠。运动传感器：\(model.motion.available ? "可用" : "不可用，禁用自动轻睡眠")")
                .font(.caption)
            HStack {
                Button("轻睡眠") { Task { await model.sleepBatch3(deep: false) } }
                    .disabled(model.isRunningAction || !model.ready || model.selection?.fps != 60)
                Button("深睡眠") { Task { await model.sleepBatch3(deep: true) } }
                    .disabled(model.isRunningAction || !model.ready)
                Button("唤醒") { Task { await model.wakeBatch3() } }
                    .disabled(model.sleepStage == "awake" || model.batch3Busy)
            }.buttonStyle(.bordered)
            Button("50 次深睡眠 / 第二帧揭幕验证") { Task { await model.runWakeCycles() } }
                .disabled(model.isRunningAction || !model.controlsMatchCapture)
            Picker("热状态策略", selection: $model.simulatedThermal) {
                Text("系统实测").tag("system")
                Text("模拟 fair").tag("fair")
                Text("模拟 serious").tag("serious")
                Text("模拟 critical").tag("critical")
            }.disabled(model.batch3Busy || model.sleepStage != "awake")
            Button("10 秒显示节奏采样（生产模式，诊断关）") { Task { await model.runDisplayProbe() } }
                .disabled(model.isRunningAction || !model.controlsMatchCapture)
            Picker("监看表面（应用采集配置后生效）", selection: $model.displaySurfaceMode) {
                Text("SDR 10-bit / Rec.709").tag(DisplaySurfaceMode.sdr)
                Text("EDR Float / Linear sRGB").tag(DisplaySurfaceMode.extendedLinear)
            }.disabled(model.isRunningAction)
            Toggle("三脚架暗场监看（1.5 秒过渡）", isOn: $model.cinemaMonitor)
                .onChange(of: model.cinemaMonitor) { _, _ in model.syncMonitorControls() }
            Picker("监看片门", selection: $model.monitorAspect) {
                Text("完整").tag("full")
                Text("2.35:1").tag("wide")
                Text("XPAN 65:24").tag("xpan")
            }.onChange(of: model.monitorAspect) { _, _ in model.syncMonitorControls() }
            Picker("监看方向", selection: $model.monitorRotation) {
                ForEach(0..<4) { Text("\($0 * 90)°").tag(UInt32($0)) }
            }.onChange(of: model.monitorRotation) { _, _ in model.syncMonitorControls() }
            Button("Step 5：Pass 2 GPU 数值验证") { Task { await model.validateM2Step5() } }
                .disabled(model.isRunningAction || !model.controlsMatchCapture)
            Button("Step 5：10 分钟 fair 真实录制与暗场过渡") { Task { await model.runM2Step5Live() } }
                .disabled(model.isRunningAction || !model.controlsMatchCapture || model.selection?.fps != 60)
            Text("模拟值与真实热状态分别记录。EDR 表面不等于 HDR 源内容；当前 Pass1 预览为 SDR，辅助 LUT 接口预留给 Pure Log。功耗与黑闪须真机检查。").font(.caption)
            Divider()
            Picker("真实编码", selection: $model.probeCodec) {
                Text("HEVC Main10 / Main").tag("HEVC")
                Text("ProRes 422 LT（尝试）").tag("ProRes422LT")
                Text("ProRes 422（尝试）").tag("ProRes422")
            }.disabled(model.isRunningAction)
            Toggle("采集同源麦克风音频", isOn: $model.recordAudio).disabled(model.isRunningAction)
            if model.recordingActive {
                Button("停止并封装 MOV") { Task { await model.stopBatch3Recording() } }
                    .buttonStyle(.borderedProminent).disabled(model.batch3Busy)
            } else {
                Button("开始真实录制（当前档位）") { Task { await model.startBatch3Recording() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.busy || model.sweeping || model.benchmarking || model.batch3Busy ||
                        model.sleepStage == "deep" || !model.controlsMatchCapture)
            }
            Text("S/A 输出 10-bit SDR；B 输出 8-bit sRGB。文件写入 M0Reports。请录 5–10 秒并说话，停止后检查报告和 MOV。").font(.caption)
            Button("导出 Batch 3 报告 (m0_batch3_report.json)") { Task { await model.exportBatch3() } }
                .disabled(model.batch3Busy || model.recordingActive || model.renderer == nil)
            Text("同步导出 m2_step2_report.json，包含相机定配、隔帧统计及每次唤醒的第二帧与控制恢复证据。")
                .font(.caption)
            Text("文件 App → 我的 iPhone → Halation65 M0 → M0Reports").font(.caption)
        }
        .padding(.vertical, 8)
    }
}
