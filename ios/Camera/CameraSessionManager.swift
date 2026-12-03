import AVFoundation

final class CameraSessionManager {
    enum SetupError: LocalizedError {
        case rearWideCameraUnavailable
        case inputRejected

        var errorDescription: String? {
            switch self {
            case .rearWideCameraUnavailable: "找不到后置广角相机。"
            case .inputRejected: "无法连接后置广角相机。"
            }
        }
    }

    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "com.halation65.camera.session")

    func start() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                do {
                    try self.configureAndStart()
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func configureAndStart() throws {
        if session.inputs.isEmpty {
            guard let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else {
                throw SetupError.rearWideCameraUnavailable
            }
            let input = try AVCaptureDeviceInput(device: camera)
            guard session.canAddInput(input) else { throw SetupError.inputRejected }
            session.addInput(input)
        }
        if !session.isRunning { session.startRunning() }
    }
}
