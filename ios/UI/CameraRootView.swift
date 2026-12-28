import SwiftUI

private enum ActiveSheet: Identifiable {
    case recentMovie(URL)
    case exposureDiagnostic(URL)
    case lutManager

    var id: String {
        switch self {
        case .recentMovie(let url): return "movie-\(url.absoluteString)"
        case .exposureDiagnostic(let url): return "diagnostic-\(url.absoluteString)"
        case .lutManager: return "lutManager"
        }
    }
}

/// The preview is injected separately from commands/events. M4 can provide a
/// UIViewRepresentable hosting CAMetalLayer without publishing per-frame state.
struct CameraRootView: View {
    @Bindable var model: CameraUIModel
    var preview: AnyView
    @State private var portraitTopInset: CGFloat = 48
    @State private var portraitBottomInset: CGFloat = 280
    @State private var drawerProgress: CGFloat = 0
    @State private var drawerDragOrigin: CGFloat?
    @State private var lutDrawerHeight: CGFloat = 540
    @State private var drawerLiveProgress = DrawerLiveProgress()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var activeSheetBinding: Binding<ActiveSheet?> {
        Binding(
            get: {
                if model.showingRecentMovie, let url = model.lastMovieURL {
                    return .recentMovie(url)
                }
                if model.showingExposureDiagnosticShare, let url = model.exposureDiagnosticShareURL {
                    return .exposureDiagnostic(url)
                }
                if model.showingLUTManager {
                    return .lutManager
                }
                return nil
            },
            set: { next in
                if let next {
                    switch next {
                    case .recentMovie:
                        model.showingRecentMovie = true
                    case .exposureDiagnostic:
                        model.showingExposureDiagnosticShare = true
                    case .lutManager:
                        model.showingLUTManager = true
                    }
                } else {
                    model.showingRecentMovie = false
                    model.showingExposureDiagnosticShare = false
                    model.showingLUTManager = false
                }
            }
        )
    }

    var body: some View {
        NavigationStack(path: $model.navigationPath) {
            ZStack {
                CameraUITheme.surface.ignoresSafeArea()
                GeometryReader { geometry in
                    Group {
                        if geometry.size.width > geometry.size.height {
                            landscape(size: geometry.size)
                        } else {
                            portrait(size: geometry.size, topSafeArea: geometry.safeAreaInsets.top,
                                     bottomSafeArea: geometry.safeAreaInsets.bottom)
                        }
                    }
                    .onChange(of: geometry.size) { _, _ in
                        restoreDrawerAfterInterruption()
                    }
                }
                .allowsHitTesting(!model.isDimmed && model.fullScreenDestination == nil)
                if model.isDimmed {
                    CinemaDimOverlay(model: model)
                        .zIndex(10)
                        .transition(.opacity)
                }
                if model.exposureDiagnosticProgress != nil {
                    ExposureDiagnosticOverlay(model: model).zIndex(30)
                }
            }
            .animation(reduceMotion ? nil : CameraUITheme.crossfadeAnimation, value: model.isDimmed)
            .toolbar(model.navigationPath.isEmpty ? .hidden : .visible, for: .navigationBar)
            .navigationDestination(for: CameraNavigationRoute.self) { route in
                switch route {
                case .settings:
                    CameraSettingsView(model: model)
                }
            }
            .fullScreenCover(item: $model.fullScreenDestination, onDismiss: { model.closeGallery() }) { destination in
                switch destination {
                case .gallery:
                    CinemaGalleryOverlay(model: model, onClose: { model.closeGallery() })
                }
            }
            .foregroundStyle(CameraUITheme.text)
            .font(.system(size: 14))
            .tint(CameraUITheme.accent)
            .preferredColorScheme(.dark)
            .statusBarHidden()
            .overlay(alignment: .bottom) { CameraNotice(model: model).padding(.bottom, 12) }
            .alert(L10n.tr("无法完成操作"), isPresented: Binding(
                get: { model.errorMessage != nil && !model.isLUTPickerPresented && !model.showingLUTManager && model.recipeNamePrompt == nil },
                set: { if !$0 && !model.isLUTPickerPresented && !model.showingLUTManager && model.recipeNamePrompt == nil { model.errorMessage = nil } })) {
                Button(L10n.tr("好"), role: .cancel) { model.errorMessage = nil }
            } message: { Text(model.errorMessage ?? "") }
            .sheet(item: activeSheetBinding) { sheet in
                switch sheet {
                case .recentMovie(let url):
                    RecentMovieSheet(url: url, model: model)
                case .exposureDiagnostic(let url):
                    ExposureDiagnosticShareSheet(url: url)
                case .lutManager:
                    LUTLibrarySheet(model: model)
                }
            }
            .onChange(of: scenePhase) { _, phase in
                model.sceneActive(phase != .background)
                if phase != .active { restoreDrawerAfterInterruption() }
            }
            .onAppear {
                model.sceneActive(scenePhase != .background)
                model.setCameraVisible(cameraPageVisible)
                syncDrawerProgress(animated: false)
            }
            .onDisappear {
                restoreDrawerAfterInterruption()
                model.setCameraVisible(false)
            }
            .onChange(of: model.navigationPath) { _, path in
                if path.isEmpty, model.panel == .settings { model.show(nil) }
                model.setCameraVisible(cameraPageVisible)
            }
            .onChange(of: model.fullScreenDestination) { _, _ in
                model.setCameraVisible(cameraPageVisible)
            }
            .onChange(of: model.panel) { _, _ in
                if drawerDragOrigin == nil { syncDrawerProgress(animated: true) }
            }
            .onChange(of: model.isEditingGND) { _, editing in
                if editing {
                    restoreDrawerAfterInterruption()
                }
            }
            .onChange(of: model.deviceOrientation) { _, _ in
                restoreDrawerAfterInterruption()
            }
        }
    }

