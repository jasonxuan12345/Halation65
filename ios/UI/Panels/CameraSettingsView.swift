import SwiftUI

struct CameraSettingsView: View {
    var model: CameraUIModel
    @State private var resetting = false
    @State private var query = ""
    @State private var showingRecipeLibrary = false
    @State private var activePicker: SettingsPicker?
    @Environment(AppLanguageManager.self) private var languageManager

    private var normalizedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    var body: some View {
        List {
            if filteredEmpty {
                ContentUnavailableView.search(text: query)
                    .listRowBackground(Color.clear)
            } else {
                if showsGroup(.videoFormat) { videoFormatSection }
                if showsGroup(.assets) { assetsSection }
                if showsGroup(.capture) { captureSection }
                if showsGroup(.assist) { assistSection }
                if showsGroup(.power) { powerSection }
                if model.isDemo && showsGroup(.status) { statusSection }
                if showsGroup(.reset) { resetSection }
            }
        }
        .listStyle(.insetGrouped)
        .buttonStyle(.automatic)
        .scrollContentBackground(.hidden)
        .background(CameraUITheme.surface)
        .tint(CameraUITheme.record)
        .navigationTitle(L10n.tr("设置"))
        .navigationBarTitleDisplayMode(.large)
        .toolbar(.visible, for: .navigationBar)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .automatic), prompt: L10n.tr("搜索设置"))
        .disabled(!model.canAdjust)
        .confirmationDialog(L10n.tr("恢复默认拍摄设置？"), isPresented: $resetting, titleVisibility: .visible) {
            Button(L10n.tr("恢复默认设置"), role: .destructive) { model.resetPreferences() }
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

    // MARK: - Sections

    private var videoFormatSection: some View {
        Section {
            if rowVisible(L10n.tr("分辨率"), [L10n.tr("分辨率"), L10n.tr("视频")], group: .videoFormat) {
                optionRow(icon: "rectangle.dashed", title: L10n.tr("分辨率"), value: model.preferences.resolution) {
                    activePicker = .resolution
                }
            }
            if rowVisible(L10n.tr("帧率"), [L10n.tr("帧率"), "fps"], group: .videoFormat) {
                optionRow(icon: "gauge.with.dots.needle.33percent", title: L10n.tr("帧率"),
                          value: "\(model.preferences.frameRate) fps") {
                    activePicker = .frameRate
                }
            }
            if rowVisible(L10n.tr("画质模式"), [L10n.tr("画质"), L10n.tr("预设"), "quality"], group: .videoFormat) {
                optionRow(icon: "sparkles.rectangle.stack", title: L10n.tr("画质模式"), value: model.qualityPreset.localizedTitle) {
                    activePicker = .quality
                }
            }
            if rowVisible(L10n.tr("取景画幅"), [L10n.tr("画幅"), "xpan", L10n.tr("取景"), "aspect"], group: .videoFormat) {
                optionRow(icon: "aspectratio", title: L10n.tr("取景画幅"), value: model.preferences.aspect.localizedTitle) {
                    activePicker = .aspect
                }
            }
        } header: {
            Text(L10n.tr("视频格式"))
        } footer: {
            videoFormatFooter
        }
    }

    @ViewBuilder private var videoFormatFooter: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L10n.tr("XPAN 仅改变取景遮罩，不改变成片裁切。"))
            if model.isDemo { Text(L10n.tr("当前为界面演示，视频选项不代表设备实际支持的录制能力。")) }
        }
    }

    private var assetsSection: some View {
        Section(L10n.tr("素材与预设")) {
            if rowVisible(L10n.tr("管理 LUT"), ["lut", L10n.tr("素材")], group: .assets) {
                NavigationLink {
                    LUTLibrarySheet(model: model, embeddedInNavigation: true)
                } label: {
                    HStack {
                        Label {
                            Text(L10n.tr("管理 LUT"))
                                .foregroundStyle(CameraUITheme.text)
                        } icon: {
                            Image(systemName: "cube.transparent")
                                .foregroundStyle(CameraUITheme.record)
                        }
                        Spacer()
                        Text("\(model.importedLUTs.count)")
                            .foregroundStyle(CameraUITheme.muted)
                    }
                }
            }
            if rowVisible(L10n.tr("管理预设"), [L10n.tr("预设"), "recipe"], group: .assets) {
                Button {
                    showingRecipeLibrary = true
                } label: {
                    HStack {
                        Label {
                            Text(L10n.tr("管理预设"))
                                .foregroundStyle(CameraUITheme.text)
                        } icon: {
                            Image(systemName: "slider.horizontal.3")
                                .foregroundStyle(CameraUITheme.record)
                        }
                        Spacer()
                        Text("\(model.recipes.count)")
                            .foregroundStyle(CameraUITheme.muted)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(CameraUITheme.muted.opacity(0.7))
                    }
                }
                .accessibilityIdentifier("settings.manageRecipes")
            }
        }
    }

    private var captureSection: some View {
        Section {
            if rowVisible(L10n.tr("前置成片镜像"), [L10n.tr("镜像"), L10n.tr("前置")], group: .capture) {
                Toggle(isOn: Binding(
                    get: { model.preferences.frontCameraMirror },
                    set: { model.setPreference(\.frontCameraMirror, $0) }
                )) {
                    Label(L10n.tr("前置成片镜像"), systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                }
            }
            if rowVisible(L10n.tr("自研电影白平衡"), [L10n.tr("白平衡"), "awb"], group: .capture) {
                Toggle(isOn: model.preferenceBinding(\.cinemaAWB)) {
                    Label(L10n.tr("自研电影白平衡"), systemImage: "thermometer.sun")
                }
            }
            if rowVisible(L10n.tr("人脸优先测光"), [L10n.tr("人脸"), L10n.tr("测光")], group: .capture) {
                Toggle(isOn: model.preferenceBinding(\.facePriorityAE)) {
                    Label(L10n.tr("人脸优先测光"), systemImage: "person.crop.circle")
                }
            }
            if rowVisible(L10n.tr("视频防抖"), [L10n.tr("防抖"), L10n.tr("稳定"), "stabilization"], group: .capture) {
                optionRow(icon: "hand.raised", title: L10n.tr("视频防抖"), value: model.preferences.stabilizationMode.localizedTitle) {
                    activePicker = .stabilization
                }
                if model.activeStabilizationMode != model.preferences.stabilizationMode {
                    Text(L10n.tr("实际生效：%@", model.activeStabilizationMode.localizedTitle))
                        .font(.footnote)
                        .foregroundStyle(CameraUITheme.muted)
                }
            }
            if !model.isDemoTransport && rowVisible(L10n.tr("一键曝光诊断"), [L10n.tr("曝光"), L10n.tr("诊断")], group: .capture) {
                Button {
                    model.show(nil)
                    model.startExposureDiagnostic()
                } label: {
                    HStack(spacing: 12) {
                        Label {
                            Text(L10n.tr("一键曝光诊断"))
                                .foregroundStyle(CameraUITheme.text)
                        } icon: {
                            Image(systemName: "camera.metering.matrix")
                                .foregroundStyle(CameraUITheme.record)
                        }
                        Spacer()
                    }
                }
                .accessibilityIdentifier("settings.exposureDiagnostic")
            }
        } header: {
            Text(L10n.tr("拍摄与影像"))
        } footer: {
            captureMirrorFooter
        }
    }

    private var captureMirrorFooter: some View {
        Text(L10n.tr("前置预览始终水平镜像；开启「前置成片镜像」后，拍下的照片、实况照片和视频也会水平镜像。"))
    }

    private var assistSection: some View {
        Section(L10n.tr("辅助与声音")) {
            if rowVisible(L10n.tr("构图网格"), [L10n.tr("网格")], group: .assist) {
                Toggle(isOn: model.preferenceBinding(\.grid)) {
                    Label(L10n.tr("构图网格"), systemImage: "grid")
                }
            }
            if rowVisible(L10n.tr("直方图"), [L10n.tr("直方图")], group: .assist) {
                Toggle(isOn: model.preferenceBinding(\.histogram)) {
                    Label(L10n.tr("直方图"), systemImage: "chart.bar")
                }
            }
            if rowVisible(L10n.tr("取景曝光读数"), [L10n.tr("曝光"), L10n.tr("读数")], group: .assist) {
                Toggle(isOn: model.preferenceBinding(\.exposureOverlay)) {
                    Label(L10n.tr("取景曝光读数"), systemImage: "camera.metering.center.weighted")
                }
                .accessibilityIdentifier("settings.exposureOverlay")
            }
            if rowVisible(L10n.tr("录制声音"), [L10n.tr("声音"), L10n.tr("音频")], group: .assist) {
                Toggle(isOn: Binding(get: { model.audioRecordingEnabled }, set: { model.setAudioRecording($0) })) {
                    Label(L10n.tr("录制声音"), systemImage: "waveform")
                }
            }
            if rowVisible(L10n.tr("刻度触觉反馈"), [L10n.tr("触觉"), "haptic"], group: .assist) {
                Toggle(isOn: model.preferenceBinding(\.haptics)) {
                    Label(L10n.tr("刻度触觉反馈"), systemImage: "iphone.radiowaves.left.and.right")
                }
            }
            if rowVisible(L10n.tr("lang.title"), [L10n.tr("语言"), "language", "english", "中文"], group: .assist) {
                optionRow(icon: "globe", title: L10n.tr("lang.title"), value: languageManager.language.nativeDisplayName) {
                    activePicker = .language
                }
            }
            if rowVisible(L10n.tr("应用图标"), [L10n.tr("图标"), "app", "icon"], group: .assist) {
                optionRow(icon: "app", title: L10n.tr("应用图标"), value: model.preferences.appIcon.localizedTitle) {
                    activePicker = .appIcon
                }
            }
            if model.capabilities.advancedMonitoring {
                if rowVisible(L10n.tr("斑马纹"), [L10n.tr("斑马")], group: .assist) {
                    Toggle(isOn: model.preferenceBinding(\.zebra)) {
                        Label(L10n.tr("斑马纹"), systemImage: "lines.measurement.horizontal")
                    }
                }
                if rowVisible(L10n.tr("峰值对焦"), [L10n.tr("对焦"), L10n.tr("峰值")], group: .assist) {
                    Toggle(isOn: model.preferenceBinding(\.focusPeaking)) {
                        Label(L10n.tr("峰值对焦"), systemImage: "scope")
                    }
                }
            }
        }
    }

    private var powerSection: some View {
        Section(L10n.tr("电源与防闪烁")) {
            if rowVisible(L10n.tr("防闪烁频率"), [L10n.tr("防闪烁"), L10n.tr("频闪")], group: .power) {
                optionRow(icon: "bolt", title: L10n.tr("防闪烁频率"),
                          value: "\(model.preferences.mainsFrequency) Hz") {
                    activePicker = .mainsFrequency
                }
            }
            if rowVisible(L10n.tr("三脚架节能监看"), [L10n.tr("三脚架"), L10n.tr("节能")], group: .power) {
                Toggle(isOn: model.preferenceBinding(\.tripodDimming)) {
                    Label(L10n.tr("三脚架节能监看"), systemImage: "moon.zzz")
                }
            }
        }
    }

    private var statusSection: some View {
        Section(L10n.tr("状态预览")) {
            if rowVisible(L10n.tr("设备温度"), [L10n.tr("温度"), L10n.tr("发热")], group: .status) {
                optionRow(icon: "thermometer.medium", title: L10n.tr("设备温度"), value: model.thermal.localizedTitle) {
                    activePicker = .thermal
                }
            }
            if rowVisible(L10n.tr("系统控制浮层"), [L10n.tr("系统"), L10n.tr("浮层")], group: .status) {
                Toggle(isOn: Binding(get: { model.isSystemOverlayActive },
                                     set: { model.receive(.systemOverlay($0)) })) {
                    Label(L10n.tr("系统控制浮层"), systemImage: "rectangle.inset.filled")
                }
            }
        }
    }

    private var resetSection: some View {
        Section {
            Button(L10n.tr("恢复默认拍摄设置"), role: .destructive) {
                resetting = true
            }
        }
    }

    // MARK: - Row builders

    private func optionRow(icon: String, title: String, value: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Label {
                    Text(title)
                        .foregroundStyle(CameraUITheme.text)
                } icon: {
                    Image(systemName: icon)
                        .foregroundStyle(CameraUITheme.record)
                }
                Spacer()
                Text(value)
                    .foregroundStyle(CameraUITheme.muted)
                    .lineLimit(1)
            }
        }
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
        if matchesSearch(title: groupTitle(group), keywords: groupKeywords(group)) { return true }
        return groupRows(group).contains { matchesSearch(title: $0.title, keywords: $0.keywords) }
    }

    private func rowVisible(_ title: String, _ keywords: [String], group: SettingsGroup) -> Bool {
        guard !normalizedQuery.isEmpty else { return true }
        if matchesSearch(title: groupTitle(group), keywords: groupKeywords(group)) { return true }
        return matchesSearch(title: title, keywords: keywords)
    }

    private func groupTitle(_ group: SettingsGroup) -> String {
        switch group {
        case .videoFormat: L10n.tr("视频格式")
        case .assets: L10n.tr("素材与预设")
        case .capture: L10n.tr("拍摄与影像")
        case .assist: L10n.tr("辅助与声音")
        case .power: L10n.tr("电源与防闪烁")
        case .status: L10n.tr("状态预览")
        case .reset: L10n.tr("恢复默认拍摄设置")
        }
    }

    private func groupKeywords(_ group: SettingsGroup) -> [String] {
        switch group {
        case .videoFormat:
            return [L10n.tr("分辨率"), L10n.tr("帧率"), L10n.tr("画质"), L10n.tr("画幅")]
        case .assets:
            return ["lut", L10n.tr("预设"), L10n.tr("管理")]
        case .capture:
            var words = [L10n.tr("镜像"), L10n.tr("白平衡"), L10n.tr("人脸"), L10n.tr("防抖")]
            if !model.isDemoTransport {
                words.append(contentsOf: [L10n.tr("曝光"), L10n.tr("诊断")])
            }
            return words
        case .assist:
            var words = [L10n.tr("网格"), L10n.tr("直方图"), L10n.tr("曝光"), L10n.tr("声音"), L10n.tr("触觉"), L10n.tr("图标")]
            if model.capabilities.advancedMonitoring {
                words.append(contentsOf: [L10n.tr("斑马"), L10n.tr("对焦")])
            }
            return words
        case .power:
            return [L10n.tr("防闪烁"), L10n.tr("三脚架"), L10n.tr("节能")]
        case .status:
            return [L10n.tr("温度"), L10n.tr("系统"), L10n.tr("浮层")]
        case .reset:
            return [L10n.tr("恢复"), L10n.tr("默认")]
        }
    }

    private func groupRows(_ group: SettingsGroup) -> [(title: String, keywords: [String])] {
        switch group {
        case .videoFormat:
            return [
                (L10n.tr("分辨率"), [L10n.tr("分辨率"), L10n.tr("视频")]),
                (L10n.tr("帧率"), [L10n.tr("帧率"), "fps"]),
                (L10n.tr("画质模式"), [L10n.tr("画质"), L10n.tr("预设"), "quality"]),
                (L10n.tr("取景画幅"), [L10n.tr("画幅"), "xpan", L10n.tr("取景"), "aspect"]),
            ]
        case .assets:
            return [
                (L10n.tr("管理 LUT"), ["lut", L10n.tr("素材")]),
                (L10n.tr("管理预设"), [L10n.tr("预设"), "recipe"]),
            ]
        case .capture:
            var rows: [(title: String, keywords: [String])] = [
                (L10n.tr("前置成片镜像"), [L10n.tr("镜像"), L10n.tr("前置")]),
                (L10n.tr("自研电影白平衡"), [L10n.tr("白平衡"), "awb"]),
                (L10n.tr("人脸优先测光"), [L10n.tr("人脸"), L10n.tr("测光")]),
                (L10n.tr("视频防抖"), [L10n.tr("防抖"), L10n.tr("稳定"), "stabilization"]),
            ]
            if !model.isDemoTransport {
                rows.append((L10n.tr("一键曝光诊断"), [L10n.tr("曝光"), L10n.tr("诊断")]))
            }
            return rows
        case .assist:
            var rows: [(title: String, keywords: [String])] = [
                (L10n.tr("构图网格"), [L10n.tr("网格")]),
                (L10n.tr("直方图"), [L10n.tr("直方图")]),
                (L10n.tr("取景曝光读数"), [L10n.tr("曝光"), L10n.tr("读数")]),
                (L10n.tr("录制声音"), [L10n.tr("声音"), L10n.tr("音频")]),
                (L10n.tr("刻度触觉反馈"), [L10n.tr("触觉"), "haptic"]),
                (L10n.tr("lang.title"), [L10n.tr("语言"), "language", "english", "中文"]),
                (L10n.tr("应用图标"), [L10n.tr("图标"), "app", "icon"]),
            ]
            if model.capabilities.advancedMonitoring {
                rows.append((L10n.tr("斑马纹"), [L10n.tr("斑马")]))
                rows.append((L10n.tr("峰值对焦"), [L10n.tr("对焦"), L10n.tr("峰值")]))
            }
            return rows
        case .power:
            return [
                (L10n.tr("防闪烁频率"), [L10n.tr("防闪烁"), L10n.tr("频闪")]),
                (L10n.tr("三脚架节能监看"), [L10n.tr("三脚架"), L10n.tr("节能")]),
            ]
        case .status:
            return [
                (L10n.tr("设备温度"), [L10n.tr("温度"), L10n.tr("发热")]),
                (L10n.tr("系统控制浮层"), [L10n.tr("系统"), L10n.tr("浮层")]),
            ]
        case .reset:
            return [(L10n.tr("恢复默认拍摄设置"), [L10n.tr("恢复"), L10n.tr("默认")])]
        }
    }

    private func matchesSearch(title: String, keywords: [String]) -> Bool {
        guard !normalizedQuery.isEmpty else { return true }
        let haystack = ([title] + keywords).joined(separator: " ").lowercased()
        return haystack.contains(normalizedQuery)
    }
}

