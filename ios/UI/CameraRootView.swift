import SwiftUI

/// The preview is injected separately from commands/events. M4 can provide a
/// UIViewRepresentable hosting CAMetalLayer without publishing per-frame state.
struct CameraRootView: View {
    @Bindable var model: CameraUIModel
    var preview: AnyView
    @State private var portraitTopInset: CGFloat = 48
    @State private var portraitBottomInset: CGFloat = 280
    @State private var lensesExpanded = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            CameraUITheme.surface.ignoresSafeArea()
            Group {
                if model.panel == .settings {
                    CameraSettingsView(model: model)
                } else {
                    GeometryReader { geometry in
                        if geometry.size.width > geometry.size.height {
                            landscape(size: geometry.size)
                        } else {
                            portrait(size: geometry.size, topSafeArea: geometry.safeAreaInsets.top,
                                     bottomSafeArea: geometry.safeAreaInsets.bottom)
                        }
                    }
                }
            }.allowsHitTesting(!model.isDimmed)
            if model.isDimmed { CinemaDimOverlay(model: model).zIndex(10) }
        }
        .foregroundStyle(CameraUITheme.text)
        .font(.system(size: 14))
        .tint(CameraUITheme.accent)
        .buttonStyle(CameraPressStyle())
        .preferredColorScheme(.dark)
        .statusBarHidden()
        .animation(reduceMotion ? nil : CameraUITheme.drawerAnimation, value: model.panel)
        .overlay(alignment: .bottom) { CameraNotice(model: model).padding(.bottom, 12) }
        .alert("无法完成操作", isPresented: Binding(
            get: { model.errorMessage != nil && !model.isLUTPickerPresented && !model.showingLUTManager && model.recipeNamePrompt == nil },
            set: { if !$0 && !model.isLUTPickerPresented && !model.showingLUTManager && model.recipeNamePrompt == nil { model.errorMessage = nil } })) {
            Button("好", role: .cancel) { model.errorMessage = nil }
        } message: { Text(model.errorMessage ?? "") }
        .sheet(item: $model.recipeNamePrompt) { prompt in RecipeNameSheet(model: model, prompt: prompt) }
        .sheet(isPresented: $model.showingRecentMovie) {
            if let url = model.lastMovieURL { RecentMovieSheet(url: url, model: model) }
        }
        .background {
            Color.clear.sheet(isPresented: $model.showingLUTManager) {
                LUTLibrarySheet(model: model)
            }
        }
        .onChange(of: scenePhase) { _, phase in model.sceneActive(phase != .background) }
        .onAppear { model.sceneActive(scenePhase != .background) }
        .onDisappear { model.sceneActive(false) }
        .onChange(of: model.panel) { _, panel in if panel != nil { lensesExpanded = false } }
        .onChange(of: model.canAdjust) { _, canAdjust in if !canAdjust { lensesExpanded = false } }
        .onChange(of: model.isSystemOverlayActive) { _, active in if active { lensesExpanded = false } }
        .onChange(of: model.cameraPosition) { _, _ in lensesExpanded = false }
    }

    @ViewBuilder private func portrait(size: CGSize, topSafeArea: CGFloat, bottomSafeArea: CGFloat) -> some View {
        if model.panel == nil {
            ZStack {
                CameraViewfinder(model: model, landscape: false, preview: preview,
                                 topOverlayInset: topSafeArea + portraitTopInset,
                                 bottomOverlayInset: portraitBottomInset + bottomSafeArea,
                                 lensesExpanded: lensesExpanded, dismissLenses: { lensesExpanded = false })
                    // Extend only the preview; the chrome stays in the safe area.
                    .ignoresSafeArea(.container, edges: [.top, .bottom])
                VStack(spacing: 0) {
                    CameraTopBar(model: model).padding(.horizontal, 16).padding(.top, 4)
                        .contentShape(Rectangle())
                        .simultaneousGesture(TapGesture().onEnded { if lensesExpanded { lensesExpanded = false } })
                        .background {
                            GeometryReader { geometry in
                                Color.clear.preference(key: PortraitOverlayHeights.self, value: ["top": geometry.size.height])
                            }
                        }
                    Spacer(minLength: 0).allowsHitTesting(false)
                    VStack(spacing: 0) {
                        if !model.isSystemOverlayActive {
                            ViewfinderQuickControls(model: model, landscape: false, lensesExpanded: $lensesExpanded)
                                .padding(.horizontal, 16).padding(.bottom, 8)
                        }
                        PortraitControlDeck(model: model).padding(.top, 8).padding(.bottom, 12)
                            .contentShape(Rectangle())
                            .simultaneousGesture(TapGesture().onEnded { if lensesExpanded { lensesExpanded = false } })
                    }
                    .background(LinearGradient(colors: [.black.opacity(0.05), .black.opacity(0.8)],
                                               startPoint: .top, endPoint: .bottom))
                    .contentShape(Rectangle()).onTapGesture {}
                    .background {
                        GeometryReader { geometry in
                            Color.clear.preference(key: PortraitOverlayHeights.self, value: ["bottom": geometry.size.height])
                        }
                    }
                }
            }
            .onPreferenceChange(PortraitOverlayHeights.self) { heights in
                if let top = heights["top"] { portraitTopInset = top }
                if let bottom = heights["bottom"] { portraitBottomInset = bottom }
            }
        } else {
            VStack(spacing: 0) {
                CameraTopBar(model: model).padding(.horizontal, 16).padding(.top, 4)
                CameraViewfinder(model: model, landscape: false, preview: preview)
                panel(landscape: false)
                    .frame(height: min(410, max(270, size.height * 0.48)))
                    .overlay(alignment: .top) { Rectangle().fill(CameraUITheme.outline).frame(height: 0.5) }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
    }

    private func landscape(size: CGSize) -> some View {
        HStack(spacing: 0) {
            CameraViewfinder(model: model, landscape: true, preview: preview,
                             lensesExpanded: lensesExpanded, dismissLenses: { lensesExpanded = false })
                .overlay(alignment: .top) {
                    CameraTopBar(model: model, showsSettings: false).padding(.horizontal, 12).padding(.top, 2)
                        .contentShape(Rectangle())
                        .simultaneousGesture(TapGesture().onEnded { if lensesExpanded { lensesExpanded = false } })
                }
                .overlay(alignment: .bottom) {
                    if model.panel == nil && !model.isSystemOverlayActive {
                        VStack(spacing: 2) {
                            HStack {
                                RecipeQuickSwitch(model: model)
                                    .simultaneousGesture(TapGesture().onEnded { if lensesExpanded { lensesExpanded = false } })
                                Spacer()
                            }
                            ViewfinderQuickControls(model: model, landscape: true, lensesExpanded: $lensesExpanded)
                        }.padding(.horizontal, 12).padding(.bottom, 4)
                    }
                }
            Group {
                if model.panel != nil {
                    panel(landscape: true).frame(width: min(310, max(260, size.width * 0.34)))
                } else {
                    LandscapeControlDeck(model: model).frame(width: 112)
                        .contentShape(Rectangle())
                        .simultaneousGesture(TapGesture().onEnded { if lensesExpanded { lensesExpanded = false } })
                }
            }.overlay(alignment: .leading) { Rectangle().fill(CameraUITheme.subtle).frame(width: 0.5) }
        }
    }

    @ViewBuilder private func panel(landscape: Bool) -> some View {
        switch model.panel {
        case .adjustments: AdjustmentPanel(model: model, landscape: landscape)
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

private struct CameraTopBar: View {
    var model: CameraUIModel
    var showsSettings = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        HStack(spacing: 10) {
            if model.isSystemOverlayActive {
                if model.isDemo {
                    Button("系统控制中 · 轻触返回") { model.receive(.systemOverlay(false)) }
                        .font(.system(size: 11)).foregroundStyle(CameraUITheme.muted)
                }
                Spacer()
            } else {
                if model.phase == .idle { FormatReadout(model: model) }
                else { RecordingClock(start: model.recordingStartedAt, phase: model.phase) }
                Spacer(minLength: 6)
                if model.thermal != .nominal {
                    Text(model.thermal == .fair ? "VF 30p ECO" : model.thermal == .serious ? "高温 · 节能监看" : "过热保护")
                        .font(CameraUITheme.mono(9)).foregroundStyle(CameraUITheme.accent).lineLimit(1)
                }
                if model.phase == .idle && model.captureMode == .photo {
                    Button { model.toggleLivePhoto() } label: {
                        Image(systemName: model.preferences.livePhoto ? "livephoto" : "livephoto.slash")
                            .font(.system(size: 16))
                            .foregroundStyle(model.preferences.livePhoto ? CameraUITheme.accent : CameraUITheme.muted)
                            .frame(width: 44, height: 44)
                    }
                    .disabled(!model.canAdjust)
                    .accessibilityLabel("实况照片")
                    .accessibilityAddTraits(model.preferences.livePhoto ? [.isSelected] : [])
                    .cameraControlRotation(model: model, reduceMotion: reduceMotion)
                }
                AudioLevelMeter(frequency: model.thermal.meterFrequency, active: model.phase != .stopping,
                                demo: model.isDemo, telemetry: model.telemetry)
                if model.phase == .idle, model.lastMovieURL != nil {
                    CameraIconButton(symbol: "play.rectangle", label: "最近录像") { model.showingRecentMovie = true }
                        .cameraControlRotation(model: model, reduceMotion: reduceMotion)
                }
                if model.phase == .idle && showsSettings {
                    CameraIconButton(symbol: "gearshape", label: "设置") { model.show(.settings) }
                        .cameraControlRotation(model: model, reduceMotion: reduceMotion)
                }
            }
        }.frame(height: 44)
            .padding(.horizontal, 6)
            .background(CameraUITheme.surface.opacity(0.72), in: RoundedRectangle(cornerRadius: 12))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("camera.topBar")
    }
}

private struct RecipeQuickSwitch: View {
    var model: CameraUIModel
    var body: some View {
        Menu {
            ForEach(model.recipes) { recipe in
                Button { model.applyRecipe(recipe) } label: {
                    if model.selectedRecipeID == recipe.id {
                        Label(recipe.name, systemImage: "checkmark")
                    } else {
                        Text(recipe.name)
                    }
                }.accessibilityIdentifier("camera.recipe.\(recipe.id.uuidString)")
                    .accessibilityAddTraits(model.selectedRecipeID == recipe.id ? [.isSelected] : [])
            }
            Divider()
            Button("打开配方库…") { model.show(.recipes) }
        } label: {
            HStack(spacing: 5) {
                Text(model.recipeName + (model.isRecipeModified ? " ·" : ""))
                    .font(.system(size: 13, weight: .medium)).lineLimit(1)
                if model.canAdjust { Image(systemName: "chevron.up.chevron.down").font(.system(size: 9)) }
                else { Image(systemName: "lock.fill").font(.system(size: 9)) }
            }.frame(minHeight: 44).padding(.horizontal, 10)
                .background(CameraUITheme.surface.opacity(0.85), in: Capsule())
        }.disabled(!model.canAdjust).accessibilityLabel("当前配方，\(model.recipeName)，轻触选择")
            .accessibilityIdentifier("camera.recipeMenu")
    }
}

private struct ViewfinderQuickControls: View {
    var model: CameraUIModel
    var landscape: Bool
    @Binding var lensesExpanded: Bool
    @Namespace private var lensNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 8) {
            lensControl
                .cameraControlRotation(model: model, reduceMotion: reduceMotion)
            Spacer(minLength: 8).frame(height: 44)
                .overlay {
                    if lensesExpanded {
                        Color.clear.contentShape(Rectangle()).onTapGesture { lensesExpanded = false }
                    }
                }
            if landscape {
                ExposureReadout(model: model).fixedSize().layoutPriority(1)
                    .simultaneousGesture(TapGesture().onEnded { if lensesExpanded { lensesExpanded = false } })
            }
            Menu {
                Toggle("直方图", isOn: model.preferenceBinding(\.histogram))
                Toggle("斑马纹", isOn: model.preferenceBinding(\.zebra)).disabled(!model.capabilities.advancedMonitoring)
                Toggle("峰值对焦", isOn: model.preferenceBinding(\.focusPeaking)).disabled(!model.capabilities.advancedMonitoring)
                Toggle("构图网格", isOn: model.preferenceBinding(\.grid))
            } label: {
                Image(systemName: "chart.bar.xaxis").font(.system(size: 17)).frame(width: 44, height: 44)
                    .background(CameraUITheme.surface.opacity(0.9), in: Circle())
                    .overlay { Circle().stroke(CameraUITheme.outline.opacity(0.6), lineWidth: 1) }
            }.disabled(!model.canAdjust).accessibilityLabel("监看辅助")
                .accessibilityIdentifier("camera.monitoring").fixedSize()
                .cameraControlRotation(model: model, reduceMotion: reduceMotion)
            if model.capabilities.supportsFrontCamera {
                Button { model.toggleCameraPosition() } label: {
                    Image(systemName: "arrow.triangle.2.circlepath.camera").font(.system(size: 17))
                        .frame(width: 44, height: 44)
                        .background(CameraUITheme.surface.opacity(0.9), in: Circle())
                        .overlay { Circle().stroke(CameraUITheme.outline.opacity(0.6), lineWidth: 1) }
                }.disabled(!model.canAdjust)
                    .accessibilityIdentifier("camera.switchCamera")
                    .accessibilityLabel(model.cameraPosition == .front ? "切换至后置摄像头" : "切换至前置摄像头")
                    .fixedSize()
                    .cameraControlRotation(model: model, reduceMotion: reduceMotion)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
            .animation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.78), value: lensesExpanded)
    }

    @ViewBuilder private var lensControl: some View {
        if lensesExpanded {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(model.capabilities.lenses) { lens in
                        Button { model.selectLens(lens) } label: {
                            Text("\(lens.focalLengthMM)mm")
                                .font(.system(size: 13, weight: model.lens == lens ? .bold : .medium, design: .monospaced))
                                .frame(minWidth: 44, minHeight: 36)
                                .foregroundStyle(model.lens == lens ? CameraUITheme.accent : CameraUITheme.muted)
                                .background(model.lens == lens ? CameraUITheme.panel : .clear, in: Capsule())
                                .contentShape(Capsule())
                        }.disabled(!model.canAdjust)
                            .accessibilityLabel("\(lens.focalLengthMM) 毫米焦段")
                            .accessibilityIdentifier("camera.lens.\(lens.id)")
                            .accessibilityAddTraits(model.lens == lens ? [.isSelected] : [])
                    }
                }
                .padding(4)
                .contentShape(Rectangle())
                .onTapGesture {} // Consume gaps before the viewfinder's focus gesture.
            }
            // Flexible width yields space to the fixed right-side controls.
            .frame(minWidth: 44, maxWidth: CGFloat(max(1, model.capabilities.lenses.count) * 48 + 4))
            .frame(height: 44)
            .background {
                Capsule().fill(CameraUITheme.surface.opacity(0.9))
                    .overlay { Capsule().stroke(CameraUITheme.outline.opacity(0.6), lineWidth: 1) }
                    .matchedGeometryEffect(id: "lensSurface", in: lensNamespace, anchor: .leading)
            }
            .clipShape(Capsule())
            .contentShape(Capsule())
            .onTapGesture {}
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("camera.lenses")
            .accessibilityLabel("焦段")
            .accessibilityValue("Expanded")
            .accessibilityAction(.escape) { lensesExpanded = false }
            .transition(.opacity)
        } else {
            Button { lensesExpanded = true } label: {
                Text("\(model.lens.focalLengthMM)mm")
                    .font(CameraUITheme.mono(11)).foregroundStyle(CameraUITheme.accent)
                    .frame(width: 44, height: 44)
                    .background {
                        Circle().fill(CameraUITheme.surface.opacity(0.9))
                            .overlay { Circle().stroke(CameraUITheme.outline.opacity(0.6), lineWidth: 1) }
                            .matchedGeometryEffect(id: "lensSurface", in: lensNamespace, anchor: .leading)
                    }
                    .contentShape(Circle())
            }.disabled(!model.canAdjust)
                .accessibilityIdentifier("camera.lenses")
                .accessibilityLabel("焦段，\(model.lens.focalLengthMM)mm")
                .accessibilityValue("Collapsed")
                .accessibilityHint("轻触选择焦段")
                .transition(.opacity)
        }
    }
}

