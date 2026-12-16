import SwiftUI

struct CameraViewfinder: View {
    var model: CameraUIModel
    var landscape: Bool
    var preview: AnyView
    var topOverlayInset: CGFloat = 0
    var bottomOverlayInset: CGFloat = 0
    var lensesExpanded = false
    var dismissLenses: () -> Void = {}
    @GestureState private var compareHeld = false
    @State private var shutterFlash = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var viewfinderAnimationKey: String {
        "\(model.captureMode.rawValue)-\(model.preferences.aspect.rawValue)-\(landscape)"
    }

    private var isS9LutPhoto: Bool {
        !model.isDemo && model.captureMode == .photo &&
        (model.grade.baseID != LUTEntry.noneID || model.grade.lookID != LUTEntry.noneID)
    }

    private var viewfinderAspect: CGFloat {
        if model.preferences.aspect == .xpan {
            return 2.39
        }
        if model.captureMode == .photo {
            if isS9LutPhoto {
                return landscape ? (3.0 / 2.0) : (2.0 / 3.0)
            }
            return landscape ? (4.0 / 3.0) : (3.0 / 4.0)
        }
        return landscape ? (16.0 / 9.0) : (9.0 / 16.0)
    }

    /// Portrait 9:16 starts at the physical top edge. XPAN remains centered in the unobscured window; landscape uses container center.
    private func resolvedCenterY(viewHeight: CGFloat, containerHeight: CGFloat, windowHeight: CGFloat) -> CGFloat {
        if model.preferences.aspect == .xpan && windowHeight >= viewHeight {
            return topOverlayInset + windowHeight / 2
        }
        if !landscape && model.preferences.aspect != .xpan {
            if model.captureMode == .photo {
                if windowHeight >= viewHeight {
                    return topOverlayInset + windowHeight / 2
                }
                return max(viewHeight / 2, topOverlayInset + windowHeight / 2)
            }
            return viewHeight / 2
        }
        return containerHeight / 2
    }

