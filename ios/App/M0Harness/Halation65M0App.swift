import AVFoundation
import Metal
import SwiftUI

@main
struct Halation65M0App: App {
    var body: some Scene {
        WindowGroup {
            M0SmokeView()
        }
    }
}

private struct M0SmokeView: View {
    @State private var camera = CameraSessionManager()
    @State private var previewReady = false
    @State private var cameraError: String?
    @State private var exportStatus: String?

    private let deviceName = UIDevice.current.name
    private let deviceModel = hardwareModel()
    private let iOSVersion = UIDevice.current.systemVersion
    private let gitCommit = Bundle.main.object(forInfoDictionaryKey: "GitCommitHash") as! String

    var body: some View {
        VStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("\(deviceModel) · iOS \(iOSVersion)")
                    .font(.headline)
                Text("Git \(gitCommit)")
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            ZStack {
                Color.black
                CameraPreview(session: camera.session, ready: previewReady)
                    .opacity(previewReady ? 1 : 0)
                if let cameraError {
                    Text(cameraError)
                        .foregroundStyle(.white)
                        .padding()
                } else if !previewReady {
                    ProgressView().tint(.white)
                }
            }
            .clipped()

            Button("导出自检测试文件", action: exportReport)
                .buttonStyle(.borderedProminent)
            if let exportStatus {
                Text(exportStatus).font(.footnote)
            }
        }
        .padding()
        .task {
            guard await AVCaptureDevice.requestAccess(for: .video) else {
                cameraError = "请在系统设置中允许 Halation65 M0 使用相机。"
                return
            }
            do {
                try await camera.start()
                previewReady = true
            } catch {
                cameraError = error.localizedDescription
            }
        }
    }

    private func exportReport() {
        guard let gpu = MTLCreateSystemDefaultDevice() else {
            exportStatus = "找不到 Metal 设备。"
            return
        }
        let report = M0SmokeReport(
            deviceName: deviceName,
            deviceModel: deviceModel,
            iOSVersion: iOSVersion,
            gitCommit: gitCommit,
            metalDeviceName: gpu.name,
            gpuFamily: appleGPUFamily(gpu),
            colorCoreBakeOK: M0CheckColorCoreBake()
        )
        do {
            try report.write()
            exportStatus = "已保存到 M0Reports/m0_batch0_smoke.json"
        } catch {
            exportStatus = "导出失败：\(error.localizedDescription)"
        }
    }
}

private struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    let ready: Bool

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        let layer = view.layer as! AVCaptureVideoPreviewLayer
        layer.videoGravity = .resizeAspectFill
        layer.session = session
        return view
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {
        guard ready else { return }
        let layer = uiView.layer as! AVCaptureVideoPreviewLayer
        if let connection = layer.connection, connection.isVideoRotationAngleSupported(90) {
            connection.videoRotationAngle = 90
        }
    }

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    }
}

private struct M0SmokeReport: Encodable {
    let deviceName: String
    let deviceModel: String
    let iOSVersion: String
    let gitCommit: String
    let metalDeviceName: String
    let gpuFamily: String
    let colorCoreBakeOK: Bool

    func write() throws {
        let directory = URL.documentsDirectory.appendingPathComponent("M0Reports", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let file = directory.appendingPathComponent("m0_batch0_smoke.json")
        try encoder.encode(self).write(to: file, options: .atomic)
    }
}

private func hardwareModel() -> String {
    var system = utsname()
    uname(&system)
    return withUnsafeBytes(of: &system.machine) { bytes in
        String(decoding: bytes.prefix(while: { $0 != 0 }), as: UTF8.self)
    }
}

private func appleGPUFamily(_ gpu: MTLDevice) -> String {
    if #available(iOS 26.0, *), gpu.supportsFamily(.apple10) { return "Apple10" }
    let families: [(MTLGPUFamily, String)] = [
        (.apple9, "Apple9"), (.apple8, "Apple8"), (.apple7, "Apple7"),
        (.apple6, "Apple6"), (.apple5, "Apple5"), (.apple4, "Apple4"),
        (.apple3, "Apple3"), (.apple2, "Apple2"), (.apple1, "Apple1")
    ]
    return families.first { gpu.supportsFamily($0.0) }?.1 ?? "Unknown"
}
