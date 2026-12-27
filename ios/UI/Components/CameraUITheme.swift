import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

enum CameraUITheme {
    static let surface = Color(hex: 0x000000)
    static let panel = Color(hex: 0x161618)
    static let recessed = Color(hex: 0x08080A)
    static let elevated = Color(hex: 0x2C2C30)
    static let text = Color(hex: 0xFFFFFF)
    static let muted = Color(hex: 0x7A7A80)
    static let outline = Color(hex: 0x1F1F23)
    static let subtle = Color(hex: 0x1F1F23)
    static let accent = Color(hex: 0xFFFFFF)
    static let record = Color(hex: 0xE53935)

    static let pressAnimation = Animation.easeOut(duration: 0.08)
    static let releaseAnimation = Animation.spring(duration: 0.18, bounce: 0.18)
    static let selectionAnimation = Animation.spring(duration: 0.20, bounce: 0.16)
    static let morphAnimation = Animation.spring(duration: 0.26, bounce: 0.16)
    static let drawerOpenAnimation = Animation.spring(duration: 0.32, bounce: 0.06)
    static let drawerCloseAnimation = Animation.spring(duration: 0.28, bounce: 0.02)
    static let crossfadeAnimation = Animation.easeInOut(duration: 0.12)

    static let detentAnimation = selectionAnimation
    static let shutterPressAnimation = pressAnimation
    static let shutterMorphAnimation = morphAnimation
    static let drawerAnimation = drawerOpenAnimation
    static let overlayAnimation = morphAnimation
    static let sheetAnimation = drawerOpenAnimation

    static func numeric(_ size: CGFloat = 12, weight: Font.Weight = .medium) -> Font {
        .system(size: size, weight: weight)
    }

    static func filmName(_ size: CGFloat = 13, weight: Font.Weight = .medium) -> Font {
        .system(size: size, weight: weight)
    }

    static func microLabel(_ size: CGFloat = 10.5, weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight)
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double((hex >> 16) & 255) / 255,
                  green: Double((hex >> 8) & 255) / 255, blue: Double(hex & 255) / 255, opacity: 1)
    }
}

// MARK: - Machined surface modifiers

private struct ConsoleMachinedModifier: ViewModifier {
    var cornerRadius: CGFloat

    func body(content: Content) -> some View {
        content
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(Color.white.opacity(0.04), lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(
                        LinearGradient(
                            colors: [Color.white.opacity(0.14), Color.white.opacity(0.02), .clear],
                            startPoint: .top,
                            endPoint: .center
                        ),
                        lineWidth: 1
                    )
                    .allowsHitTesting(false)
            }
    }
}

private struct RecessedWellModifier: ViewModifier {
    var cornerRadius: CGFloat

    func body(content: Content) -> some View {
        content
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(Color.white.opacity(0.06), lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .shadow(color: .black.opacity(0.65), radius: 2, x: 0, y: 1)
    }
}

private struct TactileCapModifier: ViewModifier {
    var cornerRadius: CGFloat

    func body(content: Content) -> some View {
        content
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(
                        LinearGradient(
                            colors: [Color.white.opacity(0.14), Color.white.opacity(0.02), .clear],
                            startPoint: .top,
                            endPoint: .center
                        ),
                        lineWidth: 1
                    )
                    .allowsHitTesting(false)
            }
            .shadow(color: .black.opacity(0.55), radius: 3, x: 0, y: 1)
    }
}

private struct IOSGlassButtonModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(.ultraThinMaterial, in: Circle())
            .overlay { Circle().stroke(Color.white.opacity(0.12), lineWidth: 1) }
    }
}

extension View {
    func cameraNumericFont(_ size: CGFloat = 12, weight: Font.Weight = .medium) -> some View {
        font(CameraUITheme.numeric(size, weight: weight))
            .monospacedDigit()
    }

    func cameraMicroLabelStyle(_ size: CGFloat = 10.5, weight: Font.Weight = .semibold) -> some View {
        font(CameraUITheme.microLabel(size, weight: weight))
            .tracking(1.3)
            .foregroundStyle(Color.white.opacity(0.6))
    }

    func consoleMachined(cornerRadius: CGFloat = 0) -> some View {
        modifier(ConsoleMachinedModifier(cornerRadius: cornerRadius))
    }

    func recessedWell(cornerRadius: CGFloat = 8) -> some View {
        modifier(RecessedWellModifier(cornerRadius: cornerRadius))
    }

    func tactileCap(cornerRadius: CGFloat = 8) -> some View {
        modifier(TactileCapModifier(cornerRadius: cornerRadius))
    }

    func iosGlassButton() -> some View {
        modifier(IOSGlassButtonModifier())
    }
}

struct CameraPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.72 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1)
            .animation(reduceMotion ? nil : (configuration.isPressed ? CameraUITheme.pressAnimation : CameraUITheme.releaseAnimation), value: configuration.isPressed)
    }
}