    private var cameraPageVisible: Bool {
        model.navigationPath.isEmpty && model.fullScreenDestination == nil
    }

    private var showsViewfinderTopBar: Bool {
        !model.isEditingGND && (model.panel == nil || model.panel == .settings)
    }

    private var showsPortraitTopBar: Bool {
        showsViewfinderTopBar || (!model.isEditingGND && (model.panel == .adjustments || drawerProgress > 0))
    }

    private var drawerTargetProgress: CGFloat {
        (!model.isEditingGND && model.panel == .adjustments) ? 1 : 0
    }

    private func setDrawerProgress(_ value: CGFloat, animated: Bool, velocity: Double? = nil) {
        let clamped = min(1, max(0, value))
        if !animated || reduceMotion {
            drawerLiveProgress.value = clamped
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { drawerProgress = clamped }
        } else {
            let animation: Animation
            if let velocity {
                animation = .interpolatingSpring(duration: 0.30, bounce: 0.04, initialVelocity: velocity)
            } else {
                animation = clamped > drawerProgress
                    ? CameraUITheme.drawerOpenAnimation
                    : CameraUITheme.drawerCloseAnimation
            }
            withAnimation(animation) { drawerProgress = clamped }
        }
    }

    private func syncDrawerProgress(animated: Bool) {
        guard abs(drawerProgress - drawerTargetProgress) > 0.001 else { return }
        setDrawerProgress(drawerTargetProgress, animated: animated)
    }

    private func handleDrawerDragChanged(_ translation: CGFloat) {
        if drawerDragOrigin == nil {
            let live = drawerLiveProgress.value
            drawerDragOrigin = live
            setDrawerProgress(live, animated: false)
        }
        let origin = drawerDragOrigin ?? drawerProgress
        let height = max(lutDrawerHeight, 1)
        let rawProgress = origin - translation / height
        let progress: CGFloat
        if rawProgress > 1 {
            let excess = rawProgress - 1
            progress = 1 + excess * 0.2
        } else {
            progress = max(0, rawProgress)
        }
        drawerLiveProgress.value = min(1, max(0, progress))
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { drawerProgress = progress }
    }

