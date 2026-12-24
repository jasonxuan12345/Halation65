import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

struct RecordingClock: View {
    var start: Date?
    var phase: RecordingPhase
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { timeline in
            HStack(spacing: 8) {
                Circle().fill(CameraUITheme.record).frame(width: 6, height: 6)
                Text(label(at: timeline.date)).cameraNumericFont(12)
            }
        }.accessibilityLabel(L10n.tr("录制时间"))
    }
    private func label(at date: Date) -> String {
        if phase == .starting { return "准备中" }
        if phase == .stopping { return "正在结束" }
        let elapsed = max(0, Int(date.timeIntervalSince(start ?? date)))
        return String(format: "%02d:%02d:%02d", elapsed / 3600, elapsed / 60 % 60, elapsed % 60)
    }
}

struct AudioLevelMeter: View {
    var frequency: Double
    var active: Bool
    var demo: Bool
    var telemetry: CameraTelemetryState
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / frequency, paused: !active || scenePhase != .active)) { timeline in
            let time = active ? timeline.date.timeIntervalSinceReferenceDate : 0
            let left = active ? (demo ? 0.42 + 0.2 * sin(time * 3) + 0.12 * sin(time * 8) : telemetry.leftLevel) : 0
            let right = active ? (demo ? 0.38 + 0.18 * sin(time * 2.5) + 0.1 * sin(time * 7) : telemetry.rightLevel) : 0
            let level = min(1, max(left, right))
            HStack(spacing: 4) {
                ForEach(0..<12, id: \.self) { index in
                    Circle()
                        .fill(dotColor(index: index, level: level))
                        .frame(width: 2.5, height: 2.5)
                }
            }
        }
        .accessibilityLabel(active ? (demo ? L10n.tr("演示立体声电平") : L10n.tr("立体声电平")) : L10n.tr("电平已暂停"))
    }

    private func dotColor(index: Int, level: Double) -> Color {
        let lit = Double(index + 1) / 12 <= level
        return lit ? CameraUITheme.text : CameraUITheme.muted.opacity(0.4)
    }
}

struct FormatReadout: View {
    var model: CameraUIModel
    var body: some View {
        Text("\(model.preferences.resolution.lowercased()) · \(model.preferences.frameRate)")
            .cameraNumericFont(12)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
    }
}

struct EVThumbwheel: View {
    @Bindable var model: CameraUIModel
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if canImport(UIKit)
    @State private var selectionGenerator = UISelectionFeedbackGenerator()
    @State private var lastHapticStep: Int?
    #endif

    private let range: ClosedRange<Double> = -2...2
    private let step = 0.1

    private var bias: Double { model.exposure.bias }

