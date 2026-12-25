import Foundation

@MainActor
final class MockCameraTransport: CameraUITransport {
    let isDemo = true
    var onEvent: ((CameraUIEvent) -> Void)?
    private var pending: Task<Void, Never>?
    private var photoGeneration: UInt64 = 0

    func submit(_ command: CameraUICommand) {
        switch command {
        case .startRecording:
            pending?.cancel()
            pending = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(160)) } catch { return }
                self?.onEvent?(.recordingStarted(Date()))
            }
        case .stopRecording:
            pending?.cancel()
            pending = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(240)) } catch { return }
                self?.onEvent?(.recordingStopped(message: L10n.tr("演示结束 · 未生成视频")))
            }
        case .wake, .suppressDimming:
            onEvent?(.dimmed(false))
        case .capturePhoto(let generation):
            pending?.cancel()
            photoGeneration = generation
            pending = Task { [weak self] in
                do {
                    try await Task.sleep(for: .milliseconds(40))
                    self?.onEvent?(.photoShutterReleased(generation, holdForExportBacklog: false))
                    try await Task.sleep(for: .milliseconds(80))
                } catch { return }
                self?.onEvent?(.photoCaptured(generation, nil, message: L10n.tr("演示模式 · 已模拟拍照")))
            }
        default:
            break
        }
    }
}