    private func handleDrawerDragEnded(_ translation: CGFloat, _ predictedEndHeight: CGFloat) {
        let origin = drawerDragOrigin ?? drawerLiveProgress.value
        drawerDragOrigin = nil
        let height = max(lutDrawerHeight, 1)
        let current = min(1, max(0, origin - translation / height))
        let predicted = min(1, max(0, origin - predictedEndHeight / height))
        let flickClose = predictedEndHeight > 180 && translation > 24
        let shouldClose = flickClose || predicted < 0.5 || current < 0.2

        let deltaTranslation = predictedEndHeight - translation
        let target: CGFloat = shouldClose ? 0 : 1
        let remaining = target - drawerProgress
        let progressVelocity = Double(-deltaTranslation / height) * 3.0
        let rawVelocity = abs(remaining) > 0.01 ? (progressVelocity / Double(remaining)) : 0
        let velocity = min(6.0, max(-2.0, rawVelocity))

        if shouldClose {
            if model.panel == .adjustments { model.show(nil) }
            setDrawerProgress(0, animated: true, velocity: velocity)
        } else {
            if model.panel != .adjustments { model.show(.adjustments) }
            setDrawerProgress(1, animated: true, velocity: velocity)
        }
    }

    private func handleDrawerDragCancelled() {
        restoreDrawerAfterInterruption()
    }

    private func restoreDrawerAfterInterruption() {
        drawerDragOrigin = nil
        syncDrawerProgress(animated: true)
    }

    @ViewBuilder private func portrait(size: CGSize, topSafeArea: CGFloat, bottomSafeArea: CGFloat) -> some View {
        let closedTop = model.isEditingGND ? 8 : portraitTopInset
        let closedBottom = model.isEditingGND ? bottomSafeArea : portraitBottomInset
        let openBottom = min(500, max(300, size.height * 0.52)) + bottomSafeArea
        let drawerMaxHeight = min(540, size.height * 0.62)
        let nonLUTPanelHeight = min(410, max(270, size.height * 0.48))
        let isNonLUTPanel = model.panel == .recipes || model.panel == .exposure

        let currentTopInset = isNonLUTPanel
            ? (topSafeArea + closedTop)
            : (topSafeArea + closedTop + (56 - closedTop) * drawerProgress)
        let currentBottomInset = isNonLUTPanel
            ? (nonLUTPanelHeight + bottomSafeArea)
            : (closedBottom + (openBottom - closedBottom) * drawerProgress)

        ZStack(alignment: .bottom) {
            CameraViewfinder(
                model: model,
                landscape: false,
                preview: preview,
                topOverlayInset: currentTopInset,
                bottomOverlayInset: currentBottomInset,
                drawerProgress: drawerProgress
            )

            VStack(spacing: 0) {
                if showsPortraitTopBar {
                    CameraTopBar(model: model)
                        .padding(.horizontal, 16)
                        .background {
                            GeometryReader { geometry in
                                Color.clear.preference(key: PortraitOverlayHeights.self, value: ["top": geometry.size.height])
                            }
                        }
                        .opacity(isNonLUTPanel ? 1 : (1 - drawerProgress))
                        .allowsHitTesting(model.panel != .adjustments && drawerDragOrigin == nil)
                }
                Spacer(minLength: 0).allowsHitTesting(false)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.top, topSafeArea + 4)

            if !model.isEditingGND {
                if isNonLUTPanel {
                    panel(landscape: false, bottomSafeArea: bottomSafeArea)
                        .frame(height: nonLUTPanelHeight)
                        .overlay(alignment: .top) { Rectangle().fill(CameraUITheme.outline).frame(height: 0.5) }
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                } else {
                    PortraitControlDeck(model: model, bottomSafeArea: bottomSafeArea) {
                        model.openGallery()
                    }
                    .background {
                        GeometryReader { geometry in
                            Color.clear.preference(key: PortraitOverlayHeights.self, value: ["bottom": geometry.size.height])
                        }
                    }
                    .opacity(1 - drawerProgress)
                    .allowsHitTesting(model.panel != .adjustments && drawerDragOrigin == nil)
                    .accessibilityHidden(drawerProgress >= 0.02 || model.panel == .adjustments)
                }
            }

            if !model.isEditingGND {
                AdjustmentPanel(
                    model: model,
                    landscape: false,
                    bottomSafeArea: bottomSafeArea,
                    onHandleDragChanged: { handleDrawerDragChanged($0) },
                    onHandleDragEnded: { handleDrawerDragEnded($0, $1) },
                    onHandleDragCancelled: { handleDrawerDragCancelled() }
                )
                .frame(maxHeight: drawerMaxHeight)
                .background {
                    GeometryReader { geometry in
                        Color.clear.preference(key: LUTDrawerHeightKey.self, value: geometry.size.height)
                    }
                }
                .offset(y: (1 - drawerProgress) * lutDrawerHeight)
                .allowsHitTesting(model.panel == .adjustments || drawerDragOrigin != nil)
                .accessibilityHidden(model.panel != .adjustments)
            }
        }
        .background {
            DrawerProgressTracker(progress: drawerProgress, live: drawerLiveProgress)
        }
        .animation(reduceMotion ? nil : CameraUITheme.drawerAnimation, value: isNonLUTPanel)
        .ignoresSafeArea(.container, edges: [.top, .bottom])
        .onPreferenceChange(PortraitOverlayHeights.self) { heights in
            if let top = heights["top"] { portraitTopInset = top }
            if let bottom = heights["bottom"] { portraitBottomInset = bottom }
        }
        .onPreferenceChange(LUTDrawerHeightKey.self) { height in
            if height > 1 { lutDrawerHeight = height }
        }
        .onAppear { syncDrawerProgress(animated: false) }
    }