    private var fraction: Double {
        min(1, max(0, (bias - range.lowerBound) / (range.upperBound - range.lowerBound)))
    }

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color(hex: 0x0C0C0E), Color(hex: 0x1A1A1E), Color(hex: 0x0A0A0C)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(Color.white.opacity(0.08), lineWidth: 1)
                    }
                    .shadow(color: .black.opacity(0.85), radius: 2, x: 0, y: 2)

                Canvas { context, size in
                    let tickSpan = size.width - 16
                    let tickCount = 40
                    for index in 0...tickCount {
                        let x = 8 + tickSpan * CGFloat(index) / CGFloat(tickCount)
                        let major = index.isMultiple(of: 5)
                        let height: CGFloat = major ? 10 : 6
                        var line = Path()
                        line.move(to: CGPoint(x: x, y: (size.height - height) / 2))
                        line.addLine(to: CGPoint(x: x, y: (size.height + height) / 2))
                        context.stroke(
                            line,
                            with: .color(major ? CameraUITheme.muted.opacity(0.85) : CameraUITheme.outline.opacity(0.7)),
                            lineWidth: 1
                        )
                    }
                }
                .offset(x: -CGFloat(fraction - 0.5) * max(0, width - 24))

                LinearGradient(
                    colors: [
                        Color(hex: 0x08080A).opacity(0.96),
                        Color(hex: 0x08080A).opacity(0.25),
                        Color.white.opacity(0.05),
                        Color(hex: 0x08080A).opacity(0.25),
                        Color(hex: 0x08080A).opacity(0.96),
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .allowsHitTesting(false)

                Rectangle()
                    .fill(Color.white)
                    .frame(width: 2, height: 14)
                    .shadow(color: .black.opacity(0.9), radius: 2)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        #if canImport(UIKit)
                        if model.preferences.haptics && isEnabled { selectionGenerator.prepare() }
                        #endif
                        updateBias(at: drag.location.x, width: width)
                    }
            )
            .simultaneousGesture(
                SpatialTapGesture().onEnded { tap in
                    updateBias(at: tap.location.x, width: width)
                }
            )
        }
        .frame(width: 132, height: 24)
        .opacity(isEnabled ? 1 : 0.45)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.tr("曝光补偿"))
        .accessibilityValue(String(format: "%+.1f EV", bias))
        .accessibilityAdjustableAction { direction in
            guard isEnabled else { return }
            switch direction {
            case .increment: setBias(min(range.upperBound, bias + step))
            case .decrement: setBias(max(range.lowerBound, bias - step))
            @unknown default: break
            }
        }
        .sensoryFeedback(.selection, trigger: Int((bias / step).rounded())) { _, _ in
            model.preferences.haptics && isEnabled
        }
        .disabled(!model.canAdjust)
    }

    private func updateBias(at x: CGFloat, width: CGFloat) {
        guard isEnabled, model.canAdjust else { return }
        let progress = min(1, max(0, (x - 8) / max(1, width - 16)))
        let next = range.lowerBound + Double(progress) * (range.upperBound - range.lowerBound)
        setBias((next / step).rounded() * step)
    }

    private func setBias(_ value: Double) {
        let clamped = min(range.upperBound, max(range.lowerBound, value))
        #if canImport(UIKit)
        let stepIndex = Int((clamped / step).rounded())
        if model.preferences.haptics && isEnabled, lastHapticStep != stepIndex {
            selectionGenerator.prepare()
            selectionGenerator.selectionChanged()
            lastHapticStep = stepIndex
        }
        #endif
        model.setExposure(\.bias, clamped)
    }
}

struct ViewfinderShutterOverlayButton: View {
    var model: CameraUIModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var shutterText: String {
        "1/\(model.isDemo ? model.exposure.shutter : Int(model.telemetry.actualShutter.rounded()))"
    }

    var body: some View {
        Button {
            model.show(model.panel == .exposure ? nil : .exposure)
        } label: {
            Text(shutterText)
                .cameraNumericFont(11)
                .foregroundStyle(CameraUITheme.text)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Color.black.opacity(0.42), in: Capsule())
                .overlay { Capsule().stroke(Color.white.opacity(0.12), lineWidth: 1) }
        }
        .buttonStyle(CameraPressStyle())
        .disabled(!model.canAdjust && model.panel != .exposure)
        .accessibilityLabel(shutterText)
        .accessibilityAddTraits(.isButton)
    }
}

struct ExposureReadout: View {
    var model: CameraUIModel

    private var shutterText: String {
        "1/\(model.isDemo ? model.exposure.shutter : Int(model.telemetry.actualShutter.rounded()))"
    }

    private var evText: String {
        String(format: "%+.1f", model.exposure.bias)
    }

    private var kelvinText: String {
        let kelvin = model.isDemo ? model.grade.temperature : model.telemetry.actualTemperature
        return "\(Int(kelvin.rounded()))K"
    }

    var body: some View {
        Button {
            model.show(model.panel == .exposure ? nil : .exposure)
        } label: {
            HStack(spacing: 0) {
                readoutCell(shutterText)
                divider
                readoutCell(evText)
                divider
                readoutCell(kelvinText)
            }
            .foregroundStyle(CameraUITheme.text)
            .frame(maxWidth: .infinity)
            .frame(minHeight: 32)
        }
        .buttonStyle(.plain)
        .disabled(!model.canAdjust && model.panel != .exposure)
        .accessibilityIdentifier("camera.exposureReadout")
        .accessibilityLabel("快门 \(shutterText)，曝光补偿 \(evText)，色温 \(kelvinText)")
        .accessibilityAddTraits(.isButton)
    }

    private var divider: some View {
        Rectangle().fill(CameraUITheme.outline).frame(width: 1, height: 12)
    }

