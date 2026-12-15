import SwiftUI
import UniformTypeIdentifiers

struct LUTLibrarySheet: View {
    var model: CameraUIModel
    @Environment(\.dismiss) private var dismiss
    @State private var importing = false
    @State private var deleting: LUTEntry?
    @State private var renaming: LUTEntry?
    @State private var renameText = ""

    var body: some View {
        NavigationStack {
            List {
                if model.importedLUTs.isEmpty {
                    Section {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("还没有导入 LUT").font(.system(size: 15, weight: .medium))
                            Text("支持 17³、33³、65³ 的 .cube 文件，点右上角导入。")
                                .font(.system(size: 13)).foregroundStyle(CameraUITheme.muted)
                        }.padding(.vertical, 8)
                    }
                } else {
                    ForEach(LUTSlot.allCases.filter { slot in
                        model.importedLUTs.contains { $0.slot == slot }
                    }) { slot in
                        Section(slot.title) {
                            ForEach(model.importedLUTs.filter { $0.slot == slot }) { entry in importedRow(entry) }
                        }
                    }
                }
                Section("内置 LUT") {
                    ForEach(LUTEntry.builtIns) { entry in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(entry.name).font(.system(size: 14))
                            Text(entry.slot.shortTag).font(CameraUITheme.mono(11)).foregroundStyle(CameraUITheme.muted)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .foregroundStyle(CameraUITheme.muted)
                        .listRowBackground(CameraUITheme.panel)
                    }
                }
                if model.isImporting {
                    Section { ProgressView("正在校验并导入…") }
                }
            }
            .scrollContentBackground(.hidden).background(CameraUITheme.surface)
            .navigationTitle("LUT 管理").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { importing = true } label: {
                        Label("导入 .cube", systemImage: "plus")
                    }.disabled(model.isImporting || !model.canAdjust)
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
                switch result {
                case .success(let urls):
                    Task { _ = await model.importLUTs(urls) }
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
                        Text("删除后，当前画面或相关预设将自动切回默认内置 LUT。")
                    }
                }
            }
            .alert("重命名 LUT", isPresented: Binding(
                get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("名称", text: $renameText)
                Button("取消", role: .cancel) { renaming = nil }
                Button("保存") {
                    if let entry = renaming { model.renameLUT(entry, to: renameText) }
                    renaming = nil
                }
            }
        }
        .alert("无法完成操作", isPresented: Binding(
            get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("好", role: .cancel) { model.errorMessage = nil }
        } message: { Text(model.errorMessage ?? "") }
        .tint(CameraUITheme.accent).preferredColorScheme(.dark)
            .interactiveDismissDisabled(model.isImporting)
            .onAppear { model.isLUTPickerPresented = true; model.transport.submit(.setViewfinderActive(false, pauseCaptureStream: false)) }
            .onDisappear {
                model.isLUTPickerPresented = false
                model.transport.submit(.setViewfinderActive(model.panel != .settings && !model.showingLUTManager, pauseCaptureStream: false))
            }
    }

    private func importedRow(_ entry: LUTEntry) -> some View {
        HStack(spacing: 4) {
            VStack(alignment: .leading, spacing: 5) {
                Text(entry.name).font(.system(size: 14))
                Text(importedDetail(entry)).font(CameraUITheme.mono(11)).foregroundStyle(CameraUITheme.muted)
            }
            Spacer(minLength: 0)
            Menu {
                Button("重命名", systemImage: "pencil") { renameText = entry.name; renaming = entry }
                if !entry.isTechnicalLogBase {
                    Button(entry.slot == .base ? "移至风格" : "移至底色") {
                        model.setLUTSlot(entry, to: entry.slot == .base ? .look : .base)
                    }
                }
                Button("删除", systemImage: "trash", role: .destructive) { deleting = entry }
            } label: {
                Image(systemName: "ellipsis").frame(width: 44, height: 44).contentShape(Rectangle())
            }.accessibilityLabel("\(entry.name)的更多操作")
        }
        .foregroundStyle(CameraUITheme.text)
        .frame(minHeight: 44)
        .buttonStyle(.plain)
        .listRowBackground(CameraUITheme.panel)
        .disabled(!model.canAdjust)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button("删除", role: .destructive) { deleting = entry }
        }
    }

    private func importedDetail(_ entry: LUTEntry) -> String {
        if entry.isTechnicalLogBase {
            if let size = entry.cubeSize { return "\(size)³ · Log 还原（锁定底色）" }
            return "Log 还原（锁定底色）"
        }
        if let size = entry.cubeSize { return "\(size)³ · \(entry.slot.shortTag)" }
        return entry.slot.shortTag
    }
}