// MARK: - Option sheet

private enum SettingsPicker: String, Identifiable {
    case resolution, frameRate, quality, aspect, stabilization, language, appIcon, mainsFrequency, thermal
    var id: String { rawValue }
}

private struct CinemaSettingsOptionSheet: View {
    var picker: SettingsPicker
    var model: CameraUIModel
    @Environment(\.dismiss) private var dismiss
    @Environment(AppLanguageManager.self) private var languageManager

    var body: some View {
        NavigationStack {
            List {
                switch picker {
                case .resolution: resolutionOptions
                case .frameRate: frameRateOptions
                case .quality: qualityOptions
                case .aspect: aspectOptions
                case .stabilization: stabilizationOptions
                case .language: languageOptions
                case .appIcon: appIconOptions
                case .mainsFrequency: mainsOptions
                case .thermal: thermalOptions
                }
            }
            .listStyle(.insetGrouped)
            .buttonStyle(.automatic)
            .scrollContentBackground(.hidden)
            .background(CameraUITheme.surface)
            .navigationTitle(sheetTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.tr("完成")) { dismiss() }
                }
            }
        }
        .tint(CameraUITheme.record)
        .presentationDetents([.medium, .large])
        .preferredColorScheme(.dark)
    }

    private var sheetTitle: String {
        switch picker {
        case .resolution: L10n.tr("分辨率")
        case .frameRate: L10n.tr("帧率")
        case .quality: L10n.tr("画质模式")
        case .aspect: L10n.tr("取景画幅")
        case .stabilization: L10n.tr("视频防抖")
        case .language: L10n.tr("lang.title")
        case .appIcon: L10n.tr("应用图标")
        case .mainsFrequency: L10n.tr("防闪烁频率")
        case .thermal: L10n.tr("设备温度")
        }
    }

    private func optionButton(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title)
                    .foregroundStyle(CameraUITheme.text)
                Spacer()
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(CameraUITheme.record)
                        .accessibilityHidden(true)
                }
            }
        }
        .accessibilityAddTraits(selected ? [.isSelected] : [])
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
            optionButton(title: preset.localizedTitle, selected: model.qualityPreset == preset) {
                model.setQualityPreset(preset)
                dismiss()
            }
        }
    }

    private var aspectOptions: some View {
        ForEach(ViewfinderAspect.allCases) { aspect in
            optionButton(title: aspect.localizedTitle, selected: model.preferences.aspect == aspect) {
                model.setPreference(\.aspect, aspect)
                dismiss()
            }
        }
    }

    private var stabilizationOptions: some View {
        ForEach(VideoStabilizationModeOption.allCases) { mode in
            optionButton(title: mode.localizedTitle, selected: model.preferences.stabilizationMode == mode) {
                model.setPreference(\.stabilizationMode, mode)
                dismiss()
            }
        }
    }

    private var languageOptions: some View {
        ForEach(AppLanguage.allCases) { lang in
            optionButton(title: lang.nativeDisplayName, selected: languageManager.language == lang) {
                languageManager.language = lang
                dismiss()
            }
        }
    }

    private var appIconOptions: some View {
        ForEach(AppIconStyle.allCases) { style in
            optionButton(title: style.localizedTitle, selected: model.preferences.appIcon == style) {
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
            optionButton(title: state.localizedTitle, selected: model.thermal == state) {
                model.receive(.thermal(state))
                dismiss()
            }
        }
    }
}