private struct PortraitControlDeck: View {
    var model: CameraUIModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        VStack(spacing: 8) {
            RecipeQuickSwitch(model: model)
            if model.phase == .idle { CaptureModeSwitch(model: model) }
            HStack {
                if model.phase == .idle {
                    deckButton(model: model, reduceMotion: reduceMotion, "配方库", symbol: "square.on.square") { model.show(.recipes) }
                } else { Color.clear.frame(width: 64, height: 44) }
                Spacer()
                RecordTrigger(model: model)
                Spacer()
                if model.phase == .idle {
                    deckButton(model: model, reduceMotion: reduceMotion, "调节", symbol: "slider.horizontal.3") { model.show(.adjustments) }
                } else if model.isDemo && model.preferences.tripodDimming {
                    deckButton(model: model, reduceMotion: reduceMotion, "节能", symbol: "moon") { model.receive(.dimmed(true)) }
                } else { Color.clear.frame(width: 64, height: 44) }
            }.padding(.horizontal, 24)
            ExposureReadout(model: model)
        }
    }
}

private struct LandscapeControlDeck: View {
    var model: CameraUIModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        VStack(spacing: 8) {
            if model.phase == .idle {
                CameraIconButton(symbol: "gearshape", label: "设置") { model.show(.settings) }
                    .cameraControlRotation(model: model, reduceMotion: reduceMotion)
            } else { Color.clear.frame(height: 44) }
            Spacer(minLength: 0)
            if model.phase == .idle {
                deckButton(model: model, reduceMotion: reduceMotion, "配方库", symbol: "square.on.square") { model.show(.recipes) }
                CaptureModeSwitch(model: model)
            }
            RecordTrigger(model: model).padding(.vertical, 4)
            if model.phase == .idle {
                deckButton(model: model, reduceMotion: reduceMotion, "调节", symbol: "slider.horizontal.3") { model.show(.adjustments) }
            } else if model.isDemo && model.preferences.tripodDimming {
                deckButton(model: model, reduceMotion: reduceMotion, "节能", symbol: "moon") { model.receive(.dimmed(true)) }
            }
            Spacer(minLength: 0)
        }.padding(.vertical, 4).background(CameraUITheme.surface)
    }
}

