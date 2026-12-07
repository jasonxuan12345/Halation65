import SwiftUI
import UIKit

struct M4OneClickPanel: View {
    @ObservedObject var model: M0Batch1Model
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("只需点一次，其余自动完成").font(.headline)
            Text(model.m4QuickStatus).font(.body).fixedSize(horizontal: false, vertical: true)
            if model.m4QuickRunning {
                ProgressView(value: model.m4QuickProgress)
                Button("停止测试并保存已有资料") { model.cancelM4QuickValidation() }
                    .buttonStyle(.bordered).tint(.red)
            } else {
                Button { Task { await model.runM4BuildBValidation() } } label: {
                    Text("一键开始验证 · 自动设置并保存")
                        .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 12)
                }.buttonStyle(.borderedProminent).disabled(!model.ready || model.isRunningAction)
                if !model.ready { Text("正在准备相机，请等预览出现后再开始。首次权限提示请选择允许。").font(.footnote) }
                if model.m4QuickArchiveURL != nil {
                    Button("分享刚才的结果包") { model.m4QuickPresentShare = true }.buttonStyle(.bordered)
                }
            }
            Text(model.m4QuickSaveStatus).font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
        .padding().background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14))
        .sheet(isPresented: $model.m4QuickPresentShare) {
            if let url = model.m4QuickArchiveURL { M4ResultShareSheet(url: url) }
        }
    }
}

private struct M4ResultShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