    private func landscape(size: CGSize) -> some View {
        HStack(spacing: 0) {
            CameraViewfinder(model: model, landscape: true, preview: preview)
                .overlay(alignment: .top) {
                    if showsViewfinderTopBar {
                        CameraTopBar(model: model, showsSettings: false).padding(.horizontal, 12).padding(.top, 2)
                    }
                }
            Group {
                if model.isEditingGND {
                    EmptyView()
                } else if model.panel != nil && model.panel != .settings {
                    panel(landscape: true).frame(width: min(310, max(260, size.width * 0.34)))
                } else {
                    LandscapeControlDeck(model: model).frame(width: 112)
                }
            }.overlay(alignment: .leading) {
                if !model.isEditingGND {
                    Rectangle().fill(CameraUITheme.subtle).frame(width: 0.5)
                }
            }
        }
    }

    @ViewBuilder private func panel(landscape: Bool, bottomSafeArea: CGFloat = 0) -> some View {
        switch model.panel {
        case .adjustments: AdjustmentPanel(model: model, landscape: landscape, bottomSafeArea: bottomSafeArea)
        case .recipes: RecipeLibraryPanel(model: model, landscape: landscape)
        case .exposure: ExposurePanel(model: model, landscape: landscape)
        case .settings: EmptyView()
        case nil: EmptyView()
        }
    }
}

