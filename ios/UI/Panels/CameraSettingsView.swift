import SwiftUI

struct CameraSettingsView: View {
    var model: CameraUIModel
    @State private var resetting = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                CameraIconButton(symbol: "arrow.left", label: "返回取景") { model.show(nil) }
                Spacer()
                Text("设置").font(.system(size: 16, weight: .medium))
                Spacer()
                Color.clear.frame(width: 44, height: 44)
            }.padding(.horizontal, 8)
            Form {
                Section {
                    Picker("分辨率", selection: model.preferenceBinding(\.resolution)) {
                        ForEach(model.capabilities.resolutions, id: \.self) { Text($0).tag($0) }
                    }
                    Picker("帧率", selection: model.preferenceBinding(\.frameRate)) {
                        ForEach(model.capabilities.frameRates, id: \.self) { Text("\($0) fps").tag($0) }
                    }
                    Picker("画质模式", selection: Binding(
                        get: { model.qualityPreset },
                        set: { model.setQualityPreset($0) }
                    )) {
                        ForEach(model.availableQualityPresets) { Text($0.rawValue).tag($0) }
                    }
                    Picker("取景画幅", selection: model.preferenceBinding(\.aspect)) {
                        ForEach(ViewfinderAspect.allCases) { Text($0.rawValue).tag($0) }
                    }
                } header: { Text("视频格式") } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("XPAN 仅改变取景遮罩，不改变成片裁切。")
                        if model.isDemo { Text("当前为界面演示，视频选项不代表设备实际支持的录制能力。") }
                    }
                }
                Section("LUT 素材") {
                    Button { model.showingLUTManager = true } label: {
                        HStack {
                            Text("管理 LUT")
                            Spacer()
                            Text("\(model.importedLUTs.count)")
                                .foregroundStyle(CameraUITheme.muted)
                        }
                    }
                }
                Section {
                    Toggle("前置成片镜像", isOn: Binding(
                        get: { model.preferences.frontCameraMirror },
                        set: { model.setPreference(\.frontCameraMirror, $0) }
                    )).disabled(!model.canAdjust)
                    Toggle("自研电影白平衡", isOn: model.preferenceBinding(\.cinemaAWB))
                        .disabled(!model.canAdjust)
                    Toggle("人脸优先测光", isOn: model.preferenceBinding(\.facePriorityAE))
                        .disabled(!model.canAdjust)
                    VStack(alignment: .leading, spacing: 8) {
                        Text("视频防抖").font(.system(size: 13))
                        HStack(spacing: 6) {
                            ForEach(VideoStabilizationModeOption.allCases) { mode in
                                let selected = model.preferences.stabilizationMode == mode
                                Button {
                                    model.setPreference(\.stabilizationMode, mode)
                                } label: {
                                    Text(mode.rawValue).font(.system(size: 12, weight: selected ? .semibold : .regular))
                                        .foregroundStyle(selected ? CameraUITheme.accent : CameraUITheme.text)
                                        .frame(maxWidth: .infinity, minHeight: 36)
                                        .background(selected ? CameraUITheme.accent.opacity(0.18) : CameraUITheme.surface,
                                                    in: RoundedRectangle(cornerRadius: 6))
                                        .overlay {
                                            if selected {
                                                RoundedRectangle(cornerRadius: 6).stroke(CameraUITheme.accent, lineWidth: 1)
                                            }
                                        }
                                }
                            }
                        }
                        if model.activeStabilizationMode != model.preferences.stabilizationMode {
                            Text("实际生效：\(model.activeStabilizationMode.rawValue)")
                                .font(.system(size: 12))
                                .foregroundStyle(CameraUITheme.muted)
                        }
                    }
                    Toggle("构图网格", isOn: model.preferenceBinding(\.grid))
                    Toggle("直方图", isOn: model.preferenceBinding(\.histogram))
                    Toggle("取景曝光读数", isOn: model.preferenceBinding(\.exposureOverlay))
                        .accessibilityIdentifier("settings.exposureOverlay")
                    Toggle("录制声音", isOn: Binding(
                        get: { model.audioRecordingEnabled },
                        set: { model.setAudioRecording($0) }
                    ))
                    Toggle("刻度触觉反馈", isOn: model.preferenceBinding(\.haptics))
                    Picker("应用图标", selection: Binding(
                        get: { model.preferences.appIcon },
                        set: { model.setAppIcon($0) }
                    )) {
                        ForEach(AppIconStyle.allCases) { Text($0.rawValue).tag($0) }
                    }
                    if model.capabilities.advancedMonitoring {
                        Toggle("斑马纹", isOn: model.preferenceBinding(\.zebra))
                        Toggle("峰值对焦", isOn: model.preferenceBinding(\.focusPeaking))
                    }
                } header: {
                    Text("辅助与声音")
                } footer: {
                    Text("前置预览始终水平镜像；开启「前置成片镜像」后，拍下的照片、实况照片和视频也会水平镜像。")
                }
                Section {
                    DisclosureGroup("高级选项") {
                        Picker("防闪烁频率", selection: model.preferenceBinding(\.mainsFrequency)) {
                            Text("50 Hz").tag(50); Text("60 Hz").tag(60)
                        }
                        Toggle("三脚架节能监看", isOn: model.preferenceBinding(\.tripodDimming))
                    }
                }
                if model.isDemo {
                    Section {
                        Picker("设备温度", selection: Binding(get: { model.thermal }, set: { model.receive(.thermal($0)) })) {
                            ForEach(MonitorThermalState.allCases) { Text($0.rawValue).tag($0) }
                        }
                        Toggle("系统控制浮层", isOn: Binding(get: { model.isSystemOverlayActive }, set: { model.receive(.systemOverlay($0)) }))
                    } header: { Text("状态预览") } footer: { Text("这些选项用于预览温度提示和控件避让，实际拍摄时由设备状态驱动。") }
                }
                Section {
                    Button("恢复默认拍摄设置") { resetting = true }
                } footer: {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Halation65 · v1.0")
                        Text("预设和导入的 LUT 会保留。")
                    }.padding(.vertical, 12)
                }
            }
            .scrollContentBackground(.hidden).background(CameraUITheme.surface)
            .tint(CameraUITheme.accent).disabled(!model.canAdjust)
        }
        .background(CameraUITheme.surface)
        .confirmationDialog("恢复默认拍摄设置？", isPresented: $resetting, titleVisibility: .visible) {
            Button("恢复默认设置", role: .destructive) { model.resetPreferences() }
        }
        .accessibilityIdentifier("panel.settings")
    }
}
