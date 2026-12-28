import SwiftUI

struct ExposurePanel: View {
    @Bindable var model: CameraUIModel
    var landscape: Bool
    @Namespace private var tabNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var shutters: [Int] { ExposureSettings.shutters.filter { $0 >= model.preferences.frameRate } }

    var body: some View {
        VStack(spacing: 0) {
            grabber
            header
            exposureTabBar.padding(.top, 8)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch model.exposureTab {
                    case .shutter: shutterControls
                    case .iso: isoControls
                    case .whiteBalance: WhiteBalanceControls(model: model)
                    }
                    if model.exposureTab != .whiteBalance {
                        HStack {
                            exposureFooterButton(title: model.exposureTab == .shutter ? L10n.tr("自动快门") : L10n.tr("ISO 自动")) {
                                if model.exposureTab == .shutter { model.setExposure(\.autoShutter, true) }
                                else { model.setExposure(\.autoISO, true) }
                            }.disabled(model.exposure.locked)
                            Spacer()
                            exposureFooterButton(title: model.exposure.locked ? L10n.tr("解锁曝光") : L10n.tr("锁定曝光"), prominent: true) {
                                model.setExposure(\.locked, !model.exposure.locked)
                            }
                        }
                        .padding(.top, 4)
                    }
                }
                .padding(.vertical, 16)
                .padding(.bottom, landscape ? 20 : 28)
                .animation(reduceMotion ? nil : CameraUITheme.crossfadeAnimation, value: model.exposureTab)
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
        }
        .padding(.horizontal, landscape ? 12 : 16)
        .padding(.top, landscape ? 8 : 4)
        .background(
            CameraUITheme.panel,
            in: RoundedRectangle(cornerRadius: landscape ? 16 : 28, style: .continuous)
        )
        .disabled(!model.canAdjust)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("panel.exposure")
    }

    private var grabber: some View {
        Capsule()
            .fill(CameraUITheme.muted.opacity(0.4))
            .frame(width: 36, height: 4)
            .padding(.top, landscape ? 0 : 6)
            .frame(maxWidth: .infinity)
            .accessibilityHidden(true)
    }

    private var header: some View {
        HStack {
            Text(L10n.tr("曝光与白平衡"))
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(CameraUITheme.text)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            Spacer()
            Button { model.show(nil) } label: {
                Text(L10n.tr("完成"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(CameraUITheme.text)
                    .padding(.horizontal, 12)
                    .frame(height: 28)
                    .background(CameraUITheme.elevated, in: Capsule())
                    .tactileCap(cornerRadius: 14)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(CameraPressStyle())
        }
        .padding(.top, 8)
    }

    private var exposureTabBar: some View {
        HStack(spacing: 24) {
            ForEach(ExposureTab.allCases) { tab in
                Button {
                    withAnimation(reduceMotion ? nil : CameraUITheme.selectionAnimation) {
                        model.exposureTab = tab
                    }
                } label: {
                    Text(tab.localizedTitle)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(model.exposureTab == tab ? CameraUITheme.text : CameraUITheme.muted)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                        .overlay(alignment: .bottom) {
                            if model.exposureTab == tab {
                                Rectangle()
                                    .fill(CameraUITheme.text)
                                    .frame(height: 1)
                                    .matchedGeometryEffect(id: "exposure-tab-underline", in: tabNamespace)
                            }
                        }
                }
                .buttonStyle(CameraPressStyle())
                .accessibilityAddTraits(model.exposureTab == tab ? [.isSelected] : [])
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func exposureFooterButton(title: String, prominent: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(CameraUITheme.text)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .padding(.horizontal, prominent ? 14 : 10)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
                .background(prominent ? CameraUITheme.elevated : CameraUITheme.recessed, in: Capsule())
                .overlay {
                    if prominent {
                        Capsule().stroke(CameraUITheme.outline, lineWidth: 1)
                    }
                }
                .modifier(FooterButtonStyle(prominent: prominent))
        }
        .buttonStyle(CameraPressStyle())
    }

    private var shutterControls: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("SHUTTER · \(Int(Double(model.preferences.frameRate) / Double(model.exposure.shutter) * 360))°")
                Spacer()
                Text(model.exposure.autoShutter ? "AUTO" : "MANUAL")
            }
            .cameraMicroLabelStyle()
            DetentDial(title: L10n.tr("快门速度"), value: Binding(
                get: { Double(shutters.firstIndex(of: model.exposure.shutter) ?? 0) },
                set: { value in
                    let index = min(shutters.count - 1, max(0, Int(value)))
                    model.setExposure(\.autoShutter, false)
                    model.setExposure(\.shutter, shutters[index])
                }), range: 0...Double(max(1, shutters.count - 1)), step: 1,
                       formatted: { "1/\(shutters[min(shutters.count - 1, max(0, Int($0)))])" },
                       haptics: model.preferences.haptics)
            .disabled(model.exposure.locked)
            HStack(spacing: 12) {
                Text(L10n.tr("180° 为电影运动模糊参考"))
                Spacer(minLength: 0)
                if model.exposure.locked { Image(systemName: "lock.fill") }
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(CameraUITheme.muted)
            biasControl
        }
    }

    private var isoControls: some View {
        VStack(spacing: 16) {
            DetentDial(title: model.exposure.autoISO ? "ISO · AUTO" : "ISO · MANUAL",
                       value: Binding(get: { log2(model.exposure.iso / 50) }, set: {
                           model.setExposure(\.autoISO, false)
                           model.setExposure(\.iso, (50 * pow(2, $0)).rounded())
                       }), range: 0...7, step: 1 / 3,
                       formatted: { "ISO \(Int((50 * pow(2, $0)).rounded()))" }, haptics: model.preferences.haptics)
                .disabled(model.exposure.locked)
            biasControl
        }
    }

    private var biasControl: some View {
        DetentDial(title: L10n.tr("曝光补偿"), value: model.exposureBinding(\.bias), range: -3...3, step: 1 / 3,
                   formatted: { String(format: "%+.1f EV", $0) }, haptics: model.preferences.haptics)
            .disabled(model.exposure.locked || (!model.exposure.autoISO && !model.exposure.autoShutter))
    }
}

private struct FooterButtonStyle: ViewModifier {
    var prominent: Bool

    func body(content: Content) -> some View {
        if prominent {
            content.tactileCap(cornerRadius: 18)
        } else {
            content.recessedWell(cornerRadius: 18)
        }
    }
}