private struct CaptureModeSwitch: View {
    var model: CameraUIModel
    @Namespace private var modeSwitchNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        HStack(spacing: 0) {
            ForEach(CaptureMode.allCases) { mode in
                Button {
                    withAnimation(reduceMotion ? nil : .spring(response: 0.30, dampingFraction: 0.72)) {
                        model.setCaptureMode(mode)
                    }
                } label: {
                    Text(mode.rawValue).font(.system(size: 11, weight: .medium))
                        .foregroundStyle(model.captureMode == mode ? CameraUITheme.text : CameraUITheme.muted)
                        .frame(minWidth: 36, minHeight: 28).padding(.horizontal, 6)
                        .background {
                            if model.captureMode == mode {
                                Capsule().fill(CameraUITheme.panel)
                                    .matchedGeometryEffect(id: "captureModePill", in: modeSwitchNamespace)
                            }
                        }
                }.accessibilityAddTraits(model.captureMode == mode ? [.isSelected] : [])
            }
        }.padding(3).background(CameraUITheme.surface.opacity(0.9), in: Capsule())
            .accessibilityIdentifier("camera.captureMode")
    }
}

private func deckButton(model: CameraUIModel, reduceMotion: Bool, _ title: String, symbol: String,
                        action: @escaping () -> Void) -> some View {
    Button(action: action) {
        VStack(spacing: 5) {
            Image(systemName: symbol).font(.system(size: 18))
            Text(title).font(.system(size: 11))
        }.foregroundStyle(CameraUITheme.muted).frame(width: 64, height: 48).contentShape(Rectangle())
    }.accessibilityLabel(title).accessibilityIdentifier("camera.deck.\(title)")
        .cameraControlRotation(model: model, reduceMotion: reduceMotion)
}

