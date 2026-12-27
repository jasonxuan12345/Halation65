import SwiftUI
import Photos
import AVKit
import AVFoundation
import os
#if canImport(UIKit)
import UIKit
import ImageIO

@MainActor
private enum GalleryThumbnailCache {
    private static let storage = NSCache<NSString, UIImage>()
    static func image(for id: String) -> UIImage? { storage.object(forKey: id as NSString) }
    static func store(_ image: UIImage, for id: String) { storage.setObject(image, forKey: id as NSString) }
}
#endif

struct LastPhotoThumbnail: View {
    @Bindable var model: CameraUIModel
    var onOpenGallery: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if canImport(UIKit)
    @State private var libraryAsset: PHAsset?
    @State private var libraryThumbnail: UIImage?
    @State private var refreshTask: Task<Void, Never>?
    #endif

    var body: some View {
        Button(action: onOpenGallery) {
            ZStack {
                #if canImport(UIKit)
                if let libraryThumbnail {
                    Image(uiImage: libraryThumbnail)
                        .resizable().scaledToFill()
                        .frame(width: 44, height: 44).clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                } else if let url = model.lastPhotoURL {
                    LastPhotoImage(url: url)
                        .frame(width: 44, height: 44).clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                } else {
                    placeholderIcon
                }
                #else
                if let url = model.lastPhotoURL {
                    LastPhotoImage(url: url)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                } else {
                    placeholderIcon
                }
                #endif
            }
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
            .recessedWell(cornerRadius: 10)
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Color.white.opacity(0.12), lineWidth: 0.75)
                    .allowsHitTesting(false)
            }
        }
        .buttonStyle(CameraPressStyle())
        .accessibilityLabel(L10n.tr("打开相册"))
        .accessibilityIdentifier("camera.lastPhoto")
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
                imageOptions.resizeMode = .exact
                imageOptions.isNetworkAccessAllowed = true
                let continuationLock = OSAllocatedUnfairLock<CheckedContinuation<UIImage?, Never>?>(
                    initialState: continuation
                )
                manager.requestImage(
                    for: asset,
                    targetSize: CGSize(width: 180, height: 180),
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
                        Text(L10n.tr("在照片中打开"))
                            .font(.system(size: 15, weight: .medium))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                    }
                    .accessibilityLabel(L10n.tr("在照片中打开"))
                    Spacer()
                    Button(action: dismiss) {
                        Image(systemName: "xmark").font(.system(size: 16, weight: .semibold))
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel(L10n.tr("关闭预览"))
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
                    .accessibilityLabel(L10n.tr("关闭预览"))
                }
                .padding()
                Spacer()
            }
        }
        .onTapGesture(perform: dismiss)
    }
}

struct GalleryMediaItem: Identifiable, Hashable {
    let id: String
    let isVideo: Bool
    let fileURL: URL?
    let creationDate: Date
    #if canImport(UIKit)
    let asset: PHAsset?
    init(id: String, isVideo: Bool, fileURL: URL?, creationDate: Date, asset: PHAsset?) {
        self.id = id
        self.isVideo = isVideo
        self.fileURL = fileURL
        self.creationDate = creationDate
        self.asset = asset
    }

    func hash(into hasher: inout Hasher) { hasher.combine(id) }
    static func == (lhs: GalleryMediaItem, rhs: GalleryMediaItem) -> Bool { lhs.id == rhs.id }
    #else
    init(id: String, isVideo: Bool, fileURL: URL?, creationDate: Date) {
        self.id = id
        self.isVideo = isVideo
        self.fileURL = fileURL
        self.creationDate = creationDate
    }
    #endif
}

private enum CinemaGalleryViewMode {
    case timeline
    case calendar
}

private struct GalleryTileFrameKey: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

struct CinemaGalleryOverlay: View {
    @Bindable var model: CameraUIModel
    var onClose: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var viewMode: CinemaGalleryViewMode = .timeline
    @State private var items: [GalleryMediaItem] = []
    @State private var previewItem: GalleryMediaItem?
    @State private var calendarMonth = Date()
    @State private var selectedCalendarDay: Date?
    @State private var loadTask: Task<Void, Never>?
    @State private var tileFrames: [String: CGRect] = [:]

