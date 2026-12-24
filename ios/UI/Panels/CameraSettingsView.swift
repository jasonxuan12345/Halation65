import SwiftUI

struct CameraSettingsView: View {
    var model: CameraUIModel
    @State private var resetting = false
    @State private var searchExpanded = false
    @State private var searchText = ""
    @State private var cardsVisible = false
    @State private var showingRecipeLibrary = false
    @State private var activePicker: SettingsPicker?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var normalizedQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    var body: some View {
        ZStack {
            CameraUITheme.surface.ignoresSafeArea()
            VStack(spacing: 0) {
                settingsHeader
                ScrollView {
                    if filteredEmpty {
                        Text("未找到匹配的设置项")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(CameraUITheme.muted)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 48)
                    } else {
                        VStack(alignment: .leading, spacing: 20) {
                            if showsGroup(.videoFormat) { staggered(0.04) { videoFormatCard } }
                            if showsGroup(.assets) { staggered(0.09) { assetsCard } }
                            if showsGroup(.capture) { staggered(0.14) { captureCard } }
                            if showsGroup(.assist) { staggered(0.19) { assistCard } }
                            if showsGroup(.power) { staggered(0.24) { powerCard } }
                            if model.isDemo && showsGroup(.status) { staggered(0.29) { statusCard } }
                            if showsGroup(.reset) { staggered(0.34) { resetFooter } }
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                        .padding(.bottom, 32)
                    }
                }
                .scrollIndicators(.hidden)
            }
        }
        .overlay(alignment: .leading) {
            LinearGradient(colors: [.black.opacity(0.55), .clear], startPoint: .leading, endPoint: .trailing)
                .frame(width: 28)
                .allowsHitTesting(false)
        }
        .disabled(!model.canAdjust)
        .onAppear { revealCards() }
        .confirmationDialog("恢复默认拍摄设置？", isPresented: $resetting, titleVisibility: .visible) {
            Button("恢复默认设置", role: .destructive) { model.resetPreferences() }
        }
        .sheet(item: $activePicker) { picker in
            CinemaSettingsOptionSheet(picker: picker, model: model)
        }
        .sheet(isPresented: $showingRecipeLibrary) {
            RecipeLibraryPanel(model: model, landscape: false) {
                showingRecipeLibrary = false
            }
        }
        .accessibilityIdentifier("panel.settings")
    }

    // MARK: - Header