private extension View {
    func cameraControlRotation(model: CameraUIModel, reduceMotion: Bool) -> some View {
        rotationEffect(.degrees(model.controlRotationDegrees))
            .animation(reduceMotion ? nil : .spring(response: 0.30, dampingFraction: 0.82), value: model.deviceOrientation)
    }
}

private struct CinemaDimOverlay: View {
    var model: CameraUIModel
    var body: some View {
        ZStack {
            CameraUITheme.surface.opacity(0.8).ignoresSafeArea()
            Button { model.wake() } label: { Color.clear.contentShape(Rectangle()) }
                .accessibilityLabel("恢复亮屏")
            VStack {
                Spacer()
                HStack(spacing: 12) {
                    Text("三脚架节能监看 · 轻触恢复").font(.system(size: 12))
                    Button { model.wake(suppress: true) } label: {
                        Image(systemName: "xmark").frame(width: 44, height: 44)
                    }.accessibilityLabel("本次录制不再自动变暗")
                }.foregroundStyle(CameraUITheme.muted.opacity(0.7))
                Spacer().frame(height: 32)
            }.allowsHitTesting(true)
        }.accessibilityIdentifier("camera.dimmed")
    }
}

private struct CameraNotice: View {
    var model: CameraUIModel
    var body: some View {
        Group {
            if let message = model.notice, !model.isDimmed {
                Text(message).font(.system(size: 12)).multilineTextAlignment(.center)
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    .background(CameraUITheme.elevated, in: Capsule())
                    .overlay { Capsule().stroke(CameraUITheme.outline, lineWidth: 0.5) }
                    .padding(.horizontal, 16).allowsHitTesting(false)
                    .accessibilityAddTraits(.updatesFrequently)
            }
        }.task(id: model.notice) {
            let expected = model.notice
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            if model.notice == expected { model.notice = nil }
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
