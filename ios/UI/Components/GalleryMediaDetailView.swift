import SwiftUI
import Photos
import AVKit
import AVFoundation
import os
#if canImport(UIKit)
import UIKit
#endif

struct GalleryMediaDetailView: View {
    let item: GalleryMediaItem
    var model: CameraUIModel
    var initialThumbnail: UIImage?
    var onDeleted: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var chromeVisible = true
    @State private var photoImage: UIImage?
    @State private var player: AVPlayer?
    @State private var coverVisible = true
    @State private var viewVisible = false
    @State private var releaseGeneration = 0
    @State private var confirmDelete = false
    @State private var shareItems: GalleryShareItems?
    @State private var loadTask: Task<Void, Never>?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            mediaContent
        }
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { chromeVisible.toggle() })
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(chromeVisible ? .visible : .hidden, for: .navigationBar)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await prepareShare() }
                } label: {
                    Image(systemName: "square.and.arrow.up")
                }
                .accessibilityLabel(L10n.tr("分享"))
            }
            if canDelete {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .destructive) {
                        confirmDelete = true
                    } label: {
                        Image(systemName: "trash")
                    }
                    .accessibilityLabel(L10n.tr("删除"))
                }
            }
        }
        .confirmationDialog(L10n.tr("删除"), isPresented: $confirmDelete, titleVisibility: .visible) {
            Button(L10n.tr("删除"), role: .destructive) {
                Task { await deleteItem() }
            }
        }
        .sheet(item: $shareItems) { payload in
            GalleryActivityShareSheet(items: payload.items)
        }
        .onAppear {
            viewVisible = true
            releaseGeneration += 1
            seedPlaceholder()
            if item.isVideo {
                if let player {
                    player.play()
                } else {
                    loadTask?.cancel()
                    loadTask = Task { await prepareVideo() }
                }
            }
        }
        .task(id: item.id) {
            seedPlaceholder()
            if item.isVideo { return }
            await loadFullPhoto()
        }
        .onDisappear {
            viewVisible = false
            player?.pause()
            loadTask?.cancel()
            let generation = releaseGeneration
            Task { @MainActor in
                await Task.yield()
                guard !viewVisible, generation == releaseGeneration else { return }
                releasePlayer()
            }
        }
    }

    @ViewBuilder
    private var mediaContent: some View {
        if item.isVideo {
            ZStack {
                if let player {
                    VideoPlayer(player: player)
                        .ignoresSafeArea()
                }
                if coverVisible, let cover = photoImage ?? resolvedPlaceholder {
                    Image(uiImage: cover)
                        .resizable()
                        .scaledToFit()
                        .ignoresSafeArea()
                }
            }
        } else if let photoImage {
            Image(uiImage: photoImage)
                .resizable()
                .scaledToFit()
                .ignoresSafeArea()
        } else if let placeholder = resolvedPlaceholder {
            Image(uiImage: placeholder)
                .resizable()
                .scaledToFit()
                .ignoresSafeArea()
        }
    }

    private var resolvedPlaceholder: UIImage? {
        initialThumbnail ?? GalleryThumbnailCache.image(for: item.id)
    }

    private var canDelete: Bool {
        #if canImport(UIKit)
        item.asset != nil
        #else
        false
        #endif
    }

    private func seedPlaceholder() {
        if photoImage == nil {
            photoImage = resolvedPlaceholder
        }
    }

    @MainActor
    private func loadFullPhoto() async {
        seedPlaceholder()
        let loaded = await Self.loadFullImage(for: item)
        guard !Task.isCancelled, let loaded else { return }
        if photoImage == nil {
            photoImage = loaded
        } else {
            withAnimation(CameraUITheme.crossfadeAnimation) {
                photoImage = loaded
            }
        }
    }

    @MainActor
    private func prepareVideo() async {
        seedPlaceholder()
        coverVisible = true
        guard let created = await Self.makePlayer(for: item) else { return }
        guard !Task.isCancelled, viewVisible else { return }
        player = created
        await Self.waitUntilReadyToDisplay(created)
        guard !Task.isCancelled, viewVisible else { return }
        created.play()
        withAnimation(CameraUITheme.crossfadeAnimation) {
            coverVisible = false
        }
    }

    @MainActor
    private func releasePlayer() {
        player?.pause()
        player = nil
        coverVisible = true
    }

    @MainActor
    private func prepareShare() async {
        if let url = item.fileURL {
            shareItems = GalleryShareItems(items: [url])
            return
        }
        #if canImport(UIKit)
        if let asset = item.asset {
            if asset.mediaType == .video, let url = await Self.videoFileURL(for: asset) {
                shareItems = GalleryShareItems(items: [url])
                return
            }
            if let image = photoImage ?? (await Self.loadFullImage(for: item)) {
                shareItems = GalleryShareItems(items: [image])
                return
            }
        }
        #endif
        model.errorMessage = L10n.tr("无法完成操作")
    }

    @MainActor
    private func deleteItem() async {
        #if canImport(UIKit)
        guard let asset = item.asset else { return }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.deleteAssets([asset] as NSArray)
            }
            onDeleted?()
            dismiss()
        } catch {
            model.errorMessage = error.localizedDescription
        }
        #endif
    }

    #if canImport(UIKit)
    @MainActor
    private static func loadFullImage(for item: GalleryMediaItem) async -> UIImage? {
        if let url = item.fileURL, !item.isVideo {
            return await Task.detached {
                UIImage(contentsOfFile: url.path)
            }.value
        }
        guard let asset = item.asset, asset.mediaType != .video else { return nil }
        return await withCheckedContinuation { continuation in
            let options = PHImageRequestOptions()
            options.deliveryMode = .highQualityFormat
            options.resizeMode = .fast
            options.isNetworkAccessAllowed = true
            let lock = OSAllocatedUnfairLock<CheckedContinuation<UIImage?, Never>?>(initialState: continuation)
            PHImageManager.default().requestImage(
                for: asset,
                targetSize: CGSize(width: 2400, height: 2400),
                contentMode: .aspectFit,
                options: options
            ) { image, _ in
                let cont = lock.withLock { state in
                    let taken = state
                    state = nil
                    return taken
                }
                cont?.resume(returning: image)
            }
        }
    }

    @MainActor
    private static func makePlayer(for item: GalleryMediaItem) async -> AVPlayer? {
        if let url = item.fileURL {
            return AVPlayer(url: url)
        }
        guard let asset = item.asset else { return nil }
        guard let av = await loadVideoAsset(asset) else { return nil }
        return AVPlayer(playerItem: AVPlayerItem(asset: av))
    }

    @MainActor
    private static func waitUntilReadyToDisplay(_ player: AVPlayer) async {
        guard let current = player.currentItem else { return }
        while current.status == .unknown {
            if Task.isCancelled { return }
            do {
                try await Task.sleep(for: .milliseconds(30))
            } catch {
                return
            }
        }
    }

    private static func loadVideoAsset(_ asset: PHAsset) async -> AVAsset? {
        await withCheckedContinuation { continuation in
            let options = PHVideoRequestOptions()
            options.isNetworkAccessAllowed = true
            let lock = OSAllocatedUnfairLock<CheckedContinuation<AVAsset?, Never>?>(initialState: continuation)
            PHImageManager.default().requestAVAsset(forVideo: asset, options: options) { av, _, _ in
                let cont = lock.withLock { state in
                    let taken = state
                    state = nil
                    return taken
                }
                cont?.resume(returning: av)
            }
        }
    }

    private static func videoFileURL(for asset: PHAsset) async -> URL? {
        guard let av = await loadVideoAsset(asset) as? AVURLAsset else { return nil }
        return av.url
    }
    #endif
}

private struct GalleryShareItems: Identifiable {
    let id = UUID()
    let items: [Any]
}

#if canImport(UIKit)
private struct GalleryActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
#endif
