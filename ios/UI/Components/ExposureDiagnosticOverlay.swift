import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

struct ExposureDiagnosticOverlay: View {
    var model: CameraUIModel

    var body: some View {
        if let progress = model.exposureDiagnosticProgress {
            VStack(spacing: 12) {
                Text("曝光诊断 \(progress.stepIndex)/\(progress.totalSteps)")
                    .font(.system(size: 15, weight: .semibold))
                Text(progress.title)
                    .font(.system(size: 14, weight: .medium))
                ProgressView(value: progress.progress)
                Text(progress.detail)
                    .font(.system(size: 12))
                    .foregroundStyle(CameraUITheme.muted)
                    .multilineTextAlignment(.center)
                Text("请保持手机静止 · 约剩 \(progress.estimatedRemainingSeconds) 秒")
                    .font(.system(size: 12, weight: .medium))
                Button(L10n.tr("取消")) { model.cancelExposureDiagnostic() }
                    .buttonStyle(.bordered)
            }
            .padding(20)
            .frame(maxWidth: 320)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .padding()
            .accessibilityIdentifier("exposureDiagnostic.progress")
        }
    }
}

#if canImport(UIKit)
struct ExposureDiagnosticShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
#endif