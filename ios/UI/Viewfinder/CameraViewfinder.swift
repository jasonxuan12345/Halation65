import SwiftUI

struct CameraViewfinder: View {
    @Bindable var model: CameraUIModel
    var landscape: Bool
    var preview: AnyView
    var topOverlayInset: CGFloat = 0
    var bottomOverlayInset: CGFloat = 0
    var drawerProgress: CGFloat = 0
    @GestureState private var viewfinderLongPressComparing = false
    @GestureState private var compareControlPressed = false
    @State private var shutterFlashOpacity: Double = 0
    @Namespace private var focalNamespace
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isLandscapeXPAN: Bool {
        !landscape && model.preferences.aspect == .xpan &&
        (model.deviceOrientation == .landscapeLeft || model.deviceOrientation == .landscapeRight)
    }

    private var viewfinderAnimationKey: String {
        "\(model.captureMode.rawValue)-\(model.preferences.aspect.rawValue)-\(landscape)-\(isLandscapeXPAN)"
    }

    private var isS9LutPhoto: Bool {
        !model.isDemo && model.captureMode == .photo &&
        (model.grade.baseID != LUTEntry.noneID || model.grade.lookID != LUTEntry.noneID)
    }

    private var viewfinderAspect: CGFloat {
        if model.preferences.aspect == .xpan {
            return isLandscapeXPAN ? (1.0 / 2.39) : 2.39
        }
        if model.captureMode == .photo {
            if isS9LutPhoto {
                return landscape ? (3.0 / 2.0) : (2.0 / 3.0)
            }
            return landscape ? (4.0 / 3.0) : (3.0 / 4.0)
        }
        return landscape ? (16.0 / 9.0) : (9.0 / 16.0)
    }

    private var shootingChromeVisible: Bool {
        model.panel == nil || model.panel == .settings
    }

    private var drawerChrome: CGFloat {
        landscape ? 0 : min(1, max(0, drawerProgress))
    }

    private func resolvedCenterY(viewHeight: CGFloat, containerHeight: CGFloat, windowHeight: CGFloat) -> CGFloat {
        if model.preferences.aspect == .xpan && windowHeight >= viewHeight {
            return topOverlayInset + windowHeight / 2
        }
        if !landscape && model.preferences.aspect != .xpan {
            if windowHeight >= viewHeight {
                return topOverlayInset + windowHeight / 2
            }
            return max(viewHeight / 2, topOverlayInset + windowHeight / 2)
        }
        return containerHeight / 2
    }