    private let gridColumns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 4)

    var body: some View {
        ZStack {
            CameraUITheme.surface.ignoresSafeArea()
            VStack(spacing: 0) {
                header
                ScrollView {
                    Group {
                        if viewMode == .timeline {
                            timelineSections
                        } else {
                            calendarStage
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
                }
            }

            if let previewItem {
                #if canImport(UIKit)
                CinemaGalleryPreviewModal(
                    item: previewItem,
                    model: model,
                    sourceRect: tileFrames[previewItem.id],
                    placeholderImage: GalleryThumbnailCache.image(for: previewItem.id),
                    reduceMotion: reduceMotion,
                    dismiss: closePreview
                )
                .zIndex(30)
                #endif
            }
        }
        .ignoresSafeArea(.container, edges: .bottom)
        .coordinateSpace(name: "gallerySpace")
        .onPreferenceChange(GalleryTileFrameKey.self) { tileFrames = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("camera.gallery")
        .onAppear { reloadItems() }
        .onDisappear { loadTask?.cancel(); loadTask = nil }
    }

    private var header: some View {
        HStack {
            Text("Gallery")
                .font(.system(size: 18, weight: .semibold))
            Spacer()
            HStack(spacing: 8) {
                GalleryGlassIconButton(
                    symbol: viewMode == .timeline ? "calendar" : "square.grid.2x2",
                    label: viewMode == .timeline ? "切换到日历视图" : "切换到时间线视图"
                ) {
                    withAnimation(reduceMotion ? nil : CameraUITheme.detentAnimation) {
                        viewMode = viewMode == .timeline ? .calendar : .timeline
                        selectedCalendarDay = nil
                    }
                }
                .accessibilityIdentifier("camera.gallery.viewToggle")

                GalleryGlassIconButton(symbol: "xmark", label: L10n.tr("关闭相册"), action: onClose)
                .accessibilityIdentifier("camera.gallery.close")
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .padding(.bottom, 12)
        .background(CameraUITheme.surface)
    }

    @ViewBuilder private var timelineSections: some View {
        let groups = groupedItems(items)
        if groups.isEmpty {
            Text(L10n.tr("尚无照片或视频"))
                .font(.system(size: 14))
                .foregroundStyle(CameraUITheme.muted)
                .frame(maxWidth: .infinity, minHeight: 200)
        } else {
            VStack(alignment: .leading, spacing: 16) {
                ForEach(groups, id: \.title) { group in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(group.title)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(CameraUITheme.muted)
                        LazyVGrid(columns: gridColumns, spacing: 4) {
                            ForEach(group.items) { item in
                                galleryTile(item)
                            }
                        }
                    }
                }
            }
        }
    }

    private var calendarStage: some View {
        VStack(alignment: .leading, spacing: 16) {
            calendarCard
            if let day = selectedCalendarDay {
                let dayItems = items(on: day)
                if dayItems.isEmpty {
                    Text(L10n.tr("当日无素材"))
                        .font(.system(size: 14))
                        .foregroundStyle(CameraUITheme.muted)
                } else {
                    Text(daySectionTitle(day))
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(CameraUITheme.muted)
                    LazyVGrid(columns: gridColumns, spacing: 4) {
                        ForEach(dayItems) { item in
                            galleryTile(item)
                        }
                    }
                }
            }
        }
    }

    private var calendarCard: some View {
        let cal = Calendar.current
        let monthStart = cal.date(from: cal.dateComponents([.year, .month], from: calendarMonth))!
        let range = cal.range(of: .day, in: .month, for: monthStart)!
        let firstWeekday = cal.component(.weekday, from: monthStart)
        let leading = (firstWeekday - cal.firstWeekday + 7) % 7
        let daysWithMedia = Set(items.map { cal.startOfDay(for: $0.creationDate) })

        return VStack(spacing: 12) {
            HStack {
                Button {
                    calendarMonth = cal.date(byAdding: .month, value: -1, to: calendarMonth) ?? calendarMonth
                } label: {
                    Image(systemName: "chevron.left").frame(width: 36, height: 36)
                }
                .accessibilityLabel(L10n.tr("上个月"))
                Spacer()
                Text(monthYearTitle(calendarMonth))
                    .font(.system(size: 15, weight: .semibold))
                Spacer()
                Button {
                    calendarMonth = cal.date(byAdding: .month, value: 1, to: calendarMonth) ?? calendarMonth
                } label: {
                    Image(systemName: "chevron.right").frame(width: 36, height: 36)
                }
                .accessibilityLabel(L10n.tr("下个月"))
            }
            let symbols = cal.shortWeekdaySymbols
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 7), spacing: 8) {
                ForEach(symbols, id: \.self) { symbol in
                    Text(symbol)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(CameraUITheme.muted)
                }
                ForEach(0..<leading, id: \.self) { _ in Color.clear.frame(height: 36) }
                ForEach(range, id: \.self) { day in
                    let date = cal.date(byAdding: .day, value: day - 1, to: monthStart)!
                    let dayStart = cal.startOfDay(for: date)
                    let hasMedia = daysWithMedia.contains(dayStart)
                    let selected = selectedCalendarDay.map { cal.isDate($0, inSameDayAs: date) } ?? false
                    Button {
                        selectedCalendarDay = dayStart
                    } label: {
                        VStack(spacing: 4) {
                            Text("\(day)")
                                .font(.system(size: 14, weight: selected ? .semibold : .regular))
                                .foregroundStyle(selected ? CameraUITheme.text : CameraUITheme.muted)
                            Circle()
                                .fill(hasMedia ? CameraUITheme.record : .clear)
                                .frame(width: 5, height: 5)
                        }
                        .frame(maxWidth: .infinity, minHeight: 36)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(14)
        .background(CameraUITheme.panel, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(CameraUITheme.outline, lineWidth: 1)
        }
    }

    private func galleryTile(_ item: GalleryMediaItem) -> some View {
        let tileHidden = previewItem?.id == item.id
        return Button {
            openPreview(item)
        } label: {
            GalleryTileThumbnail(item: item)
                .aspectRatio(3 / 4, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .background(CameraUITheme.recessed, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(alignment: .topTrailing) {
                    if item.isVideo {
                        Circle()
                            .fill(CameraUITheme.record)
                            .frame(width: 6, height: 6)
                            .padding(6)
                    }
                }
                .background {
                    GeometryReader { geometry in
                        Color.clear.preference(
                            key: GalleryTileFrameKey.self,
                            value: [item.id: geometry.frame(in: .named("gallerySpace"))]
                        )
                    }
                }
        }
        .buttonStyle(CameraPressStyle())
        .opacity(tileHidden ? 0 : 1)
    }

    private func openPreview(_ item: GalleryMediaItem) {
        previewItem = item
    }

    private func closePreview() {
        previewItem = nil
    }

    private func reloadItems() {
        loadTask?.cancel()
        loadTask = Task { await loadItems() }
    }

    @MainActor
    private func loadItems() async {
        #if canImport(UIKit)
        if model.isDemo {
            items = demoItems()
            return
        }
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard status == .authorized || status == .limited else {
            items = demoItems()
            return
        }
        let loaded = await Task.detached(priority: .utility) { () -> [GalleryMediaItem] in
            let options = PHFetchOptions()
            options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
            options.fetchLimit = 240
            let collection = PHAsset.fetchAssets(with: options)
            var result: [GalleryMediaItem] = []
            collection.enumerateObjects { asset, _, _ in
                guard let date = asset.creationDate else { return }
                let isVideo = asset.mediaType == .video
                result.append(GalleryMediaItem(
                    id: asset.localIdentifier,
                    isVideo: isVideo,
                    fileURL: nil,
                    creationDate: date,
                    asset: asset
                ))
            }
            return result
        }.value
        guard !Task.isCancelled else { return }
        items = loaded.isEmpty ? demoItems() : loaded
        #else
        items = demoItems()
        #endif
    }

    private func demoItems() -> [GalleryMediaItem] {
        var result: [GalleryMediaItem] = []
        let now = Date()
        if let url = model.lastPhotoURL {
            #if canImport(UIKit)
            result.append(GalleryMediaItem(id: url.absoluteString, isVideo: false, fileURL: url, creationDate: now, asset: nil))
            #else
            result.append(GalleryMediaItem(id: url.absoluteString, isVideo: false, fileURL: url, creationDate: now))
            #endif
        }
        if let url = model.lastMovieURL {
            #if canImport(UIKit)
            result.append(GalleryMediaItem(id: url.absoluteString + "-vid", isVideo: true, fileURL: url, creationDate: now.addingTimeInterval(-60), asset: nil))
            #else
            result.append(GalleryMediaItem(id: url.absoluteString + "-vid", isVideo: true, fileURL: url, creationDate: now.addingTimeInterval(-60)))
            #endif
        }
        return result
    }

    private struct GallerySection {
        var title: String
        var items: [GalleryMediaItem]
    }

    private func groupedItems(_ source: [GalleryMediaItem]) -> [GallerySection] {
        let cal = Calendar.current
        var map: [Date: [GalleryMediaItem]] = [:]
        for item in source {
            let day = cal.startOfDay(for: item.creationDate)
            map[day, default: []].append(item)
        }
        return map.keys.sorted(by: >).map { day in
            GallerySection(title: daySectionTitle(day), items: map[day] ?? [])
        }
    }

    private func items(on day: Date) -> [GalleryMediaItem] {
        let cal = Calendar.current
        return items.filter { cal.isDate($0.creationDate, inSameDayAs: day) }
    }

    private func daySectionTitle(_ day: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(day) { return L10n.tr("今天") }
        if cal.isDateInYesterday(day) { return L10n.tr("昨天") }
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "zh_CN")
        fmt.dateFormat = L10n.tr("M月d日 EEEE")
        return fmt.string(from: day)
    }

    private func monthYearTitle(_ date: Date) -> String {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "zh_CN")
        fmt.dateFormat = L10n.tr("yyyy年M月")
        return fmt.string(from: date)
    }
}

private struct GalleryGlassIconButton: View {
    var symbol: String
    var label: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(CameraUITheme.text)
                .frame(width: 36, height: 36)
                .iosGlassButton()
                .contentShape(Circle())
        }
        .buttonStyle(CameraPressStyle())
        .accessibilityLabel(label)
    }
}

private struct GalleryTileThumbnail: View {
    var item: GalleryMediaItem
    #if canImport(UIKit)
    @State private var uiImage: UIImage?
    #endif

    var body: some View {
        Group {
            #if canImport(UIKit)
            if let uiImage {
                Image(uiImage: uiImage).resizable().scaledToFill()
            } else {
                CameraUITheme.recessed
            }
            #else
            CameraUITheme.recessed
            #endif
        }
        .clipped()
        .onAppear {
            #if canImport(UIKit)
            if let cached = GalleryThumbnailCache.image(for: item.id) {
                uiImage = cached
            }
            #endif
        }
        .task(id: item.id) {
            #if canImport(UIKit)
            if let cached = GalleryThumbnailCache.image(for: item.id) {
                uiImage = cached
                return
            }
            let loaded = await Self.loadThumbnail(for: item)
            if let loaded {
                GalleryThumbnailCache.store(loaded, for: item.id)
                uiImage = loaded
            }
            #endif
        }
    }

    #if canImport(UIKit)
    @MainActor
    private static func loadThumbnail(for item: GalleryMediaItem) async -> UIImage? {
        if let url = item.fileURL {
            return await Task.detached {
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                        kCGImageSourceThumbnailMaxPixelSize: 480,
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true
                      ] as CFDictionary) else { return nil as UIImage? }
                return UIImage(cgImage: cg)
            }.value
        }
        guard let asset = item.asset else { return nil }
        return await withCheckedContinuation { continuation in
            let options = PHImageRequestOptions()
            options.deliveryMode = .highQualityFormat
            options.resizeMode = .exact
            options.isNetworkAccessAllowed = true
            let lock = OSAllocatedUnfairLock<CheckedContinuation<UIImage?, Never>?>(initialState: continuation)
            PHImageManager.default().requestImage(
                for: asset,
                targetSize: CGSize(width: 480, height: 640),
                contentMode: .aspectFill,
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
    #endif
}

private struct CinemaGalleryPreviewModal: View {
    var item: GalleryMediaItem
    var model: CameraUIModel
    var sourceRect: CGRect?
    var placeholderImage: UIImage?
    var reduceMotion: Bool
    var dismiss: () -> Void
    @Environment(\.openURL) private var openURL

    @State private var isExpanded = false
    @State private var closeRequested = false
    @State private var dragOffset: CGSize = .zero

    private var expandSpring: Animation { .spring(duration: 0.46, bounce: 0.05) }

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let galleryFrame = geometry.frame(in: .named("gallerySpace"))
            let targetRect = mediaTargetRect(galleryFrame: galleryFrame)
            let source = sourceRect ?? CGRect(
                x: galleryFrame.midX - 50,
                y: galleryFrame.midY - 67,
                width: 100,
                height: 134
            )
            let dragUp = max(0, -dragOffset.height)
            let expanded = isExpanded && !closeRequested
            let cardRect = heroCardRect(source: source, target: targetRect, expanded: expanded, dragUp: dragUp)
            let cornerRadius: CGFloat = !expanded ? 10 : (16 * min(1, dragUp / 280))
            let backdropOpacity = !expanded ? 0 : Double(max(0.35, 1.0 - dragUp / 260))
            let chromeAlpha = !expanded ? 0 : Double(max(0, 1.0 - dragUp / 160))

            ZStack(alignment: .topLeading) {
                ZStack {
                    Color.black
                    if let placeholderImage {
                        Image(uiImage: placeholderImage)
                            .resizable()
                            .scaledToFill()
                            .scaleEffect(1.18)
                            .frame(width: size.width, height: size.height)
                            .clipped()
                            .blur(radius: 46)
                            .saturation(1.15)
                    }
                    Color.black.opacity(0.42)
                }
                .opacity(backdropOpacity)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture(perform: requestClose)

                modalMediaContent(placeholder: placeholderImage, isExpanded: expanded)
                    .frame(width: cardRect.width, height: cardRect.height)
                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                    .position(
                        x: cardRect.midX - galleryFrame.minX,
                        y: cardRect.midY - galleryFrame.minY
                    )

                VStack(spacing: 16) {
                    Spacer()
                    HStack(spacing: 0) {
                        metaCapsule(item.isVideo ? "VID" : "PHO")
                        metaCapsule(model.preferences.resolution.uppercased())
                        metaCapsule(formattedDate(item.creationDate))
                    }
                    .opacity(chromeAlpha)
                    HStack {
                        #if canImport(UIKit)
                        if item.asset != nil || item.fileURL != nil {
                            Button {
                                openURL(URL(string: "photos-redirect://")!)
                            } label: {
                                Text(L10n.tr("在照片中打开"))
                                    .font(.system(size: 15, weight: .medium))
                            }
                            .accessibilityLabel(L10n.tr("在照片中打开"))
                        }
                        #endif
                        Spacer()
                        Button(action: requestClose) {
                            Image(systemName: "xmark")
                                .font(.system(size: 16, weight: .semibold))
                                .frame(width: 44, height: 44)
                        }
                        .accessibilityLabel(L10n.tr("关闭预览"))
                    }
                    .padding(.horizontal, 16)
                    .opacity(chromeAlpha)
                }
                .padding(.bottom, 24)
            }
        }
        .ignoresSafeArea()
        .gesture(swipeUpDismissGesture)
        .onAppear {
            isExpanded = reduceMotion
            if !reduceMotion {
                DispatchQueue.main.async {
                    withAnimation(expandSpring) { isExpanded = true }
                }
            }
        }
    }

    private func mediaTargetRect(galleryFrame: CGRect) -> CGRect {
        let topY = max(0, galleryFrame.minY) + 12
        let bottomChrome: CGFloat = 140
        let width = galleryFrame.width - 24
        let height = max(120, galleryFrame.maxY - topY - bottomChrome)
        return CGRect(
            x: galleryFrame.minX + 12,
            y: topY,
            width: width,
            height: height
        )
    }

    private func heroCardRect(source: CGRect, target: CGRect, expanded: Bool, dragUp: CGFloat) -> CGRect {
        if !expanded { return source }
        if dragUp == 0 { return target }
        let progress = min(1, dragUp / 280)
        let shrink = 1 - 0.36 * progress
        let center = CGPoint(
            x: target.midX + dragOffset.width * 0.55,
            y: target.midY + dragOffset.height
        )
        let width = target.width * shrink
        let height = target.height * shrink
        return CGRect(
            x: center.x - width / 2,
            y: center.y - height / 2,
            width: width,
            height: height
        )
    }

    private var swipeUpDismissGesture: some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in
                guard isExpanded, !closeRequested else { return }
                guard value.translation.height < 0,
                      abs(value.translation.height) > abs(value.translation.width) else { return }
                withAnimation(.interactiveSpring(response: 0.18, dampingFraction: 0.92)) {
                    dragOffset = CGSize(width: value.translation.width * 0.6, height: value.translation.height)
                }
            }
            .onEnded { value in
                guard isExpanded, !closeRequested else { return }
                let momentum = abs(value.predictedEndTranslation.height - value.translation.height)
                let settleSpring = Animation.spring(duration: momentum > 80 ? 0.34 : 0.46, bounce: 0.02)
                let dismissUp = value.translation.height < -72 || value.predictedEndTranslation.height < -140
                if dismissUp, value.translation.height < 0 {
                    requestClose(animation: settleSpring)
                } else {
                    withAnimation(settleSpring) { dragOffset = .zero }
                }
            }
    }

    private func requestClose(animation: Animation? = nil) {
        guard !closeRequested else { return }
        closeRequested = true
        if reduceMotion {
            dismiss()
            return
        }
        let anim = animation ?? expandSpring
        withAnimation(anim, completionCriteria: .logicallyComplete) {
            isExpanded = false
            dragOffset = .zero
        } completion: {
            if !isExpanded { dismiss() }
        }
    }

    @ViewBuilder
    private func modalMediaContent(placeholder: UIImage?, isExpanded: Bool) -> some View {
        #if canImport(UIKit)
        if let asset = item.asset {
            GalleryAssetPreview(asset: asset, placeholder: placeholder, isExpanded: isExpanded)
        } else if let url = item.fileURL, item.isVideo {
            GalleryURLVideoPreview(url: url, placeholder: placeholder, isExpanded: isExpanded)
        } else if let url = item.fileURL {
            GalleryURLImagePreview(url: url, placeholder: placeholder, isExpanded: isExpanded)
        }
        #else
        Color.clear
        #endif
    }

    private func metaCapsule(_ text: String) -> some View {
        Text(text)
            .cameraNumericFont(11)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(CameraUITheme.panel, in: Capsule())
    }

    private func formattedDate(_ date: Date) -> String {
        let fmt = DateFormatter()
        fmt.dateFormat = "M/d"
        return fmt.string(from: date)
    }
}

