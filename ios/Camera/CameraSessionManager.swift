import AVFoundation

// Session mutations are confined to queue; frame callbacks run only on frames.
// Callback closures are installed once before the first session start.
final class CameraSessionManager: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    enum SetupError: LocalizedError {
        case unavailableSelection, connectionRejected, pixelFormatRejected
        var errorDescription: String? {
            switch self {
            case .unavailableSelection: "所选物理镜头 / 4K 帧率 / 底片档不可用。"
            case .connectionRejected: "无法连接相机输入或视频输出。"
            case .pixelFormatRejected: "当前格式不支持要求的 x420 / 420v 输出。"
            }
        }
    }
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "com.halation65.camera.session")
    private let frames = DispatchQueue(label: "com.halation65.camera.frames", qos: .userInteractive)
    private let output = AVCaptureVideoDataOutput()
    private let audioOutput = AVCaptureAudioDataOutput()
    // Assigned once before capture; delegate ownership stays in the harness.
    var onFrame: ((CMSampleBuffer) -> Void)?
    var onDrop: ((CMSampleBuffer) -> Void)?
    var onAudio: ((CMSampleBuffer) -> Void)?

    func probe() async -> CapabilityReport {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: CapabilityProbe.run()) }
        }
    }

    func start(selection: CaptureSelection, audioEnabled: Bool = false) async throws -> [String: String] {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    let result = try self.configure(selection, audioEnabled: audioEnabled)
                    if !self.session.isRunning { self.session.startRunning() }
                    let stabilization = self.output.connection(with: .video)?.activeVideoStabilizationMode.rawValue
                    continuation.resume(returning: result.merging([
                        "activeStabilizationMode": stabilization.map(String.init) ?? "unavailable"
                    ]) { _, new in new })
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    func stop() async {
        await withCheckedContinuation { continuation in
            queue.async {
                if self.session.isRunning { self.session.stopRunning() }
                self.frames.sync {}
                continuation.resume()
            }
        }
    }

    private func configure(_ selection: CaptureSelection, audioEnabled: Bool) throws -> [String: String] {
        guard let device = CapabilityProbe.physicalDevices.first(where: { $0.uniqueID == selection.deviceID }),
              device.formats.indices.contains(selection.formatIndex) else { throw SetupError.unavailableSelection }
        let format = device.formats[selection.formatIndex]
        guard format.supportedColorSpaces.contains(selection.tier.colorSpace) else {
            throw SetupError.unavailableSelection
        }
        let input = try AVCaptureDeviceInput(device: device)
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.inputs.forEach { session.removeInput($0) }
        session.outputs.forEach { session.removeOutput($0) }
        session.automaticallyConfiguresCaptureDeviceForWideColor = false
        guard session.canAddInput(input) else { throw SetupError.connectionRejected }
        session.addInput(input)
        guard session.canAddOutput(output) else { throw SetupError.connectionRejected }
        session.addOutput(output)
        session.sessionPreset = .inputPriority
        if audioEnabled {
            guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
                  let microphone = AVCaptureDevice.default(for: .audio) else { throw SetupError.connectionRejected }
            let audioInput = try AVCaptureDeviceInput(device: microphone)
            guard session.canAddInput(audioInput), session.canAddOutput(audioOutput) else { throw SetupError.connectionRejected }
            session.addInput(audioInput)
            session.addOutput(audioOutput)
            audioOutput.setSampleBufferDelegate(self, queue: frames)
        }
        try device.lockForConfiguration()
        device.activeFormat = format
        device.activeColorSpace = selection.tier.colorSpace
        device.activeVideoMinFrameDuration = CMTime(value: 1, timescale: Int32(selection.fps))
        device.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: Int32(selection.fps))
        device.unlockForConfiguration()
        guard output.availableVideoPixelFormatTypes.contains(selection.tier.pixelFormat) else {
            throw SetupError.pixelFormatRejected
        }
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: selection.tier.pixelFormat,
                                kCVPixelBufferMetalCompatibilityKey as String: true]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: frames)
        if let connection = output.connection(with: .video), connection.isVideoStabilizationSupported,
           format.isVideoStabilizationModeSupported(.standard) {
            connection.preferredVideoStabilizationMode = .standard
        }
        return ["deviceID": device.uniqueID, "formatIndex": String(selection.formatIndex),
                "tier": selection.tier.rawValue, "fps": String(selection.fps),
                "pixelFormat": fourCC(selection.tier.pixelFormat),
                "activeColorSpace": String(describing: device.activeColorSpace),
                "audioEnabled": String(audioEnabled),
                "clock": "audio/video from same AVCaptureSession; original capture PTS"]
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        if output === audioOutput { onAudio?(sampleBuffer) } else { onFrame?(sampleBuffer) }
    }
    func captureOutput(_ output: AVCaptureOutput, didDrop sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) { onDrop?(sampleBuffer) }
}