    var body: some View {
        GeometryReader { geometry in
            let aspect = viewfinderAspect
            let width = min(geometry.size.width, geometry.size.height * aspect)
            let height = width / aspect
            let windowHeight = max(0, geometry.size.height - topOverlayInset - bottomOverlayInset)
            let centerY = resolvedCenterY(
                viewHeight: height,
                containerHeight: geometry.size.height,
                windowHeight: windowHeight)
            ZStack {
                CameraUITheme.surface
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
                    if let focus = model.focusPoint {
                        RoundedRectangle(cornerRadius: 2).stroke(CameraUITheme.text, lineWidth: 1)
                            .frame(width: 44, height: 44)
                            .background(Color.black.opacity(0.001))
                            .accessibilityElement(children: .ignore)
                            .accessibilityAddTraits(.isImage)
                            .accessibilityLabel("对焦点")
                            .accessibilityIdentifier("camera.focusPoint")
                            .position(x: CGFloat(focus.x) * width, y: CGFloat(focus.y) * height)
                            .allowsHitTesting(false)
                    }
                    VStack {
                        HStack {
                            if model.isDemo {
                                Text("演示").font(.system(size: 10)).padding(.horizontal, 8).padding(.vertical, 5)
                                    .background(CameraUITheme.surface.opacity(0.85), in: Capsule())
                                    .contextMenu {
                                        ForEach(MonitorThermalState.allCases) { state in
                                            Button(state.rawValue) { model.receive(.thermal(state)) }
                                        }
                                        if model.isRecording {
                                            Button("预览节能监看") { model.receive(.dimmed(true)) }
                                            Button("预览异常停录") { model.receive(.failure("录制已中断，请检查设备状态后重试。")) }
                                        }
                                    }
                            }
                            Spacer()
                            if model.captureMode == .video, model.preferences.histogram,
                               model.isDemo || model.phase == .idle {
                                histogram
                                    .cameraControlRotation(model: model, reduceMotion: reduceMotion)
                            }
                        }.padding(.top, model.preferences.aspect == .xpan ? 0 : topOverlayInset)
                        Spacer()
                        if model.panel == .adjustments {
                            HStack {
                                Spacer()
                                compareControl
                            }
                        }
                    }.padding(12)
                }
                .frame(width: width, height: height).clipped()
                .contentShape(Rectangle())
                .gesture(SpatialTapGesture().onEnded { tap in
                    guard !compareHeld, model.panel != .adjustments else { return }
                    model.focus(at: FocusPoint(x: Double(tap.location.x / max(1, width)), y: Double(tap.location.y / max(1, height))))
                })
                .simultaneousGesture(LongPressGesture(minimumDuration: 0.2)
                    .updating($compareHeld) { value, state, _ in
                        state = value && model.panel == .adjustments
                    })
                .onChange(of: compareHeld) { _, value in model.setComparing(value) }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("camera.viewfinder")
                .position(x: geometry.size.width / 2, y: centerY)
                .animation(
                    reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.86),
                    value: viewfinderAnimationKey)
            }.frame(width: geometry.size.width, height: geometry.size.height)
                .overlay {
                    if lensesExpanded {
                        // Cover the whole viewing surface, including letterbox space.
                        // This tap is consumed before the preview's focus gesture.
                        Color.clear.contentShape(Rectangle())
                            .onTapGesture { dismissLenses() }
                            .accessibilityLabel("收起焦段")
                            .accessibilityAddTraits(.isButton)
                            .accessibilityAction { dismissLenses() }
                            .accessibilityIdentifier("camera.lenses.dismiss")
                    }
                }
                .overlay {
                    Color.black.opacity(shutterFlash ? 1 : 0).allowsHitTesting(false)
                }
        }
        .onChange(of: model.photoFlashCount) { _, count in
            guard count > 0 else { return }
            shutterFlash = true
            Task {
                try? await Task.sleep(for: .milliseconds(120))
                shutterFlash = false
            }
        }
        .onChange(of: scenePhase) { _, value in if value != .active { model.setComparing(false) } }
        .onDisappear { model.setComparing(false) }
    }

    private var compareControl: some View {
        HStack(spacing: 7) {
            Image(systemName: "square.lefthalf.filled")
            Text(model.isComparing ? "原始画面" : "按住对比")
        }.font(.system(size: 12)).padding(.horizontal, 12).frame(minHeight: 44)
            .background(CameraUITheme.panel, in: Capsule())
            .overlay { Capsule().stroke(model.isComparing ? CameraUITheme.text : CameraUITheme.outline, lineWidth: 1) }
            .foregroundStyle(CameraUITheme.text)
            .gesture(DragGesture(minimumDistance: 0)
                .updating($compareHeld) { _, state, _ in state = true })
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(model.isComparing ? "显示调色画面" : "显示原始画面")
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

    private var histogram: some View {
        Canvas { context, size in
            let bins = model.isDemo ? (0..<32).map { index -> Double in
                let x = Double(index) / 31
                return 0.12 + 0.7 * exp(-pow((x - 0.4) * 5, 2)) + 0.25 * exp(-pow((x - 0.8) * 12, 2))
            } : model.telemetry.histogram
            for (index, value) in bins.enumerated() {
                let stride = size.width / CGFloat(max(1, bins.count))
                context.fill(Path(CGRect(x: CGFloat(index) * stride, y: size.height * CGFloat(1 - value),
                                         width: max(0.5, stride - 0.5), height: size.height * CGFloat(value))),
                             with: .color(CameraUITheme.text.opacity(0.65)))
            }
        }.frame(width: 76, height: 32).padding(6).background(CameraUITheme.surface.opacity(0.8))
            .accessibilityLabel(model.isDemo ? "演示亮度直方图" : "亮度直方图")
    }
}

private extension View {
    func cameraControlRotation(model: CameraUIModel, reduceMotion: Bool) -> some View {
        rotationEffect(.degrees(model.controlRotationDegrees))
            .animation(reduceMotion ? nil : .spring(response: 0.30, dampingFraction: 0.82), value: model.deviceOrientation)
    }
}
