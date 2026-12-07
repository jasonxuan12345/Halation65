import SwiftUI
import UniformTypeIdentifiers

struct LUTSelectionSheet: View {
    var model: CameraUIModel
    var slot: LUTSlot
    @Environment(\.dismiss) private var dismiss
    @State private var importing = false
    @State private var deleting: LUTEntry?

    private var selectedID: String { slot == .base ? model.grade.baseID : model.grade.lookID }

    var body: some View {
        NavigationStack {
            List {
                Section("内置") {
                    ForEach(LUTEntry.builtIns.filter { $0.slot == slot }) { entry in row(entry) }
                }
                let imported = model.importedLUTs.filter { $0.slot == slot }
                if !imported.isEmpty {
                    Section("已导入") {
                        ForEach(imported) { entry in
                            row(entry)
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    Button("删除", role: .destructive) { deleting = entry }
                                }
                        }
                    }
                }
                Section {
                    Button { importing = true } label: {
                        Label("导入 .cube", systemImage: "square.and.arrow.down")
                    }.disabled(model.isImporting)
                    if model.isImporting { ProgressView("正在校验并导入…") }
                } footer: {
                    Text("支持 17³、33³、65³ 的 3D LUT，最大 32 MB。"
                         + (model.isDemo ? "演示模式仅模拟画面变化。" : ""))
                }
            }
            .scrollContentBackground(.hidden).background(CameraUITheme.surface)
            .navigationTitle(slot.title).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .fileImporter(isPresented: $importing,
                          allowedContentTypes: [.item], allowsMultipleSelection: false) { result in
                switch result {
                case .success(let urls):
                    if let url = urls.first { Task { await model.importLUT(url, slot: slot) } }
                case .failure(let error): model.errorMessage = error.localizedDescription
                }
            }
            .confirmationDialog("删除这个 LUT？", isPresented: Binding(
                get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
                if let entry = deleting {
                    Button("删除「\(entry.name)」", role: .destructive) { model.deleteLUT(entry); deleting = nil }
                }
            } message: {
                if let entry = deleting {
                    let usage = model.lutUsage(entry)
                    if usage.inCurrentGrade || usage.recipeCount > 0 {
                        Text("删除后，当前画面或相关配方将自动切回默认内置 LUT。")
                    }
                }
            }
            .alert("无法完成操作", isPresented: Binding(
                get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
                Button("好", role: .cancel) { model.errorMessage = nil }
            } message: { Text(model.errorMessage ?? "") }
        }.tint(CameraUITheme.accent).preferredColorScheme(.dark)
            .interactiveDismissDisabled(model.isImporting)
            .onAppear { model.isLUTPickerPresented = true; model.transport.submit(.setViewfinderActive(false)) }
            .onDisappear { model.isLUTPickerPresented = false; model.transport.submit(.setViewfinderActive(model.panel != .settings)) }
    }

    private func row(_ entry: LUTEntry) -> some View {
        Button {
            model.selectLUT(entry, for: slot)
            dismiss()
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Text(entry.name).font(.system(size: 14))
                    if let size = entry.cubeSize {
                        Text("\(size)³ · .cube").font(CameraUITheme.mono(11)).foregroundStyle(CameraUITheme.muted)
                    }
                }
                Spacer()
                if entry.id == selectedID { Image(systemName: "checkmark").foregroundStyle(CameraUITheme.accent) }
            }.frame(minHeight: 44).foregroundStyle(CameraUITheme.text)
        }
        .buttonStyle(.plain)
        .listRowBackground(CameraUITheme.panel)
        .disabled(!model.canAdjust)
    }
}
