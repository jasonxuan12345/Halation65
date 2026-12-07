import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

enum CameraUITheme {
    static let surface = Color(hex: 0x111210)
    static let panel = Color(hex: 0x1B1D19)
    static let elevated = Color(hex: 0x242721)
    static let text = Color(hex: 0xE9E7DF)
    static let muted = Color(hex: 0xB5B4AC)
    static let outline = Color(hex: 0x484B41)
    static let subtle = Color(hex: 0x32352D)
    static let accent = Color(hex: 0xC9D49A)
    static let record = Color(hex: 0xD6382E)
    static let drawerAnimation = Animation.timingCurve(0.2, 0, 0, 1, duration: 0.22)
    static func mono(_ size: CGFloat = 13) -> Font { .system(size: size, weight: .medium, design: .monospaced) }
}

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double((hex >> 16) & 255) / 255,
                  green: Double((hex >> 8) & 255) / 255, blue: Double(hex & 255) / 255, opacity: 1)
    }
}

struct CameraPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.65 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

struct CameraIconButton: View {
    var symbol: String
    var label: String
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 18)).frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }.accessibilityLabel(label)
    }
}

struct CameraTextButton: View {
    var title: String
    var prominent = false
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 13, weight: .medium))
                .padding(.horizontal, prominent ? 16 : 8).frame(minHeight: 44)
                .background(prominent ? CameraUITheme.elevated : .clear, in: Capsule())
                .overlay { if prominent { Capsule().stroke(CameraUITheme.outline, lineWidth: 1) } }
        }
    }
}

struct PanelHeader: View {
    var title: String
    var landscape: Bool
    var close: () -> Void
    var body: some View {
        VStack(spacing: 2) {
            if !landscape {
                Capsule().fill(CameraUITheme.outline).frame(width: 28, height: 3).padding(.top, 6)
            }
            HStack {
                Text(title).font(.system(size: 16, weight: .medium))
                Spacer()
                CameraIconButton(symbol: landscape ? "chevron.right" : "chevron.down", label: "收起面板", action: close)
            }
        }
    }
}

