import SwiftUI

struct RecordingClock: View {
    var start: Date?
    var phase: RecordingPhase
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { timeline in
            HStack(spacing: 8) {
                Circle().fill(CameraUITheme.record).frame(width: 6, height: 6)
                Text(label(at: timeline.date)).font(CameraUITheme.mono()).monospacedDigit()
            }
        }.accessibilityLabel("录制时间")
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
            Canvas { context, size in
                let time = active ? timeline.date.timeIntervalSinceReferenceDate : 0
                for channel in 0..<2 {
                    let measured = channel == 0 ? telemetry.leftLevel : telemetry.rightLevel
                    let simulated = 0.42 + 0.2 * sin(time * 3 + Double(channel)) + 0.12 * sin(time * 8)
                    let level = active ? (demo ? simulated : measured) : 0
                    for index in 0..<12 {
                        let rect = CGRect(x: CGFloat(index) * (size.width / 12), y: CGFloat(channel) * 6,
                                          width: max(1, size.width / 12 - 2), height: 3)
                        let lit = Double(index) / 12 < level
                        let color = index > 10 ? CameraUITheme.record : CameraUITheme.text
                        context.fill(Path(rect), with: .color(lit ? color.opacity(0.85) : CameraUITheme.outline.opacity(0.5)))
                    }
                }
            }.frame(width: 54, height: 9)
        }.accessibilityLabel(active ? (demo ? "演示立体声电平" : "立体声电平") : "电平已暂停")
    }
}

struct FormatReadout: View {
    var model: CameraUIModel
    var body: some View {
        Text("\(model.preferences.resolution) / \(model.preferences.frameRate)").font(CameraUITheme.mono())
            .lineLimit(1).minimumScaleFactor(0.8)
    }
}

struct ExposureReadout: View {
    var model: CameraUIModel
    var body: some View {
        HStack(spacing: 8) {
            entry("1/\(model.isDemo ? model.exposure.shutter : Int(model.telemetry.actualShutter.rounded()))", tab: .shutter)
            Rectangle().fill(CameraUITheme.outline).frame(width: 1, height: 12)
            entry("ISO \(Int(model.isDemo ? model.exposure.iso : model.telemetry.actualISO))", tab: .iso)
            Rectangle().fill(CameraUITheme.outline).frame(width: 1, height: 12)
            entry(model.grade.autoWhiteBalance ? "WB AUTO" : "\(Int(model.grade.temperature)) K", tab: .whiteBalance)
            if model.exposure.locked || !model.canAdjust {
                Image(systemName: "lock.fill").font(.system(size: 9)).accessibilityLabel("参数已锁定")
            }
        }.font(CameraUITheme.mono(11)).foregroundStyle(CameraUITheme.muted)
            .padding(.horizontal, 8)
            .accessibilityIdentifier("camera.exposureReadout")
    }
    private func entry(_ title: String, tab: ExposureTab) -> some View {
        Button { model.exposureTab = tab; model.show(.exposure) } label: {
            Text(title).monospacedDigit().lineLimit(1).minimumScaleFactor(0.75).frame(minHeight: 44)
        }.disabled(!model.canAdjust)
    }
}

struct RecordTrigger: View {
    var model: CameraUIModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var photo: Bool { model.captureMode == .photo }
    private var busy: Bool { model.phase == .starting || model.phase == .stopping }
    private var coreSize: CGFloat { photo ? 52 : model.isRecording ? 25 : 56 }
    private var coreRadius: CGFloat { photo ? 26 : model.isRecording ? 4 : 28 }
    var body: some View {
        Button { model.triggerShutter() } label: {
            ZStack {
                Circle().stroke(CameraUITheme.outline.opacity(photo ? 0.7 : 1), lineWidth: 2)
                if photo {
                    Circle().stroke(Color.white.opacity(0.92), lineWidth: 3).padding(5)
                }
                Circle().stroke(model.phase == .idle && !photo ? CameraUITheme.record.opacity(0.35) : .clear, lineWidth: 5)
                    .padding(photo ? 0 : 2)
                RoundedRectangle(cornerRadius: coreRadius)
                    .fill(photo ? Color.white : CameraUITheme.record)
                    .frame(width: coreSize, height: coreSize)
                    .scaleEffect(busy ? 0.7 : 1)
                    .opacity(busy ? 0 : 1)
                ProgressView().tint(CameraUITheme.record).opacity(busy ? 1 : 0)
            }.frame(width: 72, height: 72).contentShape(Circle())
                .scaleEffect(model.isCapturingPhoto ? 0.92 : 1)
                .animation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.70), value: model.captureMode)
                .animation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.70), value: model.phase)
                .animation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.70), value: model.isCapturingPhoto)
        }
        .disabled((model.isCapturingPhoto && !model.isBurstCapturing) || model.phase == .stopping || model.isImporting || (model.phase == .idle && (!model.isReady || model.thermal == .critical)))
        .onLongPressGesture(minimumDuration: 0.22, pressing: { pressing in
            if !pressing && model.isBurstCapturing { model.endBurstCapture() }
        }, perform: {
            guard photo else { return }
            model.beginBurstCapture()
        })
        .accessibilityLabel(model.captureMode == .photo ? "拍照" : (model.phase == .starting ? "取消开始录制" : (model.isRecording ? "停止录制" : "开始录制")))
        .accessibilityHint(model.isDemo ? "演示模式，不会生成视频文件" : "")
        .accessibilityIdentifier("camera.record")
        .sensoryFeedback(.impact(weight: .medium), trigger: model.phase) { _, _ in model.preferences.haptics }
        .sensoryFeedback(.impact(weight: .medium), trigger: model.photoFlashCount) { _, _ in
            model.preferences.haptics && model.captureMode == .photo
        }
    }
}