struct OpticalRulerSlider: View {
    @Binding var value: Double
    var range: ClosedRange<Double> = 0...1
    var step: Double = 0.01
    var defaultValue: Double = 0
    var haptics = true
    @Environment(\.isEnabled) private var isEnabled
    #if canImport(UIKit)
    @State private var selectionGenerator = UISelectionFeedbackGenerator()
    @State private var lastHapticBucket: Int?
    @State private var lastHapticTime: TimeInterval = 0
    #else
    @GestureState private var horizontalDrag: Bool?
    #endif

    private var fraction: Double {
        min(1, max(0, (value - range.lowerBound) / (range.upperBound - range.lowerBound)))
    }

    var body: some View {
        GeometryReader { geometry in
            let trackWidth = geometry.size.width
            let inset: CGFloat = 5
            let thumbX = inset + max(0, trackWidth - inset * 2 - 10) * CGFloat(fraction)

            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color(hex: 0x060608), Color(hex: 0x111115), Color(hex: 0x08080A)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(Color.white.opacity(0.09), lineWidth: 1)
                    }
                    .recessedWell(cornerRadius: 8)

                Canvas { context, size in
                    let tickCount = 24
                    for index in 0...tickCount {
                        let x = inset + (size.width - inset * 2) * CGFloat(index) / CGFloat(tickCount)
                        let height: CGFloat = index.isMultiple(of: 6) ? 14 : 8
                        var line = Path()
                        line.move(to: CGPoint(x: x, y: (size.height - height) / 2))
                        line.addLine(to: CGPoint(x: x, y: (size.height + height) / 2))
                        context.stroke(
                            line,
                            with: .color(index.isMultiple(of: 6) ? CameraUITheme.muted : CameraUITheme.outline),
                            lineWidth: 1
                        )
                    }
                }

                Rectangle()
                    .fill(
                        LinearGradient(
                            colors: [Color.white.opacity(0.03), Color.white.opacity(0.14)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: max(0, thumbX + 5))
                    .overlay(alignment: .trailing) {
                        Rectangle().fill(Color.white.opacity(0.18)).frame(width: 1)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                RoundedRectangle(cornerRadius: 999, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color.white, Color(hex: 0xC8C8CE)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 999, style: .continuous)
                            .stroke(Color.black.opacity(0.35), lineWidth: 1)
                    }
                    .frame(width: 10, height: 24)
                    .shadow(color: .black.opacity(0.85), radius: 3, y: 2)
                    .offset(x: thumbX)
            }
            .frame(height: 36)
            .contentShape(Rectangle())
            #if canImport(UIKit)
            .overlay {
                OpticalRulerTouchOverlay(isEnabled: isEnabled, onLocation: { x, width in
                    updateValue(at: x, width: width)
                }, onDoubleTap: {
                    restoreDefault()
                })
            }
            #else
            .gesture(SpatialTapGesture().onEnded { tap in
                updateValue(at: tap.location.x, width: trackWidth)
            })
            .simultaneousGesture(TapGesture(count: 2).onEnded { restoreDefault() })
            .simultaneousGesture(
                DragGesture(minimumDistance: 8)
                    .updating($horizontalDrag) { drag, state, _ in
                        if state == nil {
                            state = abs(drag.translation.width) > abs(drag.translation.height)
                        }
                    }
                    .onChanged { drag in
                        guard horizontalDrag == true else { return }
                        updateValue(at: drag.location.x, width: trackWidth)
                    }
            )
            #endif
        }
        .frame(height: 36)
        .opacity(isEnabled ? 1 : 0.45)
        .accessibilityElement(children: .ignore)
        .accessibilityValue("\(Int((fraction * 100).rounded())) percent")
        .accessibilityAdjustableAction { direction in
            guard isEnabled else { return }
            switch direction {
            case .increment: setValue(min(range.upperBound, value + step))
            case .decrement: setValue(max(range.lowerBound, value - step))
            @unknown default: break
            }
        }
    }

    private func updateValue(at x: CGFloat, width: CGFloat) {
        guard isEnabled else { return }
        let inset: CGFloat = 5
        let progress = min(1, max(0, (x - inset) / max(1, width - inset * 2)))
        let next = range.lowerBound + Double(progress) * (range.upperBound - range.lowerBound)
        setValue(min(range.upperBound, max(range.lowerBound, (next / step).rounded() * step)))
    }

    private func restoreDefault() {
        guard isEnabled else { return }
        setValue(min(range.upperBound, max(range.lowerBound, defaultValue)))
    }

    private func setValue(_ next: Double) {
        value = next
        emitSelectionHapticIfNeeded(for: next)
    }

    private func emitSelectionHapticIfNeeded(for newValue: Double) {
        #if canImport(UIKit)
        guard haptics, isEnabled else { return }
        let bucket = Int((newValue / max(step, 0.05)).rounded())
        let now = ProcessInfo.processInfo.systemUptime
        guard lastHapticBucket != bucket else { return }
        lastHapticBucket = bucket
        guard now - lastHapticTime >= 0.06 else { return }
        lastHapticTime = now
        selectionGenerator.prepare()
        selectionGenerator.selectionChanged()
        #endif
    }
}