struct CameraTabBar<Value: Hashable>: View {
    var values: [Value]
    @Binding var selection: Value
    var title: (Value) -> String
    var body: some View {
        HStack(spacing: 24) {
            ForEach(values, id: \.self) { value in
                Button { selection = value } label: {
                    Text(title(value)).font(.system(size: 13, weight: .medium))
                        .foregroundStyle(selection == value ? CameraUITheme.accent : CameraUITheme.muted)
                        .frame(minWidth: 44, minHeight: 44)
                        .overlay(alignment: .bottom) {
                            if selection == value { Rectangle().fill(CameraUITheme.accent).frame(height: 1) }
                        }
                }.accessibilityAddTraits(selection == value ? [.isSelected] : [])
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Tick geometry and the finger hit area share the same 12-point inset. The
/// visual needle therefore reaches 0/100% without escaping its track.
struct DetentDial: View {
    var title: String
    @Binding var value: Double
    var range: ClosedRange<Double> = 0...1
    var step: Double = 0.01
    var formatted: (Double) -> String = { "\(Int(($0 * 100).rounded()))%" }
    var haptics = true
    @Environment(\.isEnabled) private var isEnabled
    #if !canImport(UIKit)
    @GestureState private var horizontalDrag: Bool?
    #endif

    private var fraction: Double {
        min(1, max(0, (value - range.lowerBound) / (range.upperBound - range.lowerBound)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).foregroundStyle(CameraUITheme.muted)
                Spacer()
                Text(formatted(value)).foregroundStyle(CameraUITheme.accent).monospacedDigit()
            }.font(CameraUITheme.mono(12))
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 7).fill(CameraUITheme.surface)
                    RoundedRectangle(cornerRadius: 7).stroke(CameraUITheme.subtle, lineWidth: 1)
                    Canvas { context, size in
                        for index in 0...40 {
                            let x = 12 + (size.width - 24) * CGFloat(index) / 40
                            let height: CGFloat = index.isMultiple(of: 10) ? 17 : index.isMultiple(of: 5) ? 12 : 7
                            var line = Path()
                            line.move(to: CGPoint(x: x, y: (size.height - height) / 2))
                            line.addLine(to: CGPoint(x: x, y: (size.height + height) / 2))
                            context.stroke(line, with: .color(index.isMultiple(of: 5) ? CameraUITheme.muted : CameraUITheme.outline), lineWidth: 1)
                        }
                    }
                    Rectangle().fill(CameraUITheme.accent).frame(width: 2, height: 32)
                        .offset(x: 11 + max(0, geometry.size.width - 24) * CGFloat(fraction))
                }
                .contentShape(Rectangle())
                #if canImport(UIKit)
                .overlay {
                    HorizontalDialTouchOverlay(isEnabled: isEnabled) { x, width in
                        updateValue(at: x, width: width)
                    }
                }
                #else
                .gesture(SpatialTapGesture().onEnded { tap in
                    updateValue(at: tap.location.x, width: geometry.size.width)
                })
                .simultaneousGesture(DragGesture(minimumDistance: 10)
                    .updating($horizontalDrag) { drag, state, _ in
                        if state == nil {
                            state = abs(drag.translation.width) > abs(drag.translation.height)
                        }
                    }
                    .onChanged { drag in
                        guard horizontalDrag == true else { return }
                        updateValue(at: drag.location.x, width: geometry.size.width)
                    })
                #endif
            }.frame(height: 44)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
            .accessibilityIdentifier("dial.\(title)")
            .accessibilityValue(formatted(value))
            .accessibilityAdjustableAction { direction in
                guard isEnabled else { return }
                switch direction {
                case .increment: value = min(range.upperBound, value + step)
                case .decrement: value = max(range.lowerBound, value - step)
                @unknown default: break
                }
            }
            .sensoryFeedback(.selection, trigger: Int((value / max(step, 0.05)).rounded())) { _, _ in haptics }
        }.opacity(isEnabled ? 1 : 0.45)
    }

    private func updateValue(at x: CGFloat, width: CGFloat) {
        guard isEnabled else { return }
        let progress = min(1, max(0, (x - 12) / max(1, width - 24)))
        let next = range.lowerBound + Double(progress) * (range.upperBound - range.lowerBound)
        value = min(range.upperBound, max(range.lowerBound, (next / step).rounded() * step))
    }
}

#if canImport(UIKit)
private struct HorizontalDialTouchOverlay: UIViewRepresentable {
    var isEnabled: Bool
    var onTapOrDrag: (CGFloat, CGFloat) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onTapOrDrag: onTapOrDrag) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = isEnabled
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePan(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        view.addGestureRecognizer(tap)
        view.addGestureRecognizer(pan)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        uiView.isUserInteractionEnabled = isEnabled
        context.coordinator.onTapOrDrag = onTapOrDrag
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var onTapOrDrag: (CGFloat, CGFloat) -> Void
        init(onTapOrDrag: @escaping (CGFloat, CGFloat) -> Void) { self.onTapOrDrag = onTapOrDrag }

        @objc func handleTap(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended, let view = recognizer.view else { return }
            onTapOrDrag(recognizer.location(in: view).x, view.bounds.width)
        }

        @objc func handlePan(_ recognizer: UIPanGestureRecognizer) {
            guard let view = recognizer.view else { return }
            switch recognizer.state {
            case .began, .changed, .ended:
                onTapOrDrag(recognizer.location(in: view).x, view.bounds.width)
            default: break
            }
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer, let view = pan.view else { return true }
            let v = pan.velocity(in: view)
            if v != .zero { return abs(v.x) > abs(v.y) }
            let t = pan.translation(in: view)
            return abs(t.x) > abs(t.y)
        }
    }
}
#endif

