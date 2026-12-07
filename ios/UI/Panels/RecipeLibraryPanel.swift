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
    var model: CameraUIModel
    var landscape: Bool
    @State private var deleting: CameraRecipe?
    @State private var importing = false
    @State private var exporting = false
    @State private var document = RecipeDocument(data: Data())
    @State private var exportName = "Halation65-Recipe"

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(title: "配方库", landscape: landscape) { model.show(nil) }
            HStack {
                Text("\(model.recipes.count) 份配方").font(CameraUITheme.mono(10)).foregroundStyle(CameraUITheme.muted)
                Spacer()
                CameraIconButton(symbol: "square.and.arrow.down", label: "导入配方") { importing = true }
                Button("管理 LUT") { model.showingLUTManager = true }
                    .font(.system(size: 13, weight: .medium)).frame(minHeight: 44)
                    .accessibilityIdentifier("管理 LUT")
            }
            List {
                ForEach(model.recipes) { recipe in
                    recipeRow(recipe)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(CameraUITheme.panel)
                        .listRowSeparatorTint(CameraUITheme.subtle)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            if !recipe.isBuiltIn {
                                Button("删除", role: .destructive) { deleting = recipe }
                            }
                        }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            HStack {
                CameraTextButton(title: "新建配方") { model.newRecipe() }
                Spacer()
                CameraTextButton(title: "调节当前", prominent: true) { model.show(.adjustments) }
            }.padding(.bottom, landscape ? 4 : 12)
        }
        .padding(.horizontal, landscape ? 12 : 16).background(CameraUITheme.panel)
        .disabled(!model.canAdjust)
        .confirmationDialog("删除这份配方？", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            if let recipe = deleting {
                Button("删除「\(recipe.name)」", role: .destructive) { model.deleteRecipe(recipe); deleting = nil }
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
            case .success: model.notice = "配方已导出"
            case .failure(let error):
                if (error as NSError).code != CocoaError.Code.userCancelled.rawValue { model.errorMessage = error.localizedDescription }
            }
        }
        .onChange(of: importing) { _, _ in model.transport.submit(.setViewfinderActive(!importing && !exporting && !model.showingLUTManager)) }
        .onChange(of: exporting) { _, _ in model.transport.submit(.setViewfinderActive(!importing && !exporting && !model.showingLUTManager)) }
        .accessibilityIdentifier("panel.recipes")
    }

    private func recipeRow(_ recipe: CameraRecipe) -> some View {
        HStack(spacing: 4) {
            Button { model.applyRecipe(recipe) } label: {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(recipe.name).font(.system(size: 14))
                            .foregroundStyle(model.selectedRecipeID == recipe.id ? CameraUITheme.accent : CameraUITheme.text)
                            .accessibilityIdentifier(recipe.name)
                        Text(landscape ? "风格 \(Int(recipe.grade.lookStrength * 100))%" :
                             "\(model.lutName(recipe.grade.baseID)) · \(model.lutName(recipe.grade.lookID)) \(Int(recipe.grade.lookStrength * 100))%")
                            .font(CameraUITheme.mono(10)).foregroundStyle(CameraUITheme.muted).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if model.selectedRecipeID == recipe.id {
                        Image(systemName: "checkmark").font(.system(size: 12)).foregroundStyle(CameraUITheme.accent)
                    }
                }.frame(maxWidth: .infinity, minHeight: 64, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityAddTraits(model.selectedRecipeID == recipe.id ? [.isSelected] : [])
            Menu {
                Button("导出配方", systemImage: "square.and.arrow.up") { export(recipe) }
                if !recipe.isBuiltIn {
                    Button("重命名", systemImage: "pencil") { model.recipeNamePrompt = .rename(recipe) }
                    Button("用当前设置更新", systemImage: "arrow.triangle.2.circlepath") { model.updateRecipe(recipe) }
                    Button("删除", systemImage: "trash", role: .destructive) { deleting = recipe }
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