    private var settingsHeader: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                GlassCircleButton(symbol: "arrow.left", label: "返回取景") { model.show(nil) }
                    .frame(width: 40, height: 40)
                if searchExpanded {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(CameraUITheme.muted)
                        TextField("搜索设置", text: $searchText)
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(CameraUITheme.text)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 40)
                    .background(CameraUITheme.elevated, in: Capsule())
                    .overlay { Capsule().stroke(Color.white.opacity(0.08), lineWidth: 1) }
                } else {
                    Text("设置")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(CameraUITheme.text)
                        .frame(maxWidth: .infinity)
                }
                GlassCircleButton(symbol: searchExpanded ? "xmark" : "magnifyingglass",
                                  label: searchExpanded ? "关闭搜索" : "搜索设置") {
                    withAnimation(reduceMotion ? nil : CameraUITheme.sheetAnimation) {
                        searchExpanded.toggle()
                        if !searchExpanded { searchText = "" }
                    }
                }
                .frame(width: 40, height: 40)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 4)
        }
        .background {
            Rectangle()
                .fill(.ultraThinMaterial)
                .overlay(alignment: .bottom) { Rectangle().fill(CameraUITheme.outline).frame(height: 0.5) }
                .ignoresSafeArea(edges: .top)
        }
    }

    // MARK: - Cards

    private var videoFormatCard: some View {
        settingsCard(title: "视频格式", footer: videoFormatFooter) {
            optionRow(icon: "rectangle.dashed", title: "分辨率", value: model.preferences.resolution,
                      keywords: ["分辨率", "视频"]) {
                activePicker = .resolution
            }
            optionRow(icon: "gauge.with.dots.needle.33percent", title: "帧率",
                      value: "\(model.preferences.frameRate) fps", keywords: ["帧率", "fps"]) {
                activePicker = .frameRate
            }
            optionRow(icon: "sparkles.rectangle.stack", title: "画质模式", value: model.qualityPreset.rawValue,
                      keywords: ["画质", "预设"]) {
                activePicker = .quality
            }
            optionRow(icon: "aspectratio", title: "取景画幅", value: model.preferences.aspect.rawValue,
                      keywords: ["画幅", "xpan", "取景"]) {
                activePicker = .aspect
            }
        }
    }

    @ViewBuilder private var videoFormatFooter: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("XPAN 仅改变取景遮罩，不改变成片裁切。")
            if model.isDemo { Text("当前为界面演示，视频选项不代表设备实际支持的录制能力。") }
        }
    }

    private var assetsCard: some View {
        settingsCard(title: "素材与预设") {
            navigationRow(icon: "cube.transparent", title: "管理 LUT",
                            detail: "\(model.importedLUTs.count)", keywords: ["lut", "素材"]) {
                model.showingLUTManager = true
            }
            navigationRow(icon: "slider.horizontal.3", title: "管理预设",
                            detail: "\(model.recipes.count)", keywords: ["预设", "recipe"],
                            accessibilityIdentifier: "settings.manageRecipes") {
                showingRecipeLibrary = true
            }
        }
    }

    private var captureCard: some View {
        settingsCard(title: "拍摄与影像", footer: captureMirrorFooter) {
            toggleRow(icon: "arrow.left.and.right.righttriangle.left.righttriangle.right",
                      title: "前置成片镜像", keywords: ["镜像", "前置"],
                      isOn: Binding(
                        get: { model.preferences.frontCameraMirror },
                        set: { model.setPreference(\.frontCameraMirror, $0) }
                      ))
            toggleRow(icon: "thermometer.sun", title: "自研电影白平衡", keywords: ["白平衡", "awb"],
                      isOn: model.preferenceBinding(\.cinemaAWB))
            toggleRow(icon: "person.crop.circle", title: "人脸优先测光", keywords: ["人脸", "测光"],
                      isOn: model.preferenceBinding(\.facePriorityAE))
            stabilizationRow
        }
    }

    private var stabilizationRow: some View {
        VStack(alignment: .leading, spacing: 0) {
            optionRow(icon: "hand.raised", title: "视频防抖", value: model.preferences.stabilizationMode.rawValue,
                      keywords: ["防抖", "稳定"]) {
                activePicker = .stabilization
            }
            if model.activeStabilizationMode != model.preferences.stabilizationMode {
                Text("实际生效：\(model.activeStabilizationMode.rawValue)")
                    .font(.system(size: 12))
                    .foregroundStyle(CameraUITheme.muted)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
            }
        }
    }

    private var captureMirrorFooter: some View {
        Text("前置预览始终水平镜像；开启「前置成片镜像」后，拍下的照片、实况照片和视频也会水平镜像。")
    }

    private var assistCard: some View {
        settingsCard(title: "辅助与声音") {
            toggleRow(icon: "grid", title: "构图网格", keywords: ["网格"],
                      isOn: model.preferenceBinding(\.grid))
            toggleRow(icon: "chart.bar", title: "直方图", keywords: ["直方图"],
                      isOn: model.preferenceBinding(\.histogram))
            toggleRow(icon: "camera.metering.center.weighted", title: "取景曝光读数", keywords: ["曝光", "读数"],
                      isOn: model.preferenceBinding(\.exposureOverlay), switchIdentifier: "settings.exposureOverlay")
            toggleRow(icon: "waveform", title: "录制声音", keywords: ["声音", "音频"],
                      isOn: Binding(get: { model.audioRecordingEnabled }, set: { model.setAudioRecording($0) }))
            toggleRow(icon: "iphone.radiowaves.left.and.right", title: "刻度触觉反馈", keywords: ["触觉", "haptic"],
                      isOn: model.preferenceBinding(\.haptics))
            optionRow(icon: "app", title: "应用图标", value: model.preferences.appIcon.rawValue,
                      keywords: ["图标", "app"]) {
                activePicker = .appIcon
            }
            if model.capabilities.advancedMonitoring {
                toggleRow(icon: "lines.measurement.horizontal", title: "斑马纹", keywords: ["斑马"],
                          isOn: model.preferenceBinding(\.zebra))
                toggleRow(icon: "scope", title: "峰值对焦", keywords: ["对焦", "峰值"],
                          isOn: model.preferenceBinding(\.focusPeaking))
            }
        }
    }

    private var powerCard: some View {
        settingsCard(title: "电源与防闪烁") {
            optionRow(icon: "bolt", title: "防闪烁频率",
                      value: "\(model.preferences.mainsFrequency) Hz", keywords: ["防闪烁", "频闪"]) {
                activePicker = .mainsFrequency
            }
            toggleRow(icon: "moon.zzz", title: "三脚架节能监看", keywords: ["三脚架", "节能"],
                      isOn: model.preferenceBinding(\.tripodDimming))
        }
    }

    private var statusCard: some View {
        settingsCard(title: "状态预览", footer: statusFooter) {
            optionRow(icon: "thermometer.medium", title: "设备温度", value: model.thermal.rawValue,
                      keywords: ["温度", "发热"]) {
                activePicker = .thermal
            }
            toggleRow(icon: "rectangle.inset.filled", title: "系统控制浮层", keywords: ["系统", "浮层"],
                      isOn: Binding(get: { model.isSystemOverlayActive },
                                    set: { model.receive(.systemOverlay($0)) }))
        }
    }

    private var statusFooter: some View {
        Text("这些选项用于预览温度提示和控件避让，实际拍摄时由设备状态驱动。")
    }

    private var resetFooter: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button { resetting = true } label: {
                Text("恢复默认拍摄设置")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(CameraUITheme.record)
                    .frame(maxWidth: .infinity, minHeight: 52)
            }
            .buttonStyle(CameraPressStyle())
            VStack(alignment: .leading, spacing: 8) {
                Text("Halation65 · v1.0")
                Text("预设和导入的 LUT 会保留。")
            }
            .font(.system(size: 12))
            .foregroundStyle(CameraUITheme.muted)
            .padding(.bottom, 8)
        }
    }

    // MARK: - Row builders

    private func settingsCard<Content: View>(
        title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(CameraUITheme.muted)
                .padding(.leading, 8)
            VStack(spacing: 0) { content() }
                .background(CameraUITheme.panel, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .stroke(Color.white.opacity(0.06), lineWidth: 1)
                }
        }
    }

    private func settingsCard<Footer: View, Content: View>(
        title: String,
        footer: Footer,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(CameraUITheme.muted)
                .padding(.leading, 8)
            VStack(spacing: 0) { content() }
                .background(CameraUITheme.panel, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .stroke(Color.white.opacity(0.06), lineWidth: 1)
                }
            footer
                .font(.system(size: 12))
                .foregroundStyle(CameraUITheme.muted)
                .padding(.horizontal, 8)
        }
    }

    private func staggered<C: View>(_ delay: Double, @ViewBuilder content: () -> C) -> some View {
        content()
            .opacity(cardsVisible ? 1 : 0)
            .offset(y: cardsVisible ? 0 : 12)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.22).delay(delay), value: cardsVisible)
    }

    private func optionRow(icon: String, title: String, value: String, keywords: [String], action: @escaping () -> Void) -> some View {
        rowShell(icon: icon, title: title, keywords: keywords) {
            Button(action: action) {
                HStack(spacing: 8) {
                    Text(value)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(CameraUITheme.muted)
                        .lineLimit(1)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(CameraUITheme.muted.opacity(0.7))
                }
            }
            .buttonStyle(CameraPressStyle())
        }
    }

    @ViewBuilder private func navigationRow(
        icon: String, title: String, detail: String, keywords: [String],
        accessibilityIdentifier: String? = nil, action: @escaping () -> Void
    ) -> some View {
        rowShell(icon: icon, title: title, keywords: keywords) {
            if let accessibilityIdentifier {
                Button(action: action) {
                    HStack(spacing: 8) {
                        Text(detail)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(CameraUITheme.muted)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(CameraUITheme.muted.opacity(0.7))
                    }
                }
                .buttonStyle(CameraPressStyle())
                .accessibilityIdentifier(accessibilityIdentifier)
            } else {
                Button(action: action) {
                    HStack(spacing: 8) {
                        Text(detail)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(CameraUITheme.muted)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(CameraUITheme.muted.opacity(0.7))
                    }
                }
                .buttonStyle(CameraPressStyle())
            }
        }
    }

    private func toggleRow(icon: String, title: String, keywords: [String], isOn: Binding<Bool>, switchIdentifier: String? = nil) -> some View {
        rowShell(icon: icon, title: title, keywords: keywords) {
            if let switchIdentifier {
                Toggle("", isOn: isOn)
                    .labelsHidden()
                    .toggleStyle(CinemaSwitchToggleStyle())
                    .accessibilityIdentifier(switchIdentifier)
            } else {
                Toggle("", isOn: isOn)
                    .labelsHidden()
                    .toggleStyle(CinemaSwitchToggleStyle())
            }
        }
    }

    private func rowShell<Trailing: View>(
        icon: String, title: String, keywords: [String],
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        let hidden = !matchesSearch(title: title, keywords: keywords)
        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 20, weight: .regular))
                    .foregroundStyle(Color.white.opacity(0.75))
                    .frame(width: 28)
                Text(title)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(CameraUITheme.text)
                Spacer(minLength: 8)
                trailing()
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 52)
            Rectangle().fill(CameraUITheme.outline).frame(height: 0.5)
        }
        .opacity(hidden ? 0 : 1)
        .frame(height: hidden ? 0 : nil)
        .clipped()
        .allowsHitTesting(!hidden)
    }

    // MARK: - Search

    private enum SettingsGroup {
        case videoFormat, assets, capture, assist, power, status, reset
    }

    private var filteredEmpty: Bool {
        guard !normalizedQuery.isEmpty else { return false }
        return !showsGroup(.videoFormat) && !showsGroup(.assets) && !showsGroup(.capture)
            && !showsGroup(.assist) && !showsGroup(.power)
            && !(model.isDemo && showsGroup(.status)) && !showsGroup(.reset)
    }

    private func showsGroup(_ group: SettingsGroup) -> Bool {
        guard !normalizedQuery.isEmpty else { return true }
        switch group {
        case .videoFormat:
            return matchesSearch(title: "视频格式", keywords: ["分辨率", "帧率", "画质", "画幅"])
        case .assets:
            return matchesSearch(title: "素材与预设", keywords: ["lut", "预设", "管理"])
        case .capture:
            return matchesSearch(title: "拍摄与影像", keywords: ["镜像", "白平衡", "人脸", "防抖"])
        case .assist:
            return matchesSearch(title: "辅助与声音", keywords: ["网格", "直方图", "曝光", "声音", "触觉", "图标", "斑马", "对焦"])
        case .power:
            return matchesSearch(title: "电源与防闪烁", keywords: ["防闪烁", "三脚架", "节能"])
        case .status:
            return matchesSearch(title: "状态预览", keywords: ["温度", "系统", "浮层"])
        case .reset:
            return matchesSearch(title: "恢复默认拍摄设置", keywords: ["恢复", "默认", "版本"])
        }
    }

    private func matchesSearch(title: String, keywords: [String]) -> Bool {
        guard !normalizedQuery.isEmpty else { return true }
        let haystack = ([title] + keywords).joined(separator: " ").lowercased()
        return haystack.contains(normalizedQuery)
    }

    private func revealCards() {
        guard !cardsVisible else { return }
        withAnimation(reduceMotion ? nil : CameraUITheme.sheetAnimation) { cardsVisible = true }
    }
}

