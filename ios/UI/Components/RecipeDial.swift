import SwiftUI

struct RecipeDial: View {
    var model: CameraUIModel
    @State private var scrollBaseID: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var baseOptions: [String] { model.dialBaseOptionIDs }
    private var selectedBaseID: String {
        scrollBaseID ?? model.grade.baseID
    }

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                Capsule()
                    .fill(CameraUITheme.panel.opacity(0.72))
                    .overlay { Capsule().stroke(CameraUITheme.outline.opacity(0.55), lineWidth: 0.5) }
                GeometryReader { geometry in
                    let cell: CGFloat = 28
                    let inset = max(0, (geometry.size.width - cell) / 2)
                    ScrollViewReader { proxy in
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 0) {
                                ForEach(baseOptions, id: \.self) { optionID in
                                    tick(for: optionID)
                                        .frame(width: cell, height: 30)
                                        .id(optionID)
                                }
                            }
                            .padding(.horizontal, inset)
                        }
                        .scrollDisabled(!model.canAdjust || baseOptions.count <= 1)
                        .onAppear { scrollToSelection(proxy, animated: false) }
                        .onChange(of: model.grade.baseID) { _, _ in scrollToSelection(proxy, animated: true) }
                        .onChange(of: model.dialBaseOptionIDs) { _, _ in scrollToSelection(proxy, animated: false) }
                        .simultaneousGesture(
                            DragGesture(minimumDistance: 8)
                                .onEnded { value in
                                    guard model.canAdjust, baseOptions.count > 1,
                                          abs(value.translation.width) > abs(value.translation.height) else { return }
                                    snap(from: value.translation.width, proxy: proxy)
                                }
                        )
                    }
                    Capsule()
                        .fill(CameraUITheme.accent)
                        .frame(width: 2.5, height: 20)
                        .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
                        .allowsHitTesting(false)
                }
                .padding(.horizontal, 6)
            }
            .frame(height: 38)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("camera.recipeDial")

            recipeTitleButton
        }
        .sensoryFeedback(.selection, trigger: model.grade.baseID) { _, _ in model.preferences.haptics }
    }

    private var recipeTitleButton: some View {
        Button {
            if model.recipeHUDShowsCompactCustom { model.notice = model.recipeHUDDetail }
            model.show(.recipes)
        } label: {
            Text(model.recipeHUDTitle)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)
                .foregroundStyle(CameraUITheme.text)
                .frame(minHeight: 36)
        }
        .disabled(!model.canAdjust && !model.recipeHUDShowsCompactCustom)
        .accessibilityLabel("当前预设，\(model.recipeHUDDetail)")
        .accessibilityIdentifier("camera.recipeMenu")
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.35).onEnded { _ in model.show(.recipes) }
        )
    }

    private func tick(for optionID: String) -> some View {
        let selected = selectedBaseID == optionID
        return Button {
            guard model.canAdjust else { return }
            scrollBaseID = optionID
            model.selectDialBase(optionID: optionID)
        } label: {
            VStack(spacing: 2) {
                Capsule()
                    .fill(selected ? CameraUITheme.accent : CameraUITheme.outline.opacity(0.35))
                    .frame(width: selected ? 2 : 1, height: selected ? 16 : 6)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("camera.lookDial.\(optionID)")
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    private func scrollToSelection(_ proxy: ScrollViewProxy, animated: Bool) {
        let id = baseOptions[model.dialBaseIndex()]
        if animated && !reduceMotion {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) { proxy.scrollTo(id, anchor: .center) }
        } else {
            proxy.scrollTo(id, anchor: .center)
        }
        scrollBaseID = id
    }

    private func snap(from delta: CGFloat, proxy: ScrollViewProxy) {
        let options = baseOptions
        let index = model.dialBaseIndex()
        let nextIndex = delta < 0 ? min(options.count - 1, index + 1) : max(0, index - 1)
        guard nextIndex != index else { return }
        let optionID = options[nextIndex]
        model.selectDialBase(optionID: optionID)
        scrollBaseID = optionID
        withAnimation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.82)) {
            proxy.scrollTo(optionID, anchor: .center)
        }
    }
}