#if canImport(UIKit)
private struct GalleryURLImagePreview: View {
    var url: URL
    var placeholder: UIImage?
    var isExpanded: Bool
    @State private var fullImage: UIImage?

    var body: some View {
        ZStack {
            if let placeholder, fullImage == nil || !isExpanded {
                Image(uiImage: placeholder)
                    .resizable()
                    .scaledToFill()
            }
            if let fullImage {
                Image(uiImage: fullImage)
                    .resizable()
                    .scaledToFit()
                    .transition(.opacity)
            }
        }
        .task(id: url) {
            fullImage = UIImage(contentsOfFile: url.path)
        }
    }
}

private struct GalleryAssetPreview: View {
    var asset: PHAsset
    var placeholder: UIImage?
    var isExpanded: Bool
    @State private var player: AVPlayer?
    @State private var image: UIImage?
    @State private var videoPaused = false
    @State private var loopObserver: NSObjectProtocol?

    var body: some View {
        ZStack {
            let showPlaceholder = placeholder != nil && !(isExpanded && (image != nil || player != nil))
            if showPlaceholder, let placeholder {
                Image(uiImage: placeholder)
                    .resizable()
                    .scaledToFill()
            }
            if asset.mediaType == .video, let player {
                GalleryVideoPlayerView(player: player) {
                    if videoPaused { player.play() } else { player.pause() }
                    videoPaused.toggle()
                }
            } else if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .transition(.opacity)
            }
        }
        .task(id: asset.localIdentifier) {
            clearPlayback()
            if asset.mediaType == .video {
                let av = await Self.loadVideo(asset)
                if let av {
                    let item = AVPlayerItem(asset: av)
                    let created = AVPlayer(playerItem: item)
                    player = created
                    loopObserver = NotificationCenter.default.addObserver(
                        forName: .AVPlayerItemDidPlayToEndTime,
                        object: item,
                        queue: .main
                    ) { _ in
                        created.seek(to: .zero)
                        created.play()
                    }
                    created.play()
                }
            } else {
                let loaded = await Self.loadImage(asset)
                withAnimation(.easeInOut(duration: 0.22)) { image = loaded }
            }
        }
        .onDisappear { clearPlayback() }
    }

    private func clearPlayback() {
        player?.pause()
        player = nil
        if let loopObserver {
            NotificationCenter.default.removeObserver(loopObserver)
            self.loopObserver = nil
        }
        image = nil
        videoPaused = false
    }

    private static func loadImage(_ asset: PHAsset) async -> UIImage? {
        await withCheckedContinuation { continuation in
            let options = PHImageRequestOptions()
            options.deliveryMode = .highQualityFormat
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

    private static func loadVideo(_ asset: PHAsset) async -> AVAsset? {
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
}

private struct GalleryURLVideoPreview: View {
    var url: URL
    var placeholder: UIImage?
    var isExpanded: Bool
    @State private var player: AVPlayer?
    @State private var videoPaused = false
    @State private var loopObserver: NSObjectProtocol?

    var body: some View {
        ZStack {
            if let placeholder, player == nil || !isExpanded {
                Image(uiImage: placeholder)
                    .resizable()
                    .scaledToFill()
            }
            if let player {
                GalleryVideoPlayerView(player: player) {
                    if videoPaused { player.play() } else { player.pause() }
                    videoPaused.toggle()
                }
            }
        }
        .task(id: url) {
            clearPlayback()
            let item = AVPlayerItem(url: url)
            let created = AVPlayer(playerItem: item)
            player = created
            loopObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime,
                object: item,
                queue: .main
            ) { _ in
                created.seek(to: .zero)
                created.play()
            }
            created.play()
            videoPaused = false
        }
        .onDisappear { clearPlayback() }
    }

    private func clearPlayback() {
        player?.pause()
        player = nil
        if let loopObserver {
            NotificationCenter.default.removeObserver(loopObserver)
            self.loopObserver = nil
        }
        videoPaused = false
    }
}

private struct GalleryVideoPlayerView: UIViewRepresentable {
    var player: AVPlayer
    var onTap: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onTap: onTap) }

    func makeUIView(context: Context) -> GalleryPlayerUIView {
        let view = GalleryPlayerUIView()
        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resizeAspect
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped))
        view.addGestureRecognizer(tap)
        return view
    }

    func updateUIView(_ uiView: GalleryPlayerUIView, context: Context) {
        uiView.playerLayer.player = player
    }

    final class Coordinator: NSObject {
        var onTap: () -> Void
        init(onTap: @escaping () -> Void) { self.onTap = onTap }
        @objc func tapped() { onTap() }
    }

    final class GalleryPlayerUIView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }
}
#endif

private extension View {
    func cameraControlRotation(model: CameraUIModel, reduceMotion: Bool) -> some View {
        rotationEffect(.degrees(model.controlRotationDegrees))
            .animation(reduceMotion ? nil : .spring(response: 0.30, dampingFraction: 0.82), value: model.deviceOrientation)
    }
}