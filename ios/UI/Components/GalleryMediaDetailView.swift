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
    @State private var playbackFailed = false
    @State private var playbackErrorMessage = ""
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
                    #if canImport(UIKit)
                    GalleryAVPlayerContainer(
                        player: player,
                        onReadyForDisplay: handleVideoReadyForDisplay,
                        onFailed: handleVideoPlaybackFailed
                    )
                    .ignoresSafeArea()
                    #endif
                }
                if coverVisible, let cover = photoImage ?? resolvedPlaceholder {
                    Image(uiImage: cover)
                        .resizable()
                        .scaledToFit()
                        .ignoresSafeArea()
                }
                if playbackFailed {
                    Text(playbackErrorMessage)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 12)
                        .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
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
        playbackFailed = false
        playbackErrorMessage = ""
        guard let created = await Self.makePlayer(for: item) else {
            handleVideoPlaybackFailed(L10n.tr("无法播放视频"))
            return
        }
        guard !Task.isCancelled, viewVisible else { return }
        player = created
        created.play()
    }

    @MainActor
    private func handleVideoReadyForDisplay() {
        guard !playbackFailed, player?.currentItem?.status != .failed else { return }
        withAnimation(CameraUITheme.crossfadeAnimation) {
            coverVisible = false
        }
    }

    @MainActor
    private func handleVideoPlaybackFailed(_ message: String) {
        playbackFailed = true
        playbackErrorMessage = message
        coverVisible = true
        player?.pause()
    }

    @MainActor
    private func releasePlayer() {
        player?.pause()
        player = nil
        coverVisible = true
        playbackFailed = false
        playbackErrorMessage = ""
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
            var shareImage = photoImage
            if shareImage == nil { shareImage = await Self.loadFullImage(for: item) }
            if let image = shareImage {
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

private struct GalleryAVPlayerContainer: UIViewControllerRepresentable {
    let player: AVPlayer
    var onReadyForDisplay: () -> Void
    var onFailed: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onReadyForDisplay: onReadyForDisplay, onFailed: onFailed)
    }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
        controller.showsPlaybackControls = true
        context.coordinator.attach(controller)
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        context.coordinator.onReadyForDisplay = onReadyForDisplay
        context.coordinator.onFailed = onFailed
        if controller.player !== player {
            controller.player = player
            context.coordinator.attach(controller)
        }
    }

    static func dismantleUIViewController(_ controller: AVPlayerViewController, coordinator: Coordinator) {
        coordinator.detach()
        controller.player?.pause()
        controller.player = nil
    }

    final class Coordinator {
        var onReadyForDisplay: () -> Void
        var onFailed: (String) -> Void
        private var readyObservation: NSKeyValueObservation?
        private var statusObservation: NSKeyValueObservation?

        init(onReadyForDisplay: @escaping () -> Void, onFailed: @escaping (String) -> Void) {
            self.onReadyForDisplay = onReadyForDisplay
            self.onFailed = onFailed
        }

        func attach(_ controller: AVPlayerViewController) {
            detach()
            readyObservation = controller.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] controller, _ in
                let ready = controller.isReadyForDisplay
                let item = controller.player?.currentItem
                let failed = item?.status == .failed
                let message = item?.error?.localizedDescription ?? "无法播放视频"
                DispatchQueue.main.async {
                    guard let self else { return }
                    if failed {
                        self.onFailed(message)
                    } else if ready {
                        self.onReadyForDisplay()
                    }
                }
            }
            if let item = controller.player?.currentItem {
                statusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
                    guard item.status == .failed else { return }
                    let message = item.error?.localizedDescription ?? "无法播放视频"
                    DispatchQueue.main.async {
                        self?.onFailed(message)
                    }
                }
            }
        }

        func detach() {
            readyObservation?.invalidate()
            statusObservation?.invalidate()
            readyObservation = nil
            statusObservation = nil
        }
    }
}
#endif
