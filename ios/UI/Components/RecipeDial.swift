import SwiftUI

struct RecipeDial: View {
    var model: CameraUIModel
    @State private var scrollRecipeID: UUID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var selectedID: UUID? { scrollRecipeID ?? model.selectedRecipeID ?? model.recipes.first?.id }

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
                                ForEach(model.recipes) { recipe in
                                    tick(for: recipe)
                                        .frame(width: cell, height: 28)
                                        .id(recipe.id)
                                }
                            }
                            .padding(.horizontal, inset)
                        }
                        .scrollDisabled(!model.canAdjust)
                        .onAppear { scrollToSelection(proxy, animated: false) }
                        .onChange(of: model.selectedRecipeID) { _, _ in scrollToSelection(proxy, animated: true) }
                        .simultaneousGesture(
                            DragGesture(minimumDistance: 8)
                                .onEnded { value in
                                    guard model.canAdjust, abs(value.translation.width) > abs(value.translation.height) else { return }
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
        .sensoryFeedback(.selection, trigger: model.selectedRecipeID) { _, _ in model.preferences.haptics }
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
        .accessibilityLabel("当前配方，\(model.recipeHUDDetail)")
        .accessibilityIdentifier("camera.recipeMenu")
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.35).onEnded { _ in model.show(.recipes) }
        )
    }

    private func tick(for recipe: CameraRecipe) -> some View {
        Button {
            guard model.canAdjust else { return }
            scrollRecipeID = recipe.id
            model.applyRecipe(recipe)
        } label: {
            VStack(spacing: 3) {
                Capsule()
                    .fill(selectedID == recipe.id ? CameraUITheme.muted : CameraUITheme.outline.opacity(0.45))
                    .frame(width: 2, height: selectedID == recipe.id ? 14 : 8)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("camera.recipe.\(recipe.id.uuidString)")
        .accessibilityAddTraits(selectedID == recipe.id ? [.isSelected] : [])
    }

    private func scrollToSelection(_ proxy: ScrollViewProxy, animated: Bool) {
        guard let id = model.selectedRecipeID else { return }
        if animated && !reduceMotion {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) { proxy.scrollTo(id, anchor: .center) }
        } else {
            proxy.scrollTo(id, anchor: .center)
        }
        scrollRecipeID = id
    }

    private func snap(from delta: CGFloat, proxy: ScrollViewProxy) {
        guard let current = model.selectedRecipeID,
              let index = model.recipes.firstIndex(where: { $0.id == current }) else { return }
        let nextIndex = delta < 0 ? min(model.recipes.count - 1, index + 1) : max(0, index - 1)
        let recipe = model.recipes[nextIndex]
        model.applyRecipe(recipe)
        scrollRecipeID = recipe.id
        withAnimation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.82)) {
            proxy.scrollTo(recipe.id, anchor: .center)
        }
    }
}