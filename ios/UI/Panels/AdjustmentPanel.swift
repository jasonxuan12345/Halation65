import SwiftUI

struct AdjustmentPanel: View {
    @Bindable var model: CameraUIModel
    var landscape: Bool
    @State private var choosingLUT: LUTSlot?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(title: model.adjustmentTab.rawValue, landscape: landscape) { model.show(nil) }
            CameraTabBar(values: AdjustmentTab.allCases, selection: $model.adjustmentTab, title: { $0.rawValue })
            ScrollView {
                VStack(spacing: 16) {
                    switch model.adjustmentTab {
                    case .color: colorControls
                    case .texture: textureControls
                    case .whiteBalance: WhiteBalanceControls(model: model)
                    }
                }
                .animation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.85), value: model.adjustmentTab)
                .padding(.top, 14).padding(.bottom, landscape ? 24 : 32)
            }.scrollIndicators(.hidden)
                .accessibilityIdentifier("adjustments.scroll")
            HStack {
                CameraTextButton(title: "重置") { model.resetAdjustment() }
                Spacer()
                CameraTextButton(title: "保存预设", prominent: true) {
                    model.recipeNamePrompt = .save
                }
            }.padding(.top, 8).padding(.bottom, landscape ? 4 : 12)
                .background(CameraUITheme.panel)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, landscape ? 12 : 16)
        .background(CameraUITheme.panel)
        .disabled(!model.canAdjust)
        .sheet(item: $choosingLUT) { slot in LUTSelectionSheet(model: model, slot: slot) }
        .accessibilityIdentifier("panel.adjustments")
    }

    private var colorControls: some View {
        VStack(spacing: 20) {
            lutControl(.base)
            lutControl(.look)
        }
    }

    private func lutControl(_ slot: LUTSlot) -> some View {
        let selectedID = slot == .base ? model.grade.baseID : model.grade.lookID
        return VStack(alignment: .leading, spacing: 2) {
            Button { choosingLUT = slot } label: {
                HStack {
                    Text(model.lutName(selectedID))
                        .font(.system(size: 14)).lineLimit(1)
                    Image(systemName: "chevron.right").font(.system(size: 10))
                    Spacer()
                }.foregroundStyle(CameraUITheme.text).frame(minHeight: 44)
            }.accessibilityLabel("选择 \(slot.title) LUT")
            Text(slot.subtitle).font(.system(size: 11)).foregroundStyle(CameraUITheme.muted)
            DetentDial(title: slot.title,
                       value: model.gradeBinding(slot == .base ? \.baseStrength : \.lookStrength),
                       haptics: model.preferences.haptics)
                .disabled(selectedID == LUTEntry.noneID)
        }
    }

    private var textureControls: some View {
        VStack(spacing: 16) {
            texture("细节柔化", \.deSharpen)
            texture("局部反差", \.microContrast)
            texture("暗角", \.vignette)
            texture("光晕", \.halation)
            texture("颗粒", \.grain)
        }
    }

    private func texture(_ title: String, _ path: WritableKeyPath<GradeSettings, Double>) -> some View {
        DetentDial(title: title, value: model.gradeBinding(path), haptics: model.preferences.haptics)
    }
}

struct WhiteBalanceControls: View {
    var model: CameraUIModel
    var body: some View {
        VStack(spacing: 14) {
            Toggle("自动白平衡", isOn: model.gradeBinding(\.autoWhiteBalance))
                .font(.system(size: 13)).tint(CameraUITheme.accent).frame(minHeight: 44)
            HStack(spacing: 6) {
                ForEach(AWBWarmMode.allCases) { mode in
                    let selected = model.preferences.awbWarmMode == mode
                    Button {
                        model.setPreference(\.awbWarmMode, mode)
                    } label: {
                        Text(mode.rawValue).font(.system(size: 12, weight: selected ? .semibold : .regular))
                            .frame(maxWidth: .infinity, minHeight: 36)
                            .background(selected ? CameraUITheme.elevated : CameraUITheme.surface,
                                        in: RoundedRectangle(cornerRadius: 6))
                    }
                }
            }
            WhiteBalancePad(temperature: model.gradeBinding(\.temperature), tint: model.gradeBinding(\.tint),
                            haptics: model.preferences.haptics)
                .disabled(model.grade.autoWhiteBalance)
            DetentDial(title: "色温", value: model.gradeBinding(\.temperature), range: 2000...10000, step: 50,
                       formatted: { "\(Int($0)) K" }, haptics: model.preferences.haptics)
                .disabled(model.grade.autoWhiteBalance)
            DetentDial(title: "色调 · G / M", value: model.gradeBinding(\.tint), range: -100...100, step: 1,
                       formatted: { String(format: "%+.0f", $0) }, haptics: model.preferences.haptics)
                .disabled(model.grade.autoWhiteBalance)
            HStack(spacing: 8) {
                preset("钨丝灯", temperature: 3200)
                preset("日光", temperature: 5500)
                preset("阴天", temperature: 6500)
            }
        }
    }
    private func preset(_ label: String, temperature: Double) -> some View {
        Button {
            model.setGrade(\.autoWhiteBalance, false)
            model.setGrade(\.temperature, temperature)
            model.setGrade(\.tint, 0)
        } label: {
            Text(label).font(.system(size: 12)).frame(maxWidth: .infinity, minHeight: 44)
                .background(CameraUITheme.surface, in: RoundedRectangle(cornerRadius: 6))
        }
    }
}