    var body: some View {
        GeometryReader { geometry in
            let aspect = viewfinderAspect
            let windowHeight = max(0, geometry.size.height - topOverlayInset - bottomOverlayInset)
            let width: CGFloat = isLandscapeXPAN
                ? min(geometry.size.width, windowHeight * aspect)
                : min(geometry.size.width, geometry.size.height * aspect)
            let height = width / aspect
            let centerY = resolvedCenterY(
                viewHeight: height,
                containerHeight: geometry.size.height,
                windowHeight: windowHeight)
            let previewTopY = centerY - height / 2
            let previewBottomY = centerY + height / 2
            let topClearance = (!landscape && model.preferences.aspect != .xpan)
                ? max(0, topOverlayInset - previewTopY) : 0
            let bottomClearance = (!landscape && model.preferences.aspect != .xpan && bottomOverlayInset > 0)
                ? max(0, previewBottomY - (geometry.size.height - bottomOverlayInset)) : 0
            ZStack {
                CameraUITheme.surface
                ZStack {
                    ZStack {
                        preview
                            .saturation(!model.isDemo || model.isComparing || (model.grade.baseStrength <= 0 && model.grade.lookStrength <= 0) ? 1 : 0.85 + model.grade.lookStrength * 0.15)
                            .contrast(!model.isDemo || model.isComparing ? 1 : 1 + model.grade.baseStrength * 0.06 + model.grade.microContrast * 0.1)
                            .overlay {
                                if !model.isComparing && model.isDemo {
                                    Color.orange.opacity(model.grade.lookStrength * 0.07).allowsHitTesting(false)
                                }
                            }
                            .scaleEffect(model.isDemo ? min(2.5, max(0.75, CGFloat(model.lens.focalLengthMM) / 24.0)) : 1)
                            .scaleEffect(x: (model.isDemo && model.isFrontPreviewMirrored) ? -1 : 1, y: 1)
                        if model.preferences.grid { grid }
                        if model.captureMode == .video && model.isDemo && model.preferences.zebra { zebra }
                        if model.captureMode == .video && model.isDemo && model.preferences.focusPeaking { peaking }
                        ViewfinderFocusReticle(model: model, width: width, height: height)
                        cropCornerMarks(topInset: topClearance, bottomInset: bottomClearance)
                            .opacity(shootingChromeVisible && !model.isEditingGND ? 1 : 0)
                            .animation(reduceMotion ? nil : CameraUITheme.drawerAnimation, value: shootingChromeVisible)
                        if model.isEditingGND {
                            GNDViewfinderEditor(model: model, width: width, height: height)
                        }
                    }
                    .frame(width: width, height: height)
                    .clipped()
                    .contentShape(Rectangle())
                    .gesture(SpatialTapGesture().onEnded { tap in
                        guard !model.isEditingGND, !viewfinderLongPressComparing, !compareControlPressed, model.panel != .adjustments else { return }
                        model.focus(at: FocusPoint(x: Double(tap.location.x / max(1, width)), y: Double(tap.location.y / max(1, height))))
                    })
                    .simultaneousGesture(LongPressGesture(minimumDuration: 0.2)
                        .updating($viewfinderLongPressComparing) { value, state, _ in
                            state = value && model.panel == .adjustments && !model.isEditingGND
                        })
                    .onChange(of: viewfinderLongPressComparing) { _, value in
                        if !compareControlPressed {
                            model.setComparing(value)
                        }
                    }

                    VStack {
                        if model.isEditingGND {
                            EmptyView()
                        } else {
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 10) {
                                if model.preferences.exposureOverlay, shootingChromeVisible, model.phase == .idle {
                                    ViewfinderShutterOverlayButton(model: model)
                                }
                                if model.isDemo {
                                    Text(L10n.tr("演示")).font(.system(size: 11)).lineLimit(1).minimumScaleFactor(0.85)
                                        .padding(.horizontal, 8).padding(.vertical, 5)
                                        .background(CameraUITheme.surface.opacity(0.85), in: Capsule())
                                        .contextMenu {
                                            ForEach(MonitorThermalState.allCases) { state in
                                                Button(state.rawValue) { model.receive(.thermal(state)) }
                                            }
                                            if model.isRecording {
                                                Button(L10n.tr("预览节能监看")) { model.receive(.dimmed(true)) }
                                                Button(L10n.tr("预览异常停录")) { model.receive(.failure(L10n.tr("录制已中断，请检查设备状态后重试。"))) }
                                            }
                                        }
                                }
                                lutCapsule
                                    .opacity(shootingChromeVisible ? 1 : 0)
                                if model.thermal != .nominal {
                                    thermalCapsule
                                        .opacity(shootingChromeVisible ? 1 : 0)
                                }
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 8) {
                                if shootingChromeVisible, model.phase == .idle {
                                    if model.captureMode == .photo {
                                        livePhotoButton
                                    }
                                    if model.capabilities.supportsFrontCamera {
                                        GlassCircleButton(
                                            symbol: "arrow.triangle.2.circlepath.camera",
                                            label: model.cameraPosition == .front ? L10n.tr("切换至后置摄像头") : L10n.tr("切换至前置摄像头")
                                        ) { model.toggleCameraPosition() }
                                        .disabled(!model.canAdjust)
                                        .accessibilityIdentifier("camera.switchCamera")
                                        .accessibilityAddTraits(.isButton)
                                        .zIndex(1)
                                        .cameraControlRotation(model: model, reduceMotion: reduceMotion)
                                    }
                                }
                                if shootingChromeVisible,
                                   model.captureMode == .video, model.preferences.histogram,
                                   model.isDemo || model.phase == .idle {
                                    ViewfinderHistogram(model: model)
                                        .cameraControlRotation(model: model, reduceMotion: reduceMotion)
                                }
                            }
                        }.padding(.top, model.preferences.aspect == .xpan ? 0 : topClearance)
                        Spacer()
                        if drawerChrome > 0.001 && !model.isEditingGND {
                            HStack {
                                Spacer()
                                compareControl
                            }
                            .opacity(drawerChrome)
                            .allowsHitTesting(drawerChrome > 0.85)
                        }
                        }
                    }
                    .padding(isLandscapeXPAN ? 10 : 12)
                    .frame(width: width, height: height)
                    .allowsHitTesting(!model.isEditingGND)
                    .zIndex(2)
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("camera.viewfinder")
                .position(x: geometry.size.width / 2, y: centerY)
                .animation(
                    reduceMotion ? nil : CameraUITheme.morphAnimation,
                    value: viewfinderAnimationKey)
                if (model.panel == nil || (!landscape && model.panel == .adjustments && drawerChrome < 0.999)), model.phase == .idle, !model.isEditingGND {
                    let focalRailOuterBottom: CGFloat = {
                        if !landscape, model.preferences.aspect == .xpan {
                            return bottomOverlayInset + 12
                        }
                        guard !landscape, model.preferences.aspect != .xpan, bottomOverlayInset > 0 else {
                            return max(8, geometry.size.height - centerY - height / 2 + 8)
                        }
                        let deckTopY = geometry.size.height - bottomOverlayInset
                        let previewBottomY = centerY + height / 2
                        let innerPadding = 8 + max(0, previewBottomY - deckTopY + 12)
                        return geometry.size.height - previewBottomY + innerPadding
                    }()
                    VStack {
                        Spacer()
                        focalGlassRail
                            .opacity(1.0 - drawerChrome)
                            .padding(.bottom, focalRailOuterBottom)
                            .accessibilityHidden(model.panel != nil || drawerChrome >= 0.02)
                    }
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .allowsHitTesting(shootingChromeVisible && model.panel == nil && drawerChrome < 0.05)
                    .zIndex(5)
                    .animation(
                        reduceMotion ? nil : CameraUITheme.morphAnimation,
                        value: viewfinderAnimationKey)
                }
            }.frame(width: geometry.size.width, height: geometry.size.height)
                .overlay {
                    Color.black.opacity(shutterFlashOpacity).allowsHitTesting(false)
                }
        }
        .task(id: model.photoFlashCount) {
            guard model.photoFlashCount > 0 else { return }
            var jump = Transaction()
            jump.disablesAnimations = true
            withTransaction(jump) {
                shutterFlashOpacity = reduceMotion ? 0.45 : 0.85
            }
            do {
                try await Task.sleep(for: .milliseconds(35))
            } catch {
                return
            }
            withAnimation(.timingCurve(0.23, 1, 0.32, 1, duration: 0.12)) {
                shutterFlashOpacity = 0
            }
        }
        .onChange(of: scenePhase) { _, value in if value != .active { model.setComparing(false) } }
        .onDisappear { model.setComparing(false) }
        .clipShape(RoundedRectangle(cornerRadius: 8 * drawerChrome, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8 * drawerChrome, style: .continuous)
                .stroke(Color.white.opacity(0.10 * drawerChrome), lineWidth: 1)
                .allowsHitTesting(false)
        }
        .scaleEffect(1 - 0.04 * drawerChrome, anchor: .top)
        .offset(y: 12 * drawerChrome)
    }

    private func cropCornerMarks(topInset: CGFloat, bottomInset: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            CornerMarkShape(corner: .topLeading)
                .stroke(Color.white.opacity(0.75), lineWidth: 1)
                .frame(width: 14, height: 14)
                .padding(.top, 14 + topInset)
                .padding(.leading, 12)
                .padding(.bottom, 12)
                .padding(.trailing, 12)
            CornerMarkShape(corner: .topTrailing)
                .stroke(Color.white.opacity(0.75), lineWidth: 1)
                .frame(width: 14, height: 14)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .padding(.top, 14 + topInset)
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
            CornerMarkShape(corner: .bottomLeading)
                .stroke(Color.white.opacity(0.75), lineWidth: 1)
                .frame(width: 14, height: 14)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .padding(.top, 12)
                .padding(.horizontal, 12)
                .padding(.bottom, 12 + bottomInset)
            CornerMarkShape(corner: .bottomTrailing)
                .stroke(Color.white.opacity(0.75), lineWidth: 1)
                .frame(width: 14, height: 14)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .padding(.top, 12)
                .padding(.horizontal, 12)
                .padding(.bottom, 12 + bottomInset)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var lutCapsule: some View {
        Button {
            model.show(model.panel == .adjustments ? nil : .adjustments)
        } label: {
            HStack(spacing: 6) {
                Circle().fill(CameraUITheme.record).frame(width: 4, height: 4)
                Text(model.recipeHUDTitle.uppercased())
                    .font(CameraUITheme.filmName(11, weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .foregroundStyle(CameraUITheme.text)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.black.opacity(0.42), in: Capsule())
            .overlay { Capsule().stroke(Color.white.opacity(0.12), lineWidth: 1) }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(CameraPressStyle())
        .disabled(!model.canAdjust)
        .accessibilityLabel(L10n.tr("当前预设") + "，\(model.recipeHUDDetail)")
        .accessibilityIdentifier("camera.lut.capsule")
    }

    private var thermalCapsule: some View {
        Text(model.thermal == .fair ? "VF 30p ECO" : model.thermal == .serious ? L10n.tr("高温 · 节能监看") : L10n.tr("过热保护"))
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(CameraUITheme.record)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color.black.opacity(0.5), in: Capsule())
            .overlay { Capsule().stroke(CameraUITheme.record.opacity(0.45), lineWidth: 1) }
    }

    private var livePhotoButton: some View {
        Button { model.toggleLivePhoto() } label: {
            Image(systemName: model.preferences.livePhoto ? "livephoto" : "livephoto.slash")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(model.preferences.livePhoto ? CameraUITheme.text : CameraUITheme.muted)
                .frame(width: 44, height: 44)
                .iosGlassButton()
                .contentShape(Rectangle())
        }
        .buttonStyle(CameraPressStyle())
        .disabled(!model.canAdjust)
        .accessibilityLabel(L10n.tr("实况照片"))
        .accessibilityAddTraits(model.preferences.livePhoto ? [.isSelected] : [])
        .cameraControlRotation(model: model, reduceMotion: reduceMotion)
    }

    private var focalGlassRail: some View {
        Group {
            let rail = HStack(spacing: 0) {
                ForEach(model.capabilities.lenses) { lens in
                    Button { model.selectLens(lens) } label: {
                        Text("\(lens.focalLengthMM)")
                            .cameraNumericFont(11, weight: .medium)
                            .foregroundStyle(model.lens == lens ? CameraUITheme.text : Color.white.opacity(0.75))
                            .frame(width: 34, height: 34)
                            .contentShape(Capsule())
                            .background {
                                if model.lens == lens {
                                    Capsule()
                                        .fill(Color.white.opacity(0.24))
                                        .overlay { Capsule().stroke(Color.white.opacity(0.32), lineWidth: 0.75) }
                                        .matchedGeometryEffect(id: "focal-droplet", in: focalNamespace)
                                }
                            }
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(CameraSubtlePressStyle())
                    .disabled(!model.canAdjust)
                    .accessibilityLabel("\(lens.focalLengthMM) " + L10n.tr("毫米焦段"))
                    .accessibilityIdentifier("camera.lens.\(lens.id)")
                    .accessibilityAddTraits(model.lens == lens ? [.isButton, .isSelected] : .isButton)
                    .accessibilityRemoveTraits(model.lens == lens ? [] : .isSelected)
                }
            }
            .id(model.cameraPosition)
            .padding(.horizontal, 4)
            .frame(height: 44)
            .animation(reduceMotion ? nil : CameraUITheme.selectionAnimation, value: model.lens)

            if #available(iOS 26.0, *) {
                rail.glassEffect(.regular.interactive(), in: .capsule)
            } else {
                rail
                    .background {
                        Capsule()
                            .fill(.ultraThinMaterial)
                            .frame(height: 38)
                    }
                    .overlay {
                        Capsule()
                            .stroke(Color.white.opacity(0.18), lineWidth: 0.75)
                            .frame(height: 38)
                            .allowsHitTesting(false)
                    }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.tr("焦段"))
        .accessibilityIdentifier("camera.lenses")
    }

    private var compareControl: some View {
        HStack(spacing: 7) {
            Image(systemName: "square.lefthalf.filled")
            Text(model.isComparing ? L10n.tr("原始画面") : L10n.tr("按住对比"))
        }
        .font(.system(size: 12))
        .padding(.horizontal, 12)
        .frame(minWidth: 44, minHeight: 44)
        .contentShape(Rectangle())
        .foregroundStyle(CameraUITheme.text)
        .background {
            Capsule()
                .fill(Color.black.opacity(0.42))
                .background(.ultraThinMaterial, in: Capsule())
        }
        .overlay {
            Capsule().stroke(Color.white.opacity(compareControlPressed || model.isComparing ? 0.35 : 0.12), lineWidth: 1)
        }
        .scaleEffect(compareControlPressed ? 0.95 : 1.0)
        .animation(reduceMotion ? nil : CameraUITheme.pressAnimation, value: compareControlPressed)
        .gesture(
            DragGesture(minimumDistance: 0)
                .updating($compareControlPressed) { _, state, _ in state = true }
        )
        .onChange(of: compareControlPressed) { _, isPressed in
            model.setComparing(isPressed)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(model.isComparing ? L10n.tr("显示调色画面") : L10n.tr("显示原始画面"))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { model.setComparing(!model.isComparing) }
    }

    private var grid: some View {
        Canvas { context, size in
            var path = Path()
            for index in 1...2 {
                let fraction = CGFloat(index) / 3
                path.move(to: CGPoint(x: size.width * fraction, y: 0))
                path.addLine(to: CGPoint(x: size.width * fraction, y: size.height))
                path.move(to: CGPoint(x: 0, y: size.height * fraction))
                path.addLine(to: CGPoint(x: size.width, y: size.height * fraction))
            }
            context.stroke(path, with: .color(.white.opacity(0.35)), lineWidth: 0.5)
        }.allowsHitTesting(false).accessibilityHidden(true)
    }

    private var zebra: some View {
        Canvas { context, size in
            let zone = CGRect(x: size.width * 0.38, y: size.height * 0.55, width: size.width * 0.09, height: size.height * 0.18)
            context.clip(to: Path(zone))
            var stripes = Path()
            for offset in stride(from: -size.height, to: size.width + size.height, by: 10) {
                stripes.move(to: CGPoint(x: offset, y: 0))
                stripes.addLine(to: CGPoint(x: offset + size.height, y: size.height))
            }
            context.stroke(stripes, with: .color(.white.opacity(0.6)), lineWidth: 3)
        }.allowsHitTesting(false).accessibilityHidden(true)
    }

    private var peaking: some View {
        GeometryReader { geometry in
            Rectangle().stroke(CameraUITheme.text.opacity(0.7), lineWidth: 1)
                .frame(width: geometry.size.width * 0.30, height: geometry.size.height * 0.22)
                .position(x: geometry.size.width * 0.51, y: geometry.size.height * 0.64)
        }.allowsHitTesting(false).accessibilityHidden(true)
    }

}

private struct ViewfinderFocusReticle: View {
    var model: CameraUIModel
    var width: CGFloat
    var height: CGFloat
    @State private var visibleFocusPoint: FocusPoint?
    @State private var focusReticleScale: CGFloat = 1
    @State private var focusReticleOpacity: Double = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if let focus = visibleFocusPoint {
                RoundedRectangle(cornerRadius: 2).stroke(CameraUITheme.text, lineWidth: 1)
                    .frame(width: 44, height: 44)
                    .scaleEffect(focusReticleScale)
                    .opacity(focusReticleOpacity)
                    .background(Color.black.opacity(0.001))
                    .accessibilityElement(children: .ignore)
                    .accessibilityAddTraits(.isImage)
                    .accessibilityLabel(L10n.tr("对焦点"))
                    .accessibilityIdentifier("camera.focusPoint")
                    .position(x: CGFloat(focus.x) * width, y: CGFloat(focus.y) * height)
                    .allowsHitTesting(false)
            }
        }
        .task(id: model.focusPoint) {
            guard let point = model.focusPoint else {
                if visibleFocusPoint != nil {
                    withAnimation(reduceMotion ? nil : CameraUITheme.crossfadeAnimation) {
                        focusReticleOpacity = 0
                    }
                    do {
                        try await Task.sleep(for: .milliseconds(120))
                    } catch {
                        return
                    }
                    if model.focusPoint == nil {
                        visibleFocusPoint = nil
                        focusReticleScale = 1
                    }
                }
                return
            }

            visibleFocusPoint = point
            var jump = Transaction()
            jump.disablesAnimations = true
            withTransaction(jump) {
                focusReticleScale = reduceMotion ? 1 : 1.18
                focusReticleOpacity = 1
            }
            await Task.yield()
            withAnimation(reduceMotion ? nil : CameraUITheme.detentAnimation) {
                focusReticleScale = 1.0
            }
            do {
                try await Task.sleep(for: .milliseconds(1200))
            } catch {
                return
            }
            withAnimation(reduceMotion ? nil : CameraUITheme.crossfadeAnimation) {
                focusReticleOpacity = 0
            }
            do {
                try await Task.sleep(for: .milliseconds(200))
            } catch {
                return
            }
            if model.focusPoint == point {
                visibleFocusPoint = nil
            }
        }
    }
}

private struct ViewfinderHistogram: View {
    var model: CameraUIModel

    private static let demoBins: [Double] = (0..<32).map { index -> Double in
        let x = Double(index) / 31
        return 0.12 + 0.7 * exp(-pow((x - 0.4) * 5, 2)) + 0.25 * exp(-pow((x - 0.8) * 12, 2))
    }

    var body: some View {
        Canvas { context, size in
            let bins = model.isDemo ? Self.demoBins : model.telemetry.histogram
            for (index, value) in bins.enumerated() {
                let stride = size.width / CGFloat(max(1, bins.count))
                context.fill(Path(CGRect(x: CGFloat(index) * stride, y: size.height * CGFloat(1 - value),
                                         width: max(0.5, stride - 0.5), height: size.height * CGFloat(value))),
                             with: .color(CameraUITheme.text.opacity(0.75)))
            }
        }
        .frame(width: 76, height: 32)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Color.black.opacity(0.42), in: Capsule())
        .overlay { Capsule().stroke(Color.white.opacity(0.12), lineWidth: 1) }
        .accessibilityLabel(model.isDemo ? L10n.tr("演示亮度直方图") : L10n.tr("亮度直方图"))
    }
}

private struct GNDViewfinderEditor: View {
    @Bindable var model: CameraUIModel
    var width: CGFloat
    var height: CGFloat
    @State private var snapTick = 0
    @State private var resetTick = 0
    @State private var lastSnappedAngle: Double?
    @State private var rotationStartAngle: Double?
    @GestureState private var draggingCenter = false
    @GestureState private var draggingRotationLeading = false
    @GestureState private var draggingRotationTrailing = false
    @GestureState private var draggingWidthLeading = false
    @GestureState private var draggingWidthTrailing = false

    private var center: CGPoint {
        CGPoint(x: CGFloat(model.grade.gndCenterX) * width, y: CGFloat(model.grade.gndCenterY) * height)
    }

    private var angleRadians: Double { model.grade.gndAngleDeg * .pi / 180 }

    private var horizon: CGVector {
        CGVector(dx: CGFloat(cos(angleRadians)), dy: CGFloat(sin(angleRadians)))
    }

    private var normal: CGVector {
        var n = CGVector(dx: CGFloat(sin(angleRadians)), dy: CGFloat(-cos(angleRadians)))
        if model.grade.gndFlipped {
            n = CGVector(dx: -n.dx, dy: -n.dy)
        }
        return n
    }

    var body: some View {
        ZStack {
            gndGuides
            centerHandle
            rotationHandle(sign: -1)
            rotationHandle(sign: 1)
            widthHandle(sign: -1)
            widthHandle(sign: 1)
            VStack {
                editorTopBar
                Spacer()
                editorBottomBar
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 10)
        }
        .frame(width: width, height: height)
        .contentShape(Rectangle())
        .simultaneousGesture(
            RotateGesture()
                .onChanged { value in
                    if rotationStartAngle == nil { rotationStartAngle = model.grade.gndAngleDeg }
                    applyAngle((rotationStartAngle ?? 0) + value.rotation.degrees)
                }
                .onEnded { _ in rotationStartAngle = nil }
        )
        .sensoryFeedback(CameraUITheme.Haptic.detent, trigger: snapTick) { _, _ in model.preferences.haptics }
        .sensoryFeedback(CameraUITheme.Haptic.reset, trigger: resetTick) { _, _ in model.preferences.haptics }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("viewfinder.gnd.editor")
    }

    private var editorTopBar: some View {
        HStack {
            Button { model.cancelGNDEdit() } label: {
                Text(L10n.tr("取消"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(CameraUITheme.text)
                    .padding(.horizontal, 12)
                    .frame(height: 32)
                    .background(Color.black.opacity(0.45), in: Capsule())
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(CameraPressStyle())
            .accessibilityIdentifier("gnd.edit.cancel")
            Spacer()
            Text("GND \(Int(model.grade.gndEV.rounded()))EV")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(CameraUITheme.text)
                .padding(.horizontal, 12)
                .frame(height: 32)
                .background(Color.black.opacity(0.45), in: Capsule())
            Spacer()
            Button { model.commitGNDEdit() } label: {
                Text(L10n.tr("完成"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(CameraUITheme.text)
                    .padding(.horizontal, 12)
                    .frame(height: 32)
                    .background(Color.black.opacity(0.45), in: Capsule())
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(CameraPressStyle())
            .accessibilityIdentifier("gnd.edit.done")
        }
    }

    private var editorBottomBar: some View {
        HStack(spacing: 10) {
            editorChip(L10n.tr("翻转"), id: "gnd.edit.flip") {
                withAnimation(CameraUITheme.selectionAnimation) { model.flipGND() }
            }
            editorChip(L10n.tr("水平"), id: "gnd.edit.level") {
                withAnimation(CameraUITheme.selectionAnimation) { model.levelGND() }
            }
            editorChip(L10n.tr("重置"), id: "gnd.edit.reset") {
                withAnimation(CameraUITheme.selectionAnimation) { model.resetGNDGeometry() }
                if model.preferences.haptics { resetTick += 1 }
            }
        }
    }

    private func editorChip(_ title: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(CameraUITheme.text)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(Color.black.opacity(0.45), in: Capsule())
                .contentShape(Rectangle())
        }
        .buttonStyle(CameraPressStyle())
        .accessibilityIdentifier(id)
    }

    private var gndGuides: some View {
        Canvas { context, size in
            let c = CGPoint(x: CGFloat(model.grade.gndCenterX) * size.width,
                            y: CGFloat(model.grade.gndCenterY) * size.height)
            let dir = horizon
            let n = normal
            let span = max(size.width, size.height)
            var centerLine = Path()
            centerLine.move(to: CGPoint(x: c.x - dir.dx * span, y: c.y - dir.dy * span))
            centerLine.addLine(to: CGPoint(x: c.x + dir.dx * span, y: c.y + dir.dy * span))
            context.stroke(centerLine, with: .color(.white.opacity(0.55)), lineWidth: 1)

            let offset = CGFloat(model.grade.gndWidth) * min(size.width, size.height) * 0.5
            for sign in [-1.0, 1.0] {
                let origin = CGPoint(x: c.x + n.dx * offset * CGFloat(sign),
                                     y: c.y + n.dy * offset * CGFloat(sign))
                var bound = Path()
                bound.move(to: CGPoint(x: origin.x - dir.dx * span, y: origin.y - dir.dy * span))
                bound.addLine(to: CGPoint(x: origin.x + dir.dx * span, y: origin.y + dir.dy * span))
                context.stroke(bound, with: .color(.white.opacity(0.38)),
                               style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var centerHandle: some View {
        Circle()
            .fill(Color.white)
            .frame(width: 22, height: 22)
            .overlay { Circle().stroke(Color.black.opacity(0.35), lineWidth: 1) }
            .scaleEffect(draggingCenter ? 1.18 : 1.0)
            .animation(CameraUITheme.selectionAnimation, value: draggingCenter)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
            .position(center)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($draggingCenter) { _, state, _ in state = true }
                    .onChanged { drag in
                        let x = Double(min(1, max(0, drag.location.x / max(1, width))))
                        let y = Double(min(1, max(0, drag.location.y / max(1, height))))
                        model.setGNDCenter(x: x, y: y)
                    }
            )
            .accessibilityLabel(L10n.tr("渐变滤镜中心位置"))
            .accessibilityIdentifier("gnd.edit.center")
    }

    private func rotationHandle(sign: CGFloat) -> some View {
        let radius = min(width, height) * 0.35
        let rawX = center.x + horizon.dx * radius * sign
        let rawY = center.y + horizon.dy * radius * sign
        let inset: CGFloat = 16
        let clampedX = min(max(inset, rawX), width - inset)
        let clampedY = min(max(inset, rawY), height - inset)
        let point = CGPoint(x: clampedX, y: clampedY)
        let isDragging = sign < 0 ? draggingRotationLeading : draggingRotationTrailing
        return Circle()
            .fill(Color.white.opacity(0.92))
            .frame(width: 16, height: 16)
            .overlay { Circle().stroke(Color.black.opacity(0.3), lineWidth: 1) }
            .scaleEffect(isDragging ? 1.18 : 1.0)
            .animation(CameraUITheme.selectionAnimation, value: isDragging)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
            .position(point)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating(sign < 0 ? $draggingRotationLeading : $draggingRotationTrailing) { _, state, _ in
                        state = true
                    }
                    .onChanged { drag in
                        let dx = Double(drag.location.x - center.x) * Double(sign)
                        let dy = Double(drag.location.y - center.y) * Double(sign)
                        applyAngle(atan2(dy, dx) * 180 / .pi)
                    }
            )
            .accessibilityLabel(sign < 0 ? L10n.tr("旋转渐变滤镜角度（左侧）") : L10n.tr("旋转渐变滤镜角度（右侧）"))
            .accessibilityIdentifier(sign < 0 ? "gnd.edit.rotate.leading" : "gnd.edit.rotate.trailing")
    }

    private func widthHandle(sign: CGFloat) -> some View {
        let offset = CGFloat(model.grade.gndWidth) * min(width, height) * 0.5
        let point = CGPoint(x: center.x + normal.dx * offset * sign, y: center.y + normal.dy * offset * sign)
        let isDragging = sign < 0 ? draggingWidthLeading : draggingWidthTrailing
        return Capsule()
            .fill(Color.white.opacity(0.9))
            .frame(width: 28, height: 8)
            .rotationEffect(.degrees(model.grade.gndAngleDeg))
            .scaleEffect(isDragging ? 1.18 : 1.0)
            .animation(CameraUITheme.selectionAnimation, value: isDragging)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
            .position(point)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating(sign < 0 ? $draggingWidthLeading : $draggingWidthTrailing) { _, state, _ in
                        state = true
                    }
                    .onChanged { drag in
                        let dx = drag.location.x - center.x
                        let dy = drag.location.y - center.y
                        let projected = abs(dx * normal.dx + dy * normal.dy)
                        let next = Double((projected * 2) / max(1, min(width, height)))
                        model.setGNDWidth(next)
                    }
            )
            .accessibilityLabel(sign < 0 ? L10n.tr("调整渐变滤镜过渡宽度（上方）") : L10n.tr("调整渐变滤镜过渡宽度（下方）"))
            .accessibilityIdentifier(sign < 0 ? "gnd.edit.width.leading" : "gnd.edit.width.trailing")
    }

    private func applyAngle(_ raw: Double) {
        var angle = raw.truncatingRemainder(dividingBy: 360)
        if angle > 180 { angle -= 360 }
        if angle < -180 { angle += 360 }
        let targets = [0.0, 90.0, -90.0, 180.0, -180.0]
        if let snapped = targets.first(where: { abs(angle - $0) <= 6 }) {
            if lastSnappedAngle != snapped {
                lastSnappedAngle = snapped
                if model.preferences.haptics { snapTick += 1 }
            }
            model.setGNDAngleDeg(snapped == -180 ? 180 : snapped)
        } else {
            lastSnappedAngle = nil
            model.setGNDAngleDeg(angle)
        }
    }
}

private enum CornerMark: CaseIterable {
    case topLeading, topTrailing, bottomLeading, bottomTrailing
}

private struct CornerMarkShape: Shape {
    var corner: CornerMark

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let length: CGFloat = 14
        switch corner {
        case .topLeading:
            path.move(to: CGPoint(x: rect.minX, y: rect.minY + length))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.minX + length, y: rect.minY))
        case .topTrailing:
            path.move(to: CGPoint(x: rect.maxX - length, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + length))
        case .bottomLeading:
            path.move(to: CGPoint(x: rect.minX, y: rect.maxY - length))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX + length, y: rect.maxY))
        case .bottomTrailing:
            path.move(to: CGPoint(x: rect.maxX, y: rect.maxY - length))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.maxX - length, y: rect.maxY))
        }
        return path
    }
}