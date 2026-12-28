import SwiftUI
import UniformTypeIdentifiers

struct RecipeDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let contents = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        data = contents
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct RecipeLibraryPanel: View {
    @Bindable var model: CameraUIModel
    var landscape: Bool
    var onDismiss: (() -> Void)?
    @State private var deleting: CameraRecipe?
    @State private var importing = false
    @State private var exporting = false
    @State private var document = RecipeDocument(data: Data())
    @State private var exportName = "Halation65-Recipe"
    @State private var deleteResetTick = 0
    @State private var saveCommitTick = 0

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                PanelHeader(title: L10n.tr("我的预设"), landscape: landscape) {
                    if let onDismiss {
                        onDismiss()
                    } else {
                        model.show(nil)
                    }
                }
                HStack {
                    Text("\(model.recipes.count) 份预设").font(.caption).foregroundStyle(CameraUITheme.muted)
                    Spacer()
                    CameraIconButton(symbol: "square.and.arrow.down", label: L10n.tr("导入预设")) { importing = true }
                    Button(L10n.tr("管理 LUT")) { model.showingLUTManager = true }
                        .font(.system(size: 13, weight: .medium)).frame(minHeight: 44)
                        .accessibilityIdentifier("管理 LUT")
                }
                List {
                    ForEach(model.recipes) { recipe in
                        recipeRow(recipe)
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(model.selectedRecipeID == recipe.id ? CameraUITheme.elevated : CameraUITheme.panel)
                            .listRowSeparatorTint(CameraUITheme.subtle)
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                if !recipe.isBuiltIn {
                                    Button(L10n.tr("删除"), role: .destructive) { deleting = recipe }
                                }
                            }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                HStack {
                    CameraTextButton(title: L10n.tr("新建预设")) {
                        if model.isRecipeModified {
                            model.recipeNamePrompt = .save
                        } else {
                            model.newRecipe()
                        }
                    }
                    Spacer()
                    CameraTextButton(title: L10n.tr("调节当前"), prominent: true) { model.show(.adjustments) }
                }.padding(.bottom, landscape ? 4 : 12)
            }
            .padding(.horizontal, landscape ? 12 : 16).background(CameraUITheme.panel)
            .toolbar(.hidden, for: .navigationBar)
        }
        .disabled(!model.canAdjust)
        .confirmationDialog(L10n.tr("删除这份预设？"), isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            if let recipe = deleting {
                Button("删除「\(recipe.name)」", role: .destructive) {
                    model.deleteRecipe(recipe)
                    deleting = nil
                    if model.preferences.haptics { deleteResetTick += 1 }
                }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json], allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls): if let url = urls.first { model.importRecipe(url) }
            case .failure(let error): model.errorMessage = error.localizedDescription
            }
        }
        .fileExporter(isPresented: $exporting, document: document, contentType: .json, defaultFilename: exportName) { result in
            switch result {
            case .success: model.notice = L10n.tr("预设已导出")
            case .failure(let error):
                if (error as NSError).code != CocoaError.Code.userCancelled.rawValue { model.errorMessage = error.localizedDescription }
            }
        }
        .onChange(of: importing) { _, _ in model.transport.submit(.setViewfinderActive(!importing && !exporting && !model.showingLUTManager, pauseCaptureStream: false)) }
        .onChange(of: exporting) { _, _ in model.transport.submit(.setViewfinderActive(!importing && !exporting && !model.showingLUTManager, pauseCaptureStream: false)) }
        .sensoryFeedback(CameraUITheme.Haptic.reset, trigger: deleteResetTick) { _, _ in model.preferences.haptics }
        .sensoryFeedback(CameraUITheme.Haptic.commit, trigger: saveCommitTick) { _, _ in model.preferences.haptics }
        .accessibilityIdentifier("panel.recipes")
        .sheet(item: $model.recipeNamePrompt) { prompt in
            RecipeNameSheet(model: model, prompt: prompt, onSaveCommit: {
                if model.preferences.haptics { saveCommitTick += 1 }
            })
        }
    }

    private func recipeSubtitle(for recipe: CameraRecipe) -> String {
        let g = recipe.grade
        if g.lookID == LUTEntry.noneID, g.baseID != LUTEntry.noneID {
            let pct = Int(g.baseStrength * 100)
            return landscape ? "底色 \(pct)%" : "\(model.lutName(g.baseID)) \(pct)%"
        }
        return landscape ? "风格 \(Int(g.lookStrength * 100))%" :
            "\(model.lutName(g.baseID)) · \(model.lutName(g.lookID)) \(Int(g.lookStrength * 100))%"
    }

    private func recipeRow(_ recipe: CameraRecipe) -> some View {
        HStack(spacing: 4) {
            Button { model.applyRecipe(recipe) } label: {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(recipe.name).font(.system(size: 14, weight: model.selectedRecipeID == recipe.id ? .semibold : .regular))
                            .foregroundStyle(CameraUITheme.text)
                            .accessibilityIdentifier(recipe.name)
                        Text(recipeSubtitle(for: recipe))
                            .font(CameraUITheme.filmName(11, weight: .medium)).foregroundStyle(CameraUITheme.muted).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if model.selectedRecipeID == recipe.id {
                        Image(systemName: "checkmark").font(.system(size: 12, weight: .semibold)).foregroundStyle(CameraUITheme.text)
                    }
                }.frame(maxWidth: .infinity, minHeight: 64, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityAddTraits(model.selectedRecipeID == recipe.id ? [.isSelected] : [])
            Menu {
                Button(L10n.tr("导出预设"), systemImage: "square.and.arrow.up") { export(recipe) }
                if !recipe.isBuiltIn {
                    Button(L10n.tr("重命名"), systemImage: "pencil") { model.recipeNamePrompt = .rename(recipe) }
                    Button(L10n.tr("用当前设置更新"), systemImage: "arrow.triangle.2.circlepath") { model.updateRecipe(recipe) }
                    Button(L10n.tr("删除"), systemImage: "trash", role: .destructive) { deleting = recipe }
                }
            } label: {
                Image(systemName: "ellipsis").frame(width: 44, height: 44).contentShape(Rectangle())
            }.accessibilityLabel("\(recipe.name)的更多操作")
        }
    }

    private func export(_ recipe: CameraRecipe) {
        do {
            document = RecipeDocument(data: try model.exportRecipe(recipe))
            exportName = recipe.name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            exporting = true
        } catch { model.errorMessage = error.localizedDescription }
    }
}