#if canImport(UIKit)
private struct OpticalRulerTouchOverlay: UIViewRepresentable {
    var isEnabled: Bool
    var onLocation: (CGFloat, CGFloat) -> Void
    var onDoubleTap: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onLocation: onLocation, onDoubleTap: onDoubleTap) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = isEnabled
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePan(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        view.addGestureRecognizer(tap)
        view.addGestureRecognizer(doubleTap)
        view.addGestureRecognizer(pan)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        uiView.isUserInteractionEnabled = isEnabled
        context.coordinator.onLocation = onLocation
        context.coordinator.onDoubleTap = onDoubleTap
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var onLocation: (CGFloat, CGFloat) -> Void
        var onDoubleTap: () -> Void
        init(onLocation: @escaping (CGFloat, CGFloat) -> Void, onDoubleTap: @escaping () -> Void) {
            self.onLocation = onLocation
            self.onDoubleTap = onDoubleTap
        }

        @objc func handleTap(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended, let view = recognizer.view else { return }
            onLocation(recognizer.location(in: view).x, view.bounds.width)
        }

        @objc func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended else { return }
            onDoubleTap()
        }

        @objc func handlePan(_ recognizer: UIPanGestureRecognizer) {
            guard let view = recognizer.view else { return }
            switch recognizer.state {
            case .began, .changed, .ended:
                onLocation(recognizer.location(in: view).x, view.bounds.width)
            default: break
            }
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer, let view = pan.view else { return true }
            let velocity = pan.velocity(in: view)
            if velocity != .zero { return abs(velocity.x) > abs(velocity.y) }
            let translation = pan.translation(in: view)
            return abs(translation.x) > abs(translation.y)
        }
    }
}
#endif

struct GlassCircleButton: View {
    var symbol: String
    var label: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(CameraUITheme.text)
                .frame(width: 44, height: 44)
                .iosGlassButton()
                .contentShape(Circle())
        }
        .buttonStyle(CameraPressStyle())
        .accessibilityLabel(label)
    }
}

struct CameraIconButton: View {
    var symbol: String
    var label: String
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(CameraUITheme.text)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(CameraPressStyle())
        .accessibilityLabel(label)
    }
}

struct CameraTextButton: View {
    var title: String
    var prominent = false
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 13, weight: .medium))
                .foregroundStyle(CameraUITheme.text)
                .padding(.horizontal, prominent ? 16 : 8).frame(minHeight: 44)
                .background(prominent ? CameraUITheme.elevated : .clear, in: Capsule())
                .overlay { if prominent { Capsule().stroke(CameraUITheme.outline, lineWidth: 1) } }
        }
        .buttonStyle(CameraPressStyle())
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
                    .foregroundStyle(CameraUITheme.text)
                Spacer()
                CameraIconButton(symbol: landscape ? "chevron.right" : "chevron.down", label: L10n.tr("收起面板"), action: close)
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
                        .foregroundStyle(selection == value ? CameraUITheme.text : CameraUITheme.muted)
                        .frame(minWidth: 44, minHeight: 44)
                        .overlay(alignment: .bottom) {
                            if selection == value { Rectangle().fill(CameraUITheme.text).frame(height: 1) }
                        }
                }
                .buttonStyle(CameraPressStyle())
                .accessibilityAddTraits(selection == value ? [.isSelected] : [])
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
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(CameraUITheme.muted)
                Spacer()
                Text(formatted(value))
                    .cameraNumericFont(12)
                    .foregroundStyle(CameraUITheme.text)
            }
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 7).fill(CameraUITheme.recessed)
                    RoundedRectangle(cornerRadius: 7).stroke(CameraUITheme.outline, lineWidth: 1)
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
                    Rectangle().fill(CameraUITheme.text).frame(width: 2, height: 32)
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
                RoundedRectangle(cornerRadius: 8).fill(CameraUITheme.recessed)
                RoundedRectangle(cornerRadius: 8).stroke(CameraUITheme.outline, lineWidth: 1)
                Canvas { context, size in
                    for index in 1..<8 {
                        var path = Path()
                        let x = size.width * CGFloat(index) / 8
                        let y = size.height * CGFloat(index) / 8
                        path.move(to: CGPoint(x: x, y: 0)); path.addLine(to: CGPoint(x: x, y: size.height))
                        path.move(to: CGPoint(x: 0, y: y)); path.addLine(to: CGPoint(x: size.width, y: y))
                        context.stroke(path, with: .color(CameraUITheme.outline.opacity(0.6)), lineWidth: 0.5)
                    }
                }
                VStack {
                    Text("M").foregroundStyle(CameraUITheme.muted)
                    Spacer()
                    HStack { Text(L10n.tr("冷")); Spacer(); Text(L10n.tr("暖")) }.foregroundStyle(CameraUITheme.muted)
                    Spacer()
                    Text("G").foregroundStyle(CameraUITheme.muted)
                }.font(.system(size: 10, weight: .medium)).padding(8)
                Circle().stroke(CameraUITheme.text, lineWidth: 1.5).frame(width: 20, height: 20)
                    .overlay { Circle().fill(CameraUITheme.text).frame(width: 3, height: 3) }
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