struct WhiteBalancePad: View {
    @Binding var temperature: Double
    @Binding var tint: Double
    var haptics: Bool
    @Environment(\.isEnabled) private var isEnabled
    @GestureState private var horizontalDrag: Bool?
    var body: some View {
        GeometryReader { geometry in
            ZStack {
                RoundedRectangle(cornerRadius: 8).fill(CameraUITheme.surface)
                RoundedRectangle(cornerRadius: 8).stroke(CameraUITheme.subtle, lineWidth: 1)
                Canvas { context, size in
                    for index in 1..<8 {
                        var path = Path()
                        let x = size.width * CGFloat(index) / 8
                        let y = size.height * CGFloat(index) / 8
                        path.move(to: CGPoint(x: x, y: 0)); path.addLine(to: CGPoint(x: x, y: size.height))
                        path.move(to: CGPoint(x: 0, y: y)); path.addLine(to: CGPoint(x: size.width, y: y))
                        context.stroke(path, with: .color(CameraUITheme.subtle.opacity(0.6)), lineWidth: 0.5)
                    }
                }
                VStack {
                    Text("M").foregroundStyle(CameraUITheme.muted)
                    Spacer()
                    HStack { Text("冷"); Spacer(); Text("暖") }.foregroundStyle(CameraUITheme.muted)
                    Spacer()
                    Text("G").foregroundStyle(CameraUITheme.muted)
                }.font(CameraUITheme.mono(10)).padding(8)
                Circle().stroke(CameraUITheme.accent, lineWidth: 1.5).frame(width: 20, height: 20)
                    .overlay { Circle().fill(CameraUITheme.accent).frame(width: 3, height: 3) }
                    .position(x: 14 + (geometry.size.width - 28) * CGFloat((temperature - 2000) / 8000),
                              y: 14 + (geometry.size.height - 28) * CGFloat((100 - tint) / 200))
            }
            .contentShape(Rectangle())
            .gesture(SpatialTapGesture().onEnded { tap in
                updateValues(at: tap.location, size: geometry.size)
            })
            // Enter a two-axis adjustment horizontally; vertical entry scrolls
            // the panel. GestureState also resets if scrolling cancels the drag.
            .simultaneousGesture(DragGesture(minimumDistance: 10)
                .updating($horizontalDrag) { drag, state, _ in
                    if state == nil {
                        state = abs(drag.translation.width) > abs(drag.translation.height)
                    }
                }
                .onChanged { drag in
                    guard horizontalDrag == true else { return }
                    updateValues(at: drag.location, size: geometry.size)
                })
        }.frame(height: 124).opacity(isEnabled ? 1 : 0.45)
        .accessibilityHidden(true) // The two adjustable dials expose the same values to VoiceOver.
    }

    private func updateValues(at point: CGPoint, size: CGSize) {
        guard isEnabled else { return }
        let x = Double((point.x - 14) / max(1, size.width - 28))
        let y = Double((point.y - 14) / max(1, size.height - 28))
        temperature = (2000 + min(1, max(0, x)) * 8000).rounded(to: 50)
        tint = (100 - min(1, max(0, y)) * 200).rounded()
    }
}

private extension Double {
    func rounded(to step: Double) -> Double { (self / step).rounded() * step }
}

@MainActor
extension CameraUIModel {
    func gradeBinding<Value>(_ path: WritableKeyPath<GradeSettings, Value>) -> Binding<Value> {
        Binding(get: { self.grade[keyPath: path] }, set: { self.setGrade(path, $0) })
    }
    func exposureBinding<Value>(_ path: WritableKeyPath<ExposureSettings, Value>) -> Binding<Value> {
        Binding(get: { self.exposure[keyPath: path] }, set: { self.setExposure(path, $0) })
    }
    func preferenceBinding<Value>(_ path: WritableKeyPath<CameraPreferences, Value>) -> Binding<Value> {
        Binding(get: { self.preferences[keyPath: path] }, set: { self.setPreference(path, $0) })
    }
}
