import SwiftUI

struct RecipeDial: View {
    var model: CameraUIModel
    @State private var scrollLookID: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var lookOptions: [String] { model.dialLookOptionIDs }
    private var selectedLookID: String {
        scrollLookID ?? model.grade.lookID
    }

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: 8).fill(CameraUITheme.panel.opacity(0.55))
                GeometryReader { geometry in
                    let cell: CGFloat = 36
                    let inset = max(0, (geometry.size.width - cell) / 2)
                    ScrollViewReader { proxy in
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 0) {
                                ForEach(lookOptions, id: \.self) { optionID in
                                    tick(for: optionID)
                                        .frame(width: cell, height: 28)
                                        .id(optionID)
                                }
                            }
                            .padding(.horizontal, inset)
                        }
                        .scrollDisabled(!model.canAdjust || lookOptions.count <= 1)
                        .onAppear { scrollToSelection(proxy, animated: false) }
                        .onChange(of: model.grade.lookID) { _, _ in scrollToSelection(proxy, animated: true) }
                        .onChange(of: model.dialLookOptionIDs) { _, _ in scrollToSelection(proxy, animated: false) }
                        .simultaneousGesture(
                            DragGesture(minimumDistance: 8)
                                .onEnded { value in
                                    guard model.canAdjust, lookOptions.count > 1,
                                          abs(value.translation.width) > abs(value.translation.height) else { return }
                                    snap(from: value.translation.width, proxy: proxy)
                                }
                        )
                    }
                    Rectangle().fill(CameraUITheme.accent).frame(width: 2, height: 22)
                        .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
                        .allowsHitTesting(false)
                }
            }
            .frame(height: 36)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("camera.recipeDial")

            recipeTitleButton
        }
        .sensoryFeedback(.selection, trigger: model.grade.lookID) { _, _ in model.preferences.haptics }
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
        Button {
            guard model.canAdjust else { return }
            scrollLookID = optionID
            model.selectDialLook(optionID: optionID)
        } label: {
            VStack(spacing: 3) {
                Capsule()
                    .fill(selectedLookID == optionID ? CameraUITheme.muted : CameraUITheme.outline.opacity(0.45))
                    .frame(width: 2, height: selectedLookID == optionID ? 14 : 8)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("camera.lookDial.\(optionID)")
        .accessibilityAddTraits(selectedLookID == optionID ? [.isSelected] : [])
    }

    private func scrollToSelection(_ proxy: ScrollViewProxy, animated: Bool) {
        let id = lookOptions[model.dialLookIndex()]
        if animated && !reduceMotion {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) { proxy.scrollTo(id, anchor: .center) }
        } else {
            proxy.scrollTo(id, anchor: .center)
        }
        scrollLookID = id
    }

    private func snap(from delta: CGFloat, proxy: ScrollViewProxy) {
        let options = lookOptions
        let index = model.dialLookIndex()
        let nextIndex = delta < 0 ? min(options.count - 1, index + 1) : max(0, index - 1)
        guard nextIndex != index else { return }
        let optionID = options[nextIndex]
        model.selectDialLook(optionID: optionID)
        scrollLookID = optionID
        withAnimation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.82)) {
            proxy.scrollTo(optionID, anchor: .center)
        }
    }
}