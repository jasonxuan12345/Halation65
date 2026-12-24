import AVKit
import SwiftUI

struct RecentMovieSheet: View {
    var url: URL
    var model: CameraUIModel
    @Environment(\.dismiss) private var dismiss
    @State private var player: AVPlayer

    init(url: URL, model: CameraUIModel) {
        self.url = url; self.model = model
        _player = State(initialValue: AVPlayer(url: url))
    }
    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                VideoPlayer(player: player)
                Text(url.lastPathComponent).font(CameraUITheme.filmName(11, weight: .medium)).foregroundStyle(CameraUITheme.muted)
                ShareLink(item: url) { Label(L10n.tr("导出录像"), systemImage: "square.and.arrow.up") }
                    .padding(.bottom, 20)
            }.background(CameraUITheme.surface)
                .navigationTitle(L10n.tr("最近录像")).navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L10n.tr("完成")) { dismiss() } } }
        }.preferredColorScheme(.dark).tint(CameraUITheme.accent)
            .onAppear { model.transport.submit(.setViewfinderActive(false, pauseCaptureStream: true)); player.play() }
            .onDisappear { player.pause(); model.transport.submit(.setViewfinderActive(model.panel != .settings, pauseCaptureStream: true)) }
    }
}
