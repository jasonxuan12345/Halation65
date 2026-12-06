import UIKit

enum M2ProfileStage: String, CaseIterable, Encodable {
    case pass0, pass1, pass2, full
}

struct M2ProfileMeasurement: Encodable {
    let stage: M2ProfileStage
    let commandMS: TimingDistribution
    let milliseconds: [Double]
    let framesAtOrAbove5MS: Int

    init(stage: M2ProfileStage, milliseconds: [Double]) {
        self.stage = stage
        self.milliseconds = milliseconds
        commandMS = TimingDistribution(milliseconds)
        framesAtOrAbove5MS = milliseconds.filter { $0 >= 5 }.count
    }
}

private struct M2GPUProfileReport: Encodable {
    let schemaVersion = 1
    let timestamp = Date()
    let scope = "One captured UHD frame replayed offscreen with production PSOs and the active LUT. Default full optical controls, mock master surfaces, recording transfer for 10-bit, 1080x1920 SDR target. Serialized commands, no display or HEVC. Isolated times include command overhead and are not additive. No live 4K60 certification."
    let deviceModel = hardwareModel()
    let gitCommit: String
    let tier: CaptureTier
    let sourceFPS: Int
    let thermalStart: String
    let thermalEnd: String
    let status: String
    let measurements: [M2ProfileMeasurement]
    let error: String?
}

extension M0Batch1Model {
    func runM2GPUProfile() async {
        guard ready, !isRunningAction, let renderer, let selection else { return }
        let name = "m2_gpu_profile.json"
        let thermalStart = thermalStateString(ProcessInfo.processInfo.thermalState)
        func save(_ state: String, measurements: [M2ProfileMeasurement] = [], error: String? = nil) throws {
            let report = M2GPUProfileReport(gitCommit: gitCommit, tier: selection.tier, sourceFPS: selection.fps,
                thermalStart: thermalStart, thermalEnd: thermalStateString(ProcessInfo.processInfo.thermalState),
                status: state, measurements: measurements, error: error)
            _ = try M0ReportStore.write(report, name: name)
        }

        busy = true
        let oldAutoSleep = autoSleep
        let oldIdleTimer = IdleTimerCoordinator.validationIdleDisabled
        autoSleep = false
        IdleTimerCoordinator.validationIdleDisabled = true
        defer {
            IdleTimerCoordinator.validationIdleDisabled = oldIdleTimer
            if !batch3InBackground && sleepStage == "awake" { autoSleep = oldAutoSleep }
            lastActivity = Date()
            lastActivityUptime = ProcessInfo.processInfo.systemUptime
            busy = false
        }

        var paused = false
        do {
            try save("RUNNING")
            status = "GPU 耗时测试正在取帧"
            guard await renderer.captureProfileFrame(), !batch3InBackground else {
                throw profileFailure("未取得相机帧，请保持 App 在前台")
            }
            paused = true
            ready = false
            status = "正在测量 Pass 0、1、2 和完整链路"
            await renderer.setSleeping(true)
            await camera.stop()
            await renderer.drain()
            guard !batch3InBackground else { throw profileFailure("测试已中断") }
            let results = try await renderer.profileGPU()
            guard !batch3InBackground, sleepStage == "awake" else { throw profileFailure("测试已中断") }
            try save("COMPLETED", measurements: results)
            let full = results.last?.commandMS.p95 ?? 0
            status = "GPU 耗时测试完成。完整链路 P95 \(String(format: "%.2f", full)) ms，已保存 \(name)"
        } catch {
            await renderer.discardProfileFrame()
            status = "GPU 耗时测试失败，\(error.localizedDescription)"
            do { try save("FAILED", error: error.localizedDescription) }
            catch { status += "。报告保存失败，\(error.localizedDescription)" }
        }
        if paused, !batch3InBackground, sleepStage == "awake" {
            do {
                _ = try await camera.start(selection: selection)
                if batch3InBackground || sleepStage != "awake" { await camera.stop() }
                else {
                    await renderer.setSleeping(false)
                    ready = !batch3InBackground && sleepStage == "awake"
                }
            } catch {
                status += "。相机恢复失败，\(error.localizedDescription)"
            }
        }
    }

    private func profileFailure(_ message: String) -> NSError {
        NSError(domain: "M2.GPUProfile", code: 2, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