private struct PortraitOverlayHeights: PreferenceKey {
    static let defaultValue: [String: CGFloat] = [:]
    static func reduce(value: inout [String: CGFloat], nextValue: () -> [String: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

private struct LUTDrawerHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private final class DrawerLiveProgress {
    var value: CGFloat = 0
}

private struct DrawerProgressTracker: View, Animatable {
    var progress: CGFloat
    var live: DrawerLiveProgress

    var animatableData: CGFloat {
        get { progress }
        set {
            progress = newValue
            live.value = newValue
        }
    }

    var body: some View {
        Color.clear
    }
}

private struct CameraTopBarAudioMeter: View {
    var model: CameraUIModel
    var body: some View {
        AudioLevelMeter(
            frequency: model.thermal.meterFrequency,
            active: model.captureMode == .video && model.phase != .stopping,
            demo: model.isDemo,
            telemetry: model.telemetry
        )
    }
}

private struct CameraTopBar: View {
    var model: CameraUIModel
    var showsSettings = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        HStack(spacing: 10) {
            if model.isSystemOverlayActive {
                if model.isDemo {
                    Button(L10n.tr("系统控制中 · 轻触返回")) { model.receive(.systemOverlay(false)) }
                        .font(.system(size: 11)).foregroundStyle(CameraUITheme.muted)
                }
                Spacer()
            } else {
                Group {
                    if model.captureMode == .video {
                        if model.phase == .idle { FormatReadout(model: model) }
                        else { RecordingClock(start: model.recordingStartedAt, phase: model.phase) }
                    } else if model.phase != .idle {
                        RecordingClock(start: model.recordingStartedAt, phase: model.phase)
                    } else {
                        Color.clear.frame(width: 1, height: 1)
                    }
                }
                .allowsHitTesting(false)

                Spacer(minLength: 0).allowsHitTesting(false)

                CameraTopBarAudioMeter(model: model)
                .allowsHitTesting(false)

                Spacer(minLength: 0).allowsHitTesting(false)

                Group {
                    if model.phase == .idle && showsSettings {
                        Button { model.show(.settings) } label: {
                            Image(systemName: "gearshape")
                                .font(.system(size: 18, weight: .medium))
                                .foregroundStyle(CameraUITheme.text)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                                .rotationEffect(.degrees(model.panel == .settings ? 90 : 0))
                                .animation(reduceMotion ? nil : CameraUITheme.detentAnimation, value: model.panel == .settings)
                        }
                        .buttonStyle(CameraPressStyle())
                        .accessibilityLabel(L10n.tr("设置"))
                        .cameraControlRotation(model: model, reduceMotion: reduceMotion)
                    } else {
                        Color.clear.frame(width: 44, height: 44).allowsHitTesting(false)
                    }
                }
                .frame(width: 44, height: 44)
            }
        }.frame(height: 44)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("camera.topBar")
    }
}

private struct PortraitControlDeck: View {
    var model: CameraUIModel
    var bottomSafeArea: CGFloat = 0
    var onOpenGallery: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var deckShape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(
            topLeadingRadius: 28,
            bottomLeadingRadius: 0,
            bottomTrailingRadius: 0,
            topTrailingRadius: 28,
            style: .continuous
        )
    }

    var body: some View {
        VStack(spacing: 12) {
            if model.phase == .idle {
                HStack(spacing: 10) {
                    EVThumbwheel(model: model)
                    ExposureReadout(model: model)
                }
                .padding(.horizontal, 8)
                .frame(height: 44)
                .background(CameraUITheme.recessed, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(Color.white.opacity(0.06), lineWidth: 1)
                        .allowsHitTesting(false)
                }
            }
            HStack(spacing: 0) {
                Group {
                    if model.phase == .idle {
                        HStack(spacing: 8) {
                            LastPhotoThumbnail(model: model, onOpenGallery: onOpenGallery)
                                .frame(width: 44, height: 44)
                            lutDeckButton
                        }
                    } else if model.isDemo && model.preferences.tripodDimming {
                        Button { model.receive(.dimmed(true)) } label: {
                            Image(systemName: "moon").font(.system(size: 18)).frame(width: 44, height: 44)
                        }
                        .buttonStyle(CameraPressStyle())
                        .accessibilityLabel(L10n.tr("节能"))
                        .accessibilityIdentifier("camera.deck.节能")
                        .cameraControlRotation(model: model, reduceMotion: reduceMotion)
                    } else {
                        Color.clear.frame(width: 88, height: 44)
                    }
                }
                .frame(width: 112, alignment: .leading)

                Spacer(minLength: 2)
                RecordTrigger(model: model)
                Spacer(minLength: 2)

                Group {
                    if model.phase == .idle {
                        CaptureModeSwitch(model: model)
                    } else {
                        Color.clear.frame(width: 112, height: 44)
                    }
                }
                .frame(width: 112, alignment: .trailing)
            }
            .frame(height: 74)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, 12)
        .padding(.horizontal, 12)
        .padding(.bottom, max(16, bottomSafeArea))
        .frame(maxWidth: .infinity)
        .background(CameraUITheme.panel.opacity(0.96), in: deckShape)
        .overlay {
            deckShape.stroke(Color.white.opacity(0.08), lineWidth: 1)
                .padding(.bottom, -1.5)
                .padding(.horizontal, -1.5)
                .clipShape(deckShape)
                .allowsHitTesting(false)
        }
    }

    private var lutDeckButton: some View {
        Button { model.show(.adjustments) } label: {
            Text("LUT")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.85))
                .frame(width: 44, height: 44)
                .background(CameraUITheme.elevated, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .tactileCap(cornerRadius: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(CameraPressStyle())
        .disabled(!model.canAdjust)
        .accessibilityLabel(L10n.tr("调节"))
        .accessibilityIdentifier("camera.adjustments")
    }
}

private struct LandscapeControlDeck: View {
    var model: CameraUIModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        VStack(spacing: 8) {
            if model.phase == .idle {
                CameraIconButton(symbol: "gearshape", label: L10n.tr("设置")) { model.show(.settings) }
                    .cameraControlRotation(model: model, reduceMotion: reduceMotion)
            } else { Color.clear.frame(height: 44) }
            Spacer(minLength: 0)
            if model.phase == .idle {
                RecipeDial(model: model).padding(.horizontal, 4)
                CaptureModeSwitch(model: model)
            }
            RecordTrigger(model: model).padding(.vertical, 4)
            if model.phase == .idle {
                Button { model.show(.adjustments) } label: {
                    Image(systemName: "slider.horizontal.3").font(.system(size: 18)).frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                        .overlay(alignment: .topTrailing) {
                            if model.isRecipeModified {
                                Circle().fill(CameraUITheme.accent).frame(width: 6, height: 6).offset(x: 2, y: -2)
                            }
                        }
                }
                .buttonStyle(CameraPressStyle())
                .accessibilityLabel(L10n.tr("调节"))
                .accessibilityIdentifier("camera.adjustments")
                .cameraControlRotation(model: model, reduceMotion: reduceMotion)
            } else if model.isDemo && model.preferences.tripodDimming {
                Button { model.receive(.dimmed(true)) } label: {
                    Image(systemName: "moon").font(.system(size: 18)).frame(width: 44, height: 44)
                }
                .buttonStyle(CameraPressStyle())
                .accessibilityLabel(L10n.tr("节能"))
                .accessibilityIdentifier("camera.deck.节能")
                .cameraControlRotation(model: model, reduceMotion: reduceMotion)
            }
            Spacer(minLength: 0)
        }.padding(.vertical, 4).background(CameraUITheme.surface)
    }
}

private struct CaptureModeSwitch: View {
    var model: CameraUIModel
    @Namespace private var capNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            ForEach(CaptureMode.allCases) { mode in
                Button {
                    withAnimation(reduceMotion ? nil : CameraUITheme.detentAnimation) {
                        model.setCaptureMode(mode)
                    }
                } label: {
                    ZStack {
                        if model.captureMode == mode {
                            Capsule()
                                .fill(CameraUITheme.elevated)
                                .overlay { Capsule().stroke(Color.white.opacity(0.08), lineWidth: 0.75) }
                                .matchedGeometryEffect(id: "capture-cap", in: capNamespace)
                                .frame(width: 46, height: 32)
                        }
                        Text(mode == .video ? "VID" : "PHO")
                            .font(.system(size: 11, weight: .semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .foregroundStyle(model.captureMode == mode ? CameraUITheme.text : Color.white.opacity(0.75))
                            .frame(width: 46, height: 32)
                    }
                    .frame(width: 46, height: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(CameraSubtlePressStyle())
                .disabled(!model.canAdjust)
                .accessibilityLabel(mode.localizedTitle)
                .accessibilityAddTraits(model.captureMode == mode ? [.isSelected] : [])
            }
        }
        .padding(.horizontal, 3)
        .background {
            Capsule()
                .fill(CameraUITheme.recessed)
                .frame(height: 38)
        }
        .overlay {
            Capsule()
                .stroke(Color.white.opacity(0.10), lineWidth: 0.75)
                .frame(height: 38)
                .allowsHitTesting(false)
        }
        .gesture(
            DragGesture(minimumDistance: 24)
                .onEnded { value in
                    guard model.canAdjust, abs(value.translation.width) > abs(value.translation.height) else { return }
                    let next: CaptureMode = value.translation.width > 0 ? .photo : .video
                    guard next != model.captureMode else { return }
                    withAnimation(reduceMotion ? nil : CameraUITheme.detentAnimation) {
                        model.setCaptureMode(next)
                    }
                }
        )
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .fixedSize(horizontal: true, vertical: true)
        .accessibilityIdentifier("camera.captureMode")
    }
}

private struct CinemaDimOverlay: View {
    var model: CameraUIModel

    var body: some View {
        ZStack {
            CameraUITheme.surface.opacity(0.8).ignoresSafeArea()
            Button {
                model.wake()
            } label: { Color.clear.contentShape(Rectangle()) }
                .accessibilityLabel(L10n.tr("恢复亮屏"))
            VStack {
                Spacer()
                HStack(spacing: 12) {
                    Text(L10n.tr("三脚架节能监看 · 轻触恢复")).font(.system(size: 12))
                    Button { model.wake(suppress: true) } label: {
                        Image(systemName: "xmark").frame(width: 44, height: 44)
                    }.accessibilityLabel(L10n.tr("本次录制不再自动变暗"))
                }.foregroundStyle(CameraUITheme.muted.opacity(0.7))
                Spacer().frame(height: 32)
            }.allowsHitTesting(true)
        }
        .transition(.opacity)
        .accessibilityIdentifier("camera.dimmed")
    }
}

private struct CameraNotice: View {
    var model: CameraUIModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if let message = model.notice, !model.isDimmed {
                Text(message).font(.system(size: 12)).multilineTextAlignment(.center)
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    .background(CameraUITheme.elevated, in: Capsule())
                    .overlay { Capsule().stroke(CameraUITheme.outline, lineWidth: 0.5) }
                    .padding(.horizontal, 16).allowsHitTesting(false)
                    .accessibilityAddTraits(.updatesFrequently)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
        }
        .animation(reduceMotion ? nil : CameraUITheme.crossfadeAnimation, value: model.notice != nil)
        .task(id: model.notice) {
            guard model.notice != nil else { return }
            let expected = model.notice
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            if model.notice == expected {
                withAnimation(reduceMotion ? nil : CameraUITheme.crossfadeAnimation) {
                    model.notice = nil
                }
            }
        }
    }
}

#Preview("竖屏主页") {
    CameraRootView(model: CameraUIModel(transport: MockCameraTransport(),
                   storageDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("H65-preview-home")),
                   preview: AnyView(MockViewfinderScene()))
}

#Preview("横屏调色") {
    let model = CameraUIModel(transport: MockCameraTransport(),
                             storageDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("H65-preview-color"))
    model.show(.adjustments)
    return CameraRootView(model: model, preview: AnyView(MockViewfinderScene())).frame(width: 852, height: 393)
}
