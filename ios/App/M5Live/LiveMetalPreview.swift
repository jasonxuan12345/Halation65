import SwiftUI
import QuartzCore

struct LiveMetalPreview: View {
    var transport: LiveCameraTransport
    @State private var placeholderOpacity: CGFloat = 1

    private var naturalAspect: CGFloat {
        if transport.isPhotoMode {
            return transport.previewIsLandscape ? (4.0 / 3.0) : (3.0 / 4.0)
        }
        return transport.previewIsLandscape ? (16.0 / 9.0) : (9.0 / 16.0)
    }

    /// Largest cover aspect for photo + video so CAMetalLayer drawableSize does not jump on modality switch.
    private var stableMetalCoverAspect: CGFloat {
        if transport.previewIsLandscape {
            return max(4.0 / 3.0, 16.0 / 9.0)
        }
        return max(3.0 / 4.0, 9.0 / 16.0)
    }

    var body: some View {
        Group {
            if let renderer = transport.renderer {
                GeometryReader { geometry in
                    let aspect = stableMetalCoverAspect
                    let surfaceWidth = max(geometry.size.width, geometry.size.height * aspect)
                    LiveMetalSurface(renderer: renderer, hardware: transport.hardware,
                                     orientationChanged: transport.orientationChanged)
                        .frame(width: surfaceWidth, height: surfaceWidth / aspect)
                        // Fill the supplied viewport without an independent position
                        // offset; wider crops (XPAN) still use the sensor's center.
                        .frame(width: geometry.size.width, height: geometry.size.height)
                }.clipped()
                    .overlay { modalityTransitionOverlay }
                    .overlay { launchPlaceholderOverlay }
                    .onChange(of: transport.hasRenderedFirstFrame) { _, rendered in
                        guard rendered, transport.launchPlaceholderImage != nil else { return }
                        withAnimation(.linear(duration: 0.15)) { placeholderOpacity = 0 }
                    }
                    .overlay {
                        if transport.status != "相机已就绪" {
                            VStack(spacing: 12) {
                                if transport.preparing { ProgressView().tint(CameraUITheme.accent) }
                                Text(transport.status).font(.system(size: 12)).multilineTextAlignment(.center)
                                if !transport.preparing { Button("重试") { transport.retryConfiguration() } }
                            }.padding(20).background(CameraUITheme.panel, in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
            } else {
                VStack(spacing: 16) {
                    if transport.preparing { ProgressView().tint(CameraUITheme.accent) }
                    Text(transport.status).font(.system(size: 13)).multilineTextAlignment(.center)
                        .foregroundStyle(CameraUITheme.muted).padding(.horizontal, 24)
                    if transport.permissionDenied {
                        Button("打开系统设置") {
                            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                        }.font(.system(size: 13)).tint(CameraUITheme.accent)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity).background(CameraUITheme.surface)
            }
        }
    }

    @ViewBuilder
    private var modalityTransitionOverlay: some View {
        if let image = transport.modalityTransitionSnapshot {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .blur(radius: 10)
                .opacity(transport.isTransitioningModality ? 1 : 0)
                .animation(.easeOut(duration: 0.18), value: transport.isTransitioningModality)
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private var launchPlaceholderOverlay: some View {
        if let image = transport.launchPlaceholderImage, placeholderOpacity > 0.01 {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .blur(radius: transport.hasRenderedFirstFrame ? 0 : 18)
                .opacity(placeholderOpacity)
                .allowsHitTesting(false)
        }
    }
}

private struct LiveMetalSurface: UIViewRepresentable {
    let renderer: M0ProbeRenderer
    let hardware: HardwareControlCoordinator
    var orientationChanged: (UIInterfaceOrientation) -> Void
    func makeUIView(context: Context) -> Surface {
        let view = Surface()
        view.orientationChanged = orientationChanged
        renderer.attach(view.layer as! CAMetalLayer)
        hardware.attach(to: view)
        return view
    }
    func updateUIView(_ uiView: Surface, context: Context) { uiView.orientationChanged = orientationChanged }
    static func dismantleUIView(_ uiView: Surface, coordinator: ()) { uiView.orientationChanged = nil }
    final class Surface: UIView {
        override class var layerClass: AnyClass { CAMetalLayer.self }
        var orientationChanged: ((UIInterfaceOrientation) -> Void)?
        private var lastReportedOrientation: UIInterfaceOrientation?
        override func layoutSubviews() {
            super.layoutSubviews()
            guard let layer = layer as? CAMetalLayer, bounds.width > 0, bounds.height > 0 else { return }
            // Shape follows the actual viewport; video buffers retain native sensor geometry.
            let scale = window?.screen.scale ?? 2
            layer.drawableSize = CGSize(width: bounds.width * scale, height: bounds.height * scale)
            guard let orientation = window?.windowScene?.interfaceOrientation else { return }
            guard orientation != lastReportedOrientation else { return }
            lastReportedOrientation = orientation
            let callback = orientationChanged
            DispatchQueue.main.async { callback?(orientation) }
        }
    }
}
