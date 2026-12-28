import SwiftUI

/// A separate presentation host prevents a child's naming alert from competing
/// with the camera root's error alert. Save and rename use this single editor.
struct RecipeNameSheet: View {
    var model: CameraUIModel
    var prompt: RecipeNamePrompt
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @FocusState private var focused: Bool
    var onSaveCommit: () -> Void = {}

    init(model: CameraUIModel, prompt: RecipeNamePrompt, onSaveCommit: @escaping () -> Void = {}) {
        self.model = model
        self.prompt = prompt
        self.onSaveCommit = onSaveCommit
        switch prompt {
        case .save: _name = State(initialValue: model.selectedRecipe.map { $0.name + L10n.tr(" 副本") } ?? L10n.tr("我的预设"))
        case .rename(let recipe): _name = State(initialValue: recipe.name)
        }
    }

    private var cleanName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var duplicate: Bool {
        guard case .rename(let recipe) = prompt else { return false }
        return model.recipes.contains { $0.id != recipe.id && $0.name == cleanName }
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                TextField(L10n.tr("预设名称"), text: $name).font(.system(size: 16))
                    .padding(12).background(CameraUITheme.panel, in: RoundedRectangle(cornerRadius: 8))
                    .focused($focused).submitLabel(.done).onSubmit(save)
                    .accessibilityIdentifier("recipe.name")
                    .onChange(of: name) { _, value in if value.count > 40 { name = String(value.prefix(40)) } }
                Text(duplicate ? L10n.tr("已有同名预设，请使用其他名称。") : L10n.tr("保存色彩、质感和白平衡设置。"))
                    .font(.system(size: 12)).foregroundStyle(CameraUITheme.muted)
                Spacer(minLength: 0)
            }.padding(20).background(CameraUITheme.surface)
                .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button(L10n.tr("取消")) { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(L10n.tr("保存"), action: save).disabled(cleanName.isEmpty || duplicate || !model.canAdjust)
                            .accessibilityIdentifier("recipe.save")
                    }
                }
        }
        .presentationDetents([.height(230)]).presentationDragIndicator(.visible)
            .tint(CameraUITheme.accent).preferredColorScheme(.dark)
            .onAppear { focused = true; model.transport.submit(.setViewfinderActive(false, pauseCaptureStream: false)) }
            .onDisappear { model.transport.submit(.setViewfinderActive(model.panel != .settings, pauseCaptureStream: false)) }
    }

    private var title: String {
        switch prompt { case .save: return L10n.tr("保存预设"); case .rename: return L10n.tr("重命名预设") }
    }

    private func save() {
        guard !cleanName.isEmpty, !duplicate, model.canAdjust else { return }
        switch prompt {
        case .save:
            model.saveRecipe(named: cleanName)
            onSaveCommit()
        case .rename(let recipe): model.renameRecipe(recipe, to: cleanName)
        }
        dismiss()
    }
}
