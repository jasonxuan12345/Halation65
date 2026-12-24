import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

struct CameraIconPickerSheet: View {
    let entry: LUTEntry
    let currentIconID: String?
    let onSelect: (String) -> Void
    let onResetAuto: () -> Void

    @Environment(\.dismiss) private var dismiss

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 4)

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 14) {
                    ForEach(CameraIconCatalog.all) { option in
                        Button {
                            onSelect(option.id)
                            dismiss()
                        } label: {
                            VStack(spacing: 6) {
                                iconThumbnail(for: option)
                                    .overlay {
                                        if option.id == currentIconID {
                                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                .stroke(CameraUITheme.record, lineWidth: 2)
                                        }
                                    }
                                Text(option.displayName)
                                    .font(.system(size: 10))
                                    .foregroundStyle(CameraUITheme.muted)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.center)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(16)
            }
            .background(CameraUITheme.surface)
            .navigationTitle(L10n.tr("更换相机图标"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.tr("取消")) { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button(L10n.tr("自动匹配")) {
                        onResetAuto()
                        dismiss()
                    }
                }
            }
        }
        .tint(CameraUITheme.accent)
        .preferredColorScheme(.dark)
    }

    @ViewBuilder
    private func iconThumbnail(for option: CameraIconOption) -> some View {
#if canImport(UIKit)
        if let image = cameraIconImage(named: option.assetName) {
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .frame(width: 56, height: 48)
        } else {
            placeholderIcon
        }
#else
        placeholderIcon
#endif
    }

    private var placeholderIcon: some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(CameraUITheme.panel)
            .frame(width: 56, height: 48)
            .overlay {
                Image(systemName: "camera")
                    .foregroundStyle(CameraUITheme.muted)
            }
    }

#if canImport(UIKit)
    private func cameraIconImage(named name: String) -> UIImage? {
        if let asset = UIImage(named: name) { return asset }
        for subdirectory in [nil as String?, "LUTIcons", "Resources/LUTIcons"] {
            if let url = Bundle.main.url(forResource: name, withExtension: "png", subdirectory: subdirectory),
               let data = try? Data(contentsOf: url),
               let image = UIImage(data: data) {
                return image
            }
        }
        return nil
    }
#endif
}