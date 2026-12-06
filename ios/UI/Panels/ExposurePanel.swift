import SwiftUI

struct ExposurePanel: View {
    @Bindable var model: CameraUIModel
    var landscape: Bool
    private var shutters: [Int] { ExposureSettings.shutters.filter { $0 >= model.preferences.frameRate } }

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(title: "曝光与白平衡", landscape: landscape) { model.show(nil) }
            CameraTabBar(values: ExposureTab.allCases, selection: $model.exposureTab, title: { $0.rawValue })
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch model.exposureTab {
                    case .shutter: shutterControls
                    case .iso: isoControls
                    case .whiteBalance: WhiteBalanceControls(model: model)
                    }
                }.padding(.vertical, 16)
            }.scrollIndicators(.hidden)
            if model.exposureTab != .whiteBalance {
                HStack {
                    CameraTextButton(title: model.exposureTab == .shutter ? "快门自动" : "ISO 自动") {
                        if model.exposureTab == .shutter { model.setExposure(\.autoShutter, true) }
                        else { model.setExposure(\.autoISO, true) }
                    }.disabled(model.exposure.locked)
                    Spacer()
                    CameraTextButton(title: model.exposure.locked ? "解锁曝光" : "锁定曝光", prominent: true) {
                        model.setExposure(\.locked, !model.exposure.locked)
                    }
                }.padding(.bottom, landscape ? 4 : 12)
            }
        }.padding(.horizontal, landscape ? 12 : 16).background(CameraUITheme.panel)
            .disabled(!model.canAdjust).accessibilityIdentifier("panel.exposure")
    }

    private var shutterControls: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("SHUTTER · \(Int(Double(model.preferences.frameRate) / Double(model.exposure.shutter) * 360))°")
                Spacer()
                Text(model.exposure.autoShutter ? "AUTO" : "MANUAL").foregroundStyle(CameraUITheme.accent)
            }.font(CameraUITheme.mono(11)).foregroundStyle(CameraUITheme.muted)
            DetentDial(title: "快门速度", value: Binding(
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
                Text("180° 为电影运动模糊参考")
                Spacer(minLength: 0)
                if model.exposure.locked { Image(systemName: "lock.fill") }
            }.font(.system(size: 11)).foregroundStyle(CameraUITheme.muted)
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
        DetentDial(title: "曝光补偿", value: model.exposureBinding(\.bias), range: -2...2, step: 1 / 3,
                   formatted: { String(format: "%+.1f EV", $0) }, haptics: model.preferences.haptics)
            .disabled(model.exposure.locked || (!model.exposure.autoISO && !model.exposure.autoShutter))
    }
}