    private func readoutCell(_ title: String) -> some View {
        Text(title)
            .cameraNumericFont(11)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(maxWidth: .infinity)
    }
}

struct RecordTrigger: View {
    var model: CameraUIModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var photo: Bool { model.captureMode == .photo }
    private var busy: Bool { model.phase == .starting || model.phase == .stopping }
    private var recording: Bool { model.isRecording }

    private var coreSize: CGFloat { 60 }
    private var outerSize: CGFloat { 74 }
    private var ringSize: CGFloat { 68 }
    private var coreCorner: CGFloat {
        if photo { return coreSize / 2 }
        if recording { return 5 }
        return coreSize / 2
    }

    private var coreScale: CGFloat {
        if busy { return 0.7 }
        if photo { return 1.06 }
        if recording { return 0.52 }
        return 1
    }

    var body: some View {
        Button {
            if model.isDimmed, model.isRecording {
                model.wake()
            } else {
                model.triggerShutter()
            }
        } label: {
            ZStack {
                Circle()
                    .stroke(CameraUITheme.outline.opacity(0.9), lineWidth: 1.5)
                    .frame(width: outerSize, height: outerSize)
                shutterTicks
                if !photo, model.phase == .idle {
                    Circle()
                        .stroke(CameraUITheme.record.opacity(0.35), lineWidth: 4)
                        .frame(width: ringSize, height: ringSize)
                }
                RoundedRectangle(cornerRadius: coreCorner, style: .continuous)
                    .fill(photo ? Color.white : CameraUITheme.record)
                    .frame(width: coreSize, height: coreSize)
                    .scaleEffect(coreScale)
                    .opacity(busy ? 0 : 1)
                ProgressView().tint(CameraUITheme.record).opacity(busy ? 1 : 0)
            }
            .frame(width: outerSize, height: outerSize)
            .contentShape(Circle())
            .scaleEffect(model.isCapturingPhoto ? 0.92 : 1)
            .animation(reduceMotion ? nil : CameraUITheme.shutterMorphAnimation, value: model.captureMode)
            .animation(reduceMotion ? nil : CameraUITheme.shutterMorphAnimation, value: model.phase)
            .animation(reduceMotion ? nil : CameraUITheme.shutterMorphAnimation, value: model.isCapturingPhoto)
        }
        .buttonStyle(RecordShutterPressStyle())
        .disabled((model.isCapturingPhoto && !model.isBurstCapturing) || model.isImporting || (model.phase == .idle && (!model.isReady || model.thermal == .critical)))
        .modifier(RecordBurstLongPressModifier(photo: photo, model: model))
        .accessibilityLabel(model.captureMode == .photo ? "拍照" : (model.phase == .starting ? "取消开始录制" : (model.isRecording ? "停止录制" : "开始录制")))
        .accessibilityHint(model.isDemo ? L10n.tr("演示模式，不会生成视频文件") : "")
        .accessibilityIdentifier("camera.record")
        .sensoryFeedback(.impact(weight: .medium), trigger: model.phase) { _, _ in model.preferences.haptics }
        .sensoryFeedback(.impact(weight: .medium), trigger: model.photoFlashCount) { _, _ in
            model.preferences.haptics && model.captureMode == .photo
        }
    }

    private var shutterTicks: some View {
        ZStack {
            ForEach(0..<8, id: \.self) { index in
                Rectangle()
                    .fill(Color.white.opacity(0.35))
                    .frame(width: 1, height: 5)
                    .offset(y: -(outerSize / 2 - 2))
                    .rotationEffect(.degrees(Double(index) * 45))
            }
        }
        .frame(width: outerSize, height: outerSize)
        .allowsHitTesting(false)
    }
}

private struct RecordShutterPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.88 : 1)
            .animation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.62), value: configuration.isPressed)
    }
}

private struct RecordBurstLongPressModifier: ViewModifier {
    var photo: Bool
    var model: CameraUIModel

    func body(content: Content) -> some View {
        if photo {
            content.onLongPressGesture(minimumDuration: 0.22, pressing: { pressing in
                if !pressing && model.isBurstCapturing { model.endBurstCapture() }
            }, perform: {
                model.beginBurstCapture()
            })
        } else {
            content
        }
    }
}