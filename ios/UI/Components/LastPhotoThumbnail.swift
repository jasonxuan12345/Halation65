import SwiftUI
#if canImport(UIKit)
import UIKit
import ImageIO
#endif

struct LastPhotoThumbnail: View {
    @Bindable var model: CameraUIModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button {
            if model.lastPhotoURL != nil { model.showingLastPhotoPreview = true }
        } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 6).fill(CameraUITheme.panel)
                RoundedRectangle(cornerRadius: 6).stroke(CameraUITheme.outline, lineWidth: 1)
                if let url = model.lastPhotoURL {
                    LastPhotoImage(url: url)
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                } else {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.system(size: 18))
                        .foregroundStyle(CameraUITheme.muted)
                }
            }
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(model.lastPhotoURL == nil ? "尚无照片" : "最近照片，轻触预览")
        .accessibilityIdentifier("camera.lastPhoto")
        .fullScreenCover(isPresented: $model.showingLastPhotoPreview) {
            if let url = model.lastPhotoURL {
                LastPhotoPreview(url: url) { model.showingLastPhotoPreview = false }
            }
        }
        .onChange(of: model.showingLastPhotoPreview) { _, showing in
            model.transport.submit(.setViewfinderActive(!showing && model.panel != .settings, pauseCaptureStream: true))
        }
        .cameraControlRotation(model: model, reduceMotion: reduceMotion)
    }
}

private struct LastPhotoImage: View {
    var url: URL
    @State private var image: Image?
    var body: some View {
        Group {
            if let image { image.resizable().scaledToFill() }
            else { CameraUITheme.subtle }
        }
        .task(id: url) { image = await Self.load(url) }
    }
    @MainActor
    static func load(_ url: URL) async -> Image? {
        #if canImport(UIKit)
        return await Task.detached {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceThumbnailMaxPixelSize: 120,
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true
                  ] as CFDictionary) else { return nil as Image? }
            return Image(uiImage: UIImage(cgImage: cg))
        }.value
        #else
        return nil
        #endif
    }
}

private struct LastPhotoPreview: View {
    var url: URL
    var dismiss: () -> Void
    var body: some View {
        ZStack {
            CameraUITheme.surface.ignoresSafeArea()
            #if canImport(UIKit)
            if let ui = UIImage(contentsOfFile: url.path) {
                Image(uiImage: ui).resizable().scaledToFit().padding()
            }
            #endif
            VStack {
                HStack {
                    Spacer()
                    Button(action: dismiss) {
                        Image(systemName: "xmark").font(.system(size: 16, weight: .semibold))
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("关闭预览")
                }
                .padding()
                Spacer()
            }
        }
        .onTapGesture(perform: dismiss)
    }
}

private extension View {
    func cameraControlRotation(model: CameraUIModel, reduceMotion: Bool) -> some View {
        rotationEffect(.degrees(model.controlRotationDegrees))
            .animation(reduceMotion ? nil : .spring(response: 0.30, dampingFraction: 0.82), value: model.deviceOrientation)
    }
}