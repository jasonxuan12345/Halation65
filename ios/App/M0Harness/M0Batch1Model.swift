import AVFoundation
import SwiftUI

@MainActor
final class M0Batch1Model: ObservableObject {
    @Published var capability: CapabilityReport?
    @Published var lensID = ""
    @Published var fps = 30
    @Published var tier: CaptureTier = .s
    @Published var forceTierBMock = false
    @Published var stripes = false
    @Published var strength: Float = 0
    @Published var busy = false
    @Published var sweeping = false
    @Published var ready = false
    @Published var status = "正在准备硬件探测…"
    @Published var telemetry = RenderTelemetry()
    @Published var lastStress: StressTelemetry?
    @Published var renderer: M0ProbeRenderer?
    let camera = CameraSessionManager()
    let gitCommit = Bundle.main.object(forInfoDictionaryKey: "GitCommitHash") as! String
    private var worker: M0LutStressRunner?
    private var selection: CaptureSelection?
    private var configuration: [String: String] = [:]
    private var history: [RouteEvidence] = []
    private var stressRuns: [StressTelemetry] = []
    private var screenshots: [ScreenshotEvidence] = []
    private var initialized = false

    var selectedLens: LensCapability? { capability?.lenses.first { $0.id == lensID } }
    var candidate: CaptureSelection? {
        selectedLens.flatMap { DeviceTierPolicy.select(lens: $0, fps: fps, requested: tier,
                                                       forceTierBMock: forceTierBMock) }
    }
    var controlsMatchCapture: Bool { selection == candidate && ready }

    func initialize() async {
        guard !initialized else { return }
        initialized = true
        busy = true
        defer { busy = false }
        guard await AVCaptureDevice.requestAccess(for: .video) else {
            status = "请在系统设置中允许 Halation65 M0 使用相机。"; return
        }
        do {
            let renderer = try M0ProbeRenderer()
            self.renderer = renderer
            worker = M0LutStressRunner(ring: renderer.ring)
            camera.onFrame = { [weak renderer] in renderer?.receive($0) }
            camera.onDrop = { [weak renderer] in renderer?.dropped($0) }
            status = "正在逐物理镜头探测 4K24/30/60、色彩与硬编能力…"
            let report = await camera.probe()
            capability = report
            guard let lens = report.lenses.first(where: {
                $0.position == "back" && $0.type == AVCaptureDevice.DeviceType.builtInWideAngleCamera.rawValue
            }) ?? report.lenses.first,
            let initial = DeviceTierPolicy.select(lens: lens, fps: fps) else {
                status = "未探测到可用的物理镜头 4K30 路由。"; return
            }
            lensID = lens.id
            tier = initial.tier
            try await apply(initial)
        } catch { status = error.localizedDescription }
    }

    func applyControls() async {
        guard let candidate, !busy, !sweeping else { return }
        busy = true
        defer { busy = false }
        do { try await apply(candidate) } catch { status = error.localizedDescription }
    }

    private func apply(_ next: CaptureSelection) async throws {
        guard let renderer, let worker else { return }
        ready = false
        await camera.stop()
        await renderer.drain()
        if let selection {
            history.append(RouteEvidence(selection: selection, configuration: configuration,
                render: await renderer.snapshot(), stressRuns: stressRuns))
        }
        stressRuns = []
        lastStress = nil
        let result = await worker.bake(tier: next.tier, strength: strength)
        guard result.published else {
            throw NSError(domain: "Halation65.LUT", code: result.status,
                userInfo: [NSLocalizedDescriptionKey: "初始 LUT 烘焙或槽位发布失败"])
        }
        await renderer.configure(tier: next.tier, stripes: stripes)
        configuration = try await camera.start(selection: next)
        selection = next
        ready = true
        status = "正在采集：\(next.tier.rawValue) · 4K\(next.fps)"
    }

    func updateStrength() async {
        guard ready, !sweeping, !busy, let selection, let worker else { return }
        let result = await worker.bake(tier: selection.tier, strength: strength)
        if result.status != 0 { status = "LUT 烘焙失败：\(result.status)" }
    }

    func sweep() async {
        guard ready, !sweeping, !busy, let selection, let worker, let renderer else { return }
        sweeping = true
        status = "正在运行 10 秒 / 60Hz LUT 自动扫频…"
        let baseline = await renderer.snapshot()
        var result = await worker.sweep(tier: selection.tier)
        await renderer.drain()
        result.renderBaseline = baseline
        result.renderEnd = await renderer.snapshot()
        stressRuns.append(result)
        lastStress = result
        sweeping = false
        status = "压测完成：\(result.published) 次发布，P95 \(String(format: "%.3f", result.bakeMS.p95)) ms"
        await updateStrength()
    }

    func refreshTelemetry() async {
        if let renderer { telemetry = await renderer.snapshot() }
    }

    func saveScreenshot() async {
        guard ready, let renderer, let selection else { return }
        stripes = true
        busy = true
        defer { busy = false }
        do {
            let url = try await renderer.saveStripes()
            screenshots.append(ScreenshotEvidence(filename: url.lastPathComponent, selection: selection,
                sampling: "nearest native luma texel; no linear interpolation; fract(Y_full*64); 1080x1920 PNG",
                timestamp: Date()))
            status = "已保存 \(url.lastPathComponent)"
        } catch { status = error.localizedDescription }
    }

    func exportReport() async {
        guard let renderer, let capability, let selection else { return }
        let current = RouteEvidence(selection: selection, configuration: configuration,
            render: await renderer.snapshot(), stressRuns: stressRuns)
        let screen = (UIApplication.shared.connectedScenes.first { $0.activationState == .foregroundActive }
            as? UIWindowScene)?.screen
        let report = M0Batch1Report(deviceModel: hardwareModel(), iOSVersion: UIDevice.current.systemVersion,
            gitCommit: gitCommit, metalDevice: renderer.device.name,
            gpuFamily: appleGPUFamily(renderer.device), capability: capability,
            routes: Dictionary(uniqueKeysWithValues: capability.lenses.map { ($0.id, $0.supportedRoutes) }),
            edr: ["potentialHeadroom": Double(screen?.potentialEDRHeadroom ?? 1),
                  "currentHeadroom": Double(screen?.currentEDRHeadroom ?? 1)],
            current: current, history: history, screenshots: screenshots)
        do {
            let url = try M0ReportStore.write(report, name: "m0_batch1_report.json")
            status = "已保存 M0Reports/\(url.lastPathComponent)"
        } catch { status = "导出失败：\(error.localizedDescription)" }
    }

    func exportBatch0() {
        guard let renderer else { return }
        let report = M0SmokeReport(deviceName: UIDevice.current.name, deviceModel: hardwareModel(),
            iOSVersion: UIDevice.current.systemVersion, gitCommit: gitCommit,
            metalDeviceName: renderer.device.name, gpuFamily: appleGPUFamily(renderer.device),
            colorCoreBakeOK: M0CheckColorCoreBake())
        do {
            _ = try M0ReportStore.write(report, name: "m0_batch0_smoke.json")
            status = "已保存 m0_batch0_smoke.json"
        } catch { status = error.localizedDescription }
    }
}
