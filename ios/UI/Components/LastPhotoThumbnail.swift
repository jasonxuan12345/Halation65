import SwiftUI
import Photos
import AVKit
import os
#if canImport(UIKit)
import UIKit
import ImageIO
#endif

struct LastPhotoThumbnail: View {
    @Bindable var model: CameraUIModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if canImport(UIKit)
    @State private var libraryAsset: PHAsset?
    @State private var libraryThumbnail: UIImage?
    @State private var refreshTask: Task<Void, Never>?
    #endif

    private var canOpenPreview: Bool {
        #if canImport(UIKit)
        libraryAsset != nil || model.lastPhotoURL != nil
        #else
        model.lastPhotoURL != nil
        #endif
    }

    var body: some View {
        Button {
            if canOpenPreview { model.showingLastPhotoPreview = true }
        } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 6).fill(CameraUITheme.panel)
                RoundedRectangle(cornerRadius: 6).stroke(CameraUITheme.outline, lineWidth: 1)
                #if canImport(UIKit)
                if let libraryThumbnail {
                    Image(uiImage: libraryThumbnail)
                        .resizable().scaledToFill()
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                } else if let url = model.lastPhotoURL {
                    LastPhotoImage(url: url)
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                } else {
                    placeholderIcon
                }
                #else
                if let url = model.lastPhotoURL {
                    LastPhotoImage(url: url)
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                } else {
                    placeholderIcon
                }
                #endif
            }
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(canOpenPreview ? "最近照片，轻触预览" : "尚无照片")
        .accessibilityIdentifier("camera.lastPhoto")
        .fullScreenCover(isPresented: $model.showingLastPhotoPreview) {
            #if canImport(UIKit)
            if let asset = libraryAsset {
                LibraryAssetPreview(asset: asset) { model.showingLastPhotoPreview = false }
            } else if let url = model.lastPhotoURL {
                LastPhotoPreview(url: url) { model.showingLastPhotoPreview = false }
            }
            #else
            if let url = model.lastPhotoURL {
                LastPhotoPreview(url: url) { model.showingLastPhotoPreview = false }
            }
            #endif
        }
        .onChange(of: model.showingLastPhotoPreview) { _, showing in
            model.transport.submit(.setViewfinderActive(!showing && model.panel != .settings, pauseCaptureStream: true))
        }
        #if canImport(UIKit)
        .onAppear { refreshLibraryThumbnail() }
        .onChange(of: model.lastPhotoURL) { _, _ in refreshLibraryThumbnail() }
        .onChange(of: model.lastMovieURL) { _, _ in refreshLibraryThumbnail() }
        .onChange(of: model.phase) { _, _ in refreshLibraryThumbnail() }
        .onChange(of: model.isReady) { _, ready in if ready { refreshLibraryThumbnail() } }
        .onDisappear { refreshTask?.cancel(); refreshTask = nil }
        #endif
        .cameraControlRotation(model: model, reduceMotion: reduceMotion)
    }

    private var placeholderIcon: some View {
        Image(systemName: "photo.on.rectangle.angled")
            .font(.system(size: 18))
            .foregroundStyle(CameraUITheme.muted)
    }

    #if canImport(UIKit)
    private func refreshLibraryThumbnail() {
        guard !model.isDemo else { return }
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard status == .authorized || status == .limited else { return }
        refreshTask?.cancel()
        refreshTask = Task { await loadLatestLibraryAsset() }
    }

    @MainActor
    private func loadLatestLibraryAsset() async {
        let fetched = await Task.detached(priority: .utility) { () -> (PHAsset?, UIImage?) in
            let options = PHFetchOptions()
            options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
            options.fetchLimit = 1
            let collection = PHAsset.fetchAssets(with: options)
            guard let asset = collection.firstObject else { return (nil, nil) }
            let manager = PHImageManager.default()
            let thumb = await withCheckedContinuation { (continuation: CheckedContinuation<UIImage?, Never>) in
                let imageOptions = PHImageRequestOptions()
                imageOptions.deliveryMode = .highQualityFormat
                imageOptions.resizeMode = .fast
                imageOptions.isNetworkAccessAllowed = true
                let continuationLock = OSAllocatedUnfairLock<CheckedContinuation<UIImage?, Never>?>(
                    initialState: continuation
                )
                manager.requestImage(
                    for: asset,
                    targetSize: CGSize(width: 120, height: 120),
                    contentMode: .aspectFill,
                    options: imageOptions
                ) { image, _ in
                    let cont = continuationLock.withLock { state in
                        let taken = state
                        state = nil
                        return taken
                    }
                    cont?.resume(returning: image)
                }
            }
            return (asset, thumb)
        }.value
        guard !Task.isCancelled else { return }
        libraryAsset = fetched.0
        libraryThumbnail = fetched.1
    }
    #endif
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

#if canImport(UIKit)
private struct LibraryAssetPreview: View {
    var asset: PHAsset
    var dismiss: () -> Void
    @Environment(\.openURL) private var openURL
    @State private var player: AVPlayer?

    var body: some View {
        ZStack {
            CameraUITheme.surface.ignoresSafeArea()
            if asset.mediaType == .video {
                if let player {
                    VideoPlayer(player: player).ignoresSafeArea()
                } else {
                    ProgressView()
                }
            } else if let ui = libraryFullImage {
                Image(uiImage: ui).resizable().scaledToFit().padding()
            } else {
                ProgressView()
            }
            VStack {
                HStack {
                    Button {
                        openURL(URL(string: "photos-redirect://")!)
                    } label: {
                        Text("在照片中打开")
                            .font(.system(size: 15, weight: .medium))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                    }
                    .accessibilityLabel("在照片中打开")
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
        .task(id: asset.localIdentifier) {
            player?.pause()
            player = nil
            libraryFullImage = nil
            if asset.mediaType == .video {
                let av = await Self.loadVideoAsset(asset)
                if let av { player = AVPlayer(playerItem: AVPlayerItem(asset: av)) }
            } else {
                libraryFullImage = await Self.loadFullImage(asset)
            }
        }
        .onDisappear { player?.pause() }
    }

    @State private var libraryFullImage: UIImage?

    private static func loadFullImage(_ asset: PHAsset) async -> UIImage? {
        await withCheckedContinuation { continuation in
            let options = PHImageRequestOptions()
            options.deliveryMode = .highQualityFormat
            options.resizeMode = .fast
            options.isNetworkAccessAllowed = true
            let continuationLock = OSAllocatedUnfairLock<CheckedContinuation<UIImage?, Never>?>(
                initialState: continuation
            )
            PHImageManager.default().requestImage(
                for: asset,
                targetSize: CGSize(width: 2400, height: 2400),
                contentMode: .aspectFit,
                options: options
            ) { image, _ in
                let cont = continuationLock.withLock { state in
                    let taken = state
                    state = nil
                    return taken
                }
                cont?.resume(returning: image)
            }
        }
    }

    private static func loadVideoAsset(_ asset: PHAsset) async -> AVAsset? {
        await withCheckedContinuation { continuation in
            let options = PHVideoRequestOptions()
            options.isNetworkAccessAllowed = true
            let continuationLock = OSAllocatedUnfairLock<CheckedContinuation<AVAsset?, Never>?>(
                initialState: continuation
            )
            PHImageManager.default().requestAVAsset(forVideo: asset, options: options) { av, _, _ in
                let cont = continuationLock.withLock { state in
                    let taken = state
                    state = nil
                    return taken
                }
                cont?.resume(returning: av)
            }
        }
    }
}
#endif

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