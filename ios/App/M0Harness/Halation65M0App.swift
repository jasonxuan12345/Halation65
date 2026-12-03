import SwiftUI
import QuartzCore

@main
struct Halation65M0App: App {
    var body: some Scene { WindowGroup { M0Batch1View() } }
}

private struct M0Batch1View: View {
    @StateObject private var model = M0Batch1Model()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("M0 · Batch 1").font(.title2.bold())
                Text("\(hardwareModel()) · iOS \(UIDevice.current.systemVersion)").font(.caption)
                Text("Git \(model.gitCommit)").font(.caption2.monospaced()).textSelection(.enabled)
                if let renderer = model.renderer {
                    M0MetalPreview(renderer: renderer)
                        .aspectRatio(9.0/16.0, contentMode: .fit)
                        .frame(maxHeight: 340).frame(maxWidth: .infinity)
                        .background(.black)
                }
                Text(model.status).font(.footnote).textSelection(.enabled)
                if let capability = model.capability {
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
                    .disabled(model.candidate == nil || model.busy || model.sweeping)
                    .buttonStyle(.borderedProminent)
                    Toggle("10-bit 验身条纹 fract(Y_full × 64)", isOn: $model.stripes)
                        .onChange(of: model.stripes) { _, value in model.renderer?.setStripes(value) }
                    Text("关闭条纹显示正常 LUT。白墙验身请使用 S/A 的 x420 档。")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("LUT 高频滑块 · 白平衡 \(model.strength, specifier: "%.2f")")
                        .font(.caption)
                    Slider(value: $model.strength, in: -1...1)
                        .disabled(model.busy || model.sweeping || !model.ready)
                        .onChange(of: model.strength) { _, _ in Task { await model.updateStrength() } }
                    Button(model.sweeping ? "60Hz 自动扫频运行中…" : "10 秒 / 60Hz LUT 自动扫频热切压测") {
                        Task { await model.sweep() }
                    }.disabled(!model.controlsMatchCapture || model.busy || model.sweeping)
                    if let stress = model.lastStress {
                        Text("烘焙 ms · P50 \(stress.bakeMS.p50, specifier: "%.3f") / P95 \(stress.bakeMS.p95, specifier: "%.3f") / max \(stress.bakeMS.max, specifier: "%.3f")\n发布 \(stress.published) · 槽竞争跳过 \(stress.slotContentionAttempts) · 烘焙错误 \(stress.bakeErrors)")
                            .font(.caption.monospaced())
                    }
                    Text("帧 \(model.telemetry.rendered) · 丢帧 \(model.telemetry.droppedFrames) · GPU 校验 \(model.telemetry.checksumFrames)\n撕裂 \(model.telemetry.tearingErrors) · GPU 错误 \(model.telemetry.gpuErrors) · 映射错误 \(model.telemetry.mappingErrors)")
                        .font(.caption.monospaced())
                    Button("保存当前验身条纹 PNG") { Task { await model.saveScreenshot() } }
                        .disabled(!model.ready || model.busy || model.sweeping)
                    Button("导出 Batch 1 报告") { Task { await model.exportReport() } }
                        .buttonStyle(.borderedProminent)
                        .disabled(!model.ready || model.busy || model.sweeping)
                    Button("导出 Batch 0 自检测试文件", action: model.exportBatch0)
                        .font(.caption).disabled(model.busy || model.sweeping)
                    Text("文件 App → 我的 iPhone → Halation65 M0 → M0Reports\n切换各档后分别压测、截图，最后导出；报告保留本次启动的路线历史。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding()
        }
        .task { await model.initialize() }
        .task {
            while !Task.isCancelled {
                await model.refreshTelemetry()
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }
}

private struct M0MetalPreview: UIViewRepresentable {
    let renderer: M0ProbeRenderer
    func makeUIView(context: Context) -> MetalView {
        let view = MetalView()
        renderer.attach(view.layer as! CAMetalLayer)
        return view
    }
    func updateUIView(_ uiView: MetalView, context: Context) {}
    final class MetalView: UIView {
        override class var layerClass: AnyClass { CAMetalLayer.self }
    }
}