// MARK: - Option sheet

private enum SettingsPicker: String, Identifiable {
    case resolution, frameRate, quality, aspect, stabilization, appIcon, mainsFrequency, thermal
    var id: String { rawValue }
}

private struct CinemaSettingsOptionSheet: View {
    var picker: SettingsPicker
    var model: CameraUIModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            Capsule()
                .fill(CameraUITheme.muted.opacity(0.45))
                .frame(width: 40, height: 4)
                .padding(.top, 10)
            Text(sheetTitle)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(CameraUITheme.text)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
            ScrollView {
                VStack(spacing: 0) {
                    switch picker {
                    case .resolution: resolutionOptions
                    case .frameRate: frameRateOptions
                    case .quality: qualityOptions
                    case .aspect: aspectOptions
                    case .stabilization: stabilizationOptions
                    case .appIcon: appIconOptions
                    case .mainsFrequency: mainsOptions
                    case .thermal: thermalOptions
                    }
                }
                .padding(8)
                .background(CameraUITheme.recessed, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .padding(.horizontal, 16)
            }
            .scrollIndicators(.hidden)
        }
        .padding(.bottom, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(CameraUITheme.panel)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.hidden)
        .presentationCornerRadius(28)
    }

    private var sheetTitle: String {
        switch picker {
        case .resolution: "分辨率"
        case .frameRate: "帧率"
        case .quality: "画质模式"
        case .aspect: "取景画幅"
        case .stabilization: "视频防抖"
        case .appIcon: "应用图标"
        case .mainsFrequency: "防闪烁频率"
        case .thermal: "设备温度"
        }
    }

    private func optionButton(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(CameraUITheme.text)
                Spacer()
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(CameraUITheme.record)
                }
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(CameraPressStyle())
    }

    private var resolutionOptions: some View {
        ForEach(model.capabilities.resolutions, id: \.self) { value in
            optionButton(title: value, selected: model.preferences.resolution == value) {
                model.setPreference(\.resolution, value)
                dismiss()
            }
        }
    }

    private var frameRateOptions: some View {
        ForEach(model.capabilities.frameRates, id: \.self) { value in
            optionButton(title: "\(value) fps", selected: model.preferences.frameRate == value) {
                model.setPreference(\.frameRate, value)
                dismiss()
            }
        }
    }

    private var qualityOptions: some View {
        ForEach(model.availableQualityPresets) { preset in
            optionButton(title: preset.rawValue, selected: model.qualityPreset == preset) {
                model.setQualityPreset(preset)
                dismiss()
            }
        }
    }

    private var aspectOptions: some View {
        ForEach(ViewfinderAspect.allCases) { aspect in
            optionButton(title: aspect.rawValue, selected: model.preferences.aspect == aspect) {
                model.setPreference(\.aspect, aspect)
                dismiss()
            }
        }
    }

    private var stabilizationOptions: some View {
        ForEach(VideoStabilizationModeOption.allCases) { mode in
            optionButton(title: mode.rawValue, selected: model.preferences.stabilizationMode == mode) {
                model.setPreference(\.stabilizationMode, mode)
                dismiss()
            }
        }
    }

    private var appIconOptions: some View {
        ForEach(AppIconStyle.allCases) { style in
            optionButton(title: style.rawValue, selected: model.preferences.appIcon == style) {
                model.setAppIcon(style)
                dismiss()
            }
        }
    }

    @ViewBuilder private var mainsOptions: some View {
        optionButton(title: "50 Hz", selected: model.preferences.mainsFrequency == 50) {
            model.setPreference(\.mainsFrequency, 50)
            dismiss()
        }
        optionButton(title: "60 Hz", selected: model.preferences.mainsFrequency == 60) {
            model.setPreference(\.mainsFrequency, 60)
            dismiss()
        }
    }

    private var thermalOptions: some View {
        ForEach(MonitorThermalState.allCases) { state in
            optionButton(title: state.rawValue, selected: model.thermal == state) {
                model.receive(.thermal(state))
                dismiss()
            }
        }
    }
}
