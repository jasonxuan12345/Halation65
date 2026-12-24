import SwiftUI

struct LUTSelectionSheet: View {
    var model: CameraUIModel
    var slot: LUTSlot
    @Environment(\.dismiss) private var dismiss
    @State private var openManagerOnDismiss = false

    private var selectedID: String { slot == .base ? model.grade.baseID : model.grade.lookID }
    private var imported: [LUTEntry] {
        model.importedLUTs.filter { $0.slot == slot && (slot != .look || !$0.isTechnicalLogBase) }
    }
    private var otherImported: [LUTEntry] {
        model.importedLUTs.filter { $0.slot != slot && (slot != .look || !$0.isTechnicalLogBase) }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    noneRow
                }
                if !imported.isEmpty {
                    Section(L10n.tr("已导入")) {
                        ForEach(imported) { entry in row(entry) }
                    }
                }
                let builtIn = LUTEntry.builtIns.filter { $0.slot == slot }
                if !builtIn.isEmpty {
                    Section(L10n.tr("内置")) {
                        ForEach(builtIn) { entry in row(entry) }
                    }
                }
                if !otherImported.isEmpty {
                    Section(L10n.tr("其他已导入 LUT")) {
                        ForEach(otherImported) { entry in row(entry) }
                    }
                }
                Section {
                    Button(L10n.tr("前往管理 LUT")) {
                        openManagerOnDismiss = true
                        dismiss()
                    }.disabled(!model.canAdjust)
                }
            }
            .scrollContentBackground(.hidden).background(CameraUITheme.surface)
            .navigationTitle(slot.title).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L10n.tr("完成")) { dismiss() } } }
            .alert(L10n.tr("无法完成操作"), isPresented: Binding(
                get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
                Button(L10n.tr("好"), role: .cancel) { model.errorMessage = nil }
            } message: { Text(model.errorMessage ?? "") }
        }.tint(CameraUITheme.accent).preferredColorScheme(.dark)
            .onAppear { model.isLUTPickerPresented = true; model.transport.submit(.setViewfinderActive(false, pauseCaptureStream: false)) }
            .onDisappear {
                model.isLUTPickerPresented = false
                if openManagerOnDismiss {
                    model.showingLUTManager = true
                } else {
                    model.transport.submit(.setViewfinderActive(model.panel != .settings && !model.showingLUTManager, pauseCaptureStream: false))
                }
            }
    }

    private var noneRow: some View {
        Button {
            model.clearLUT(for: slot)
            dismiss()
        } label: {
            HStack {
                Text(L10n.tr("无（不使用）")).font(.system(size: 14))
                Spacer()
                if selectedID == LUTEntry.noneID { Image(systemName: "checkmark").foregroundStyle(CameraUITheme.text) }
            }.frame(minHeight: 44).foregroundStyle(CameraUITheme.text)
        }
        .buttonStyle(.plain)
        .listRowBackground(CameraUITheme.panel)
        .disabled(!model.canAdjust)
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
                        Text("\(size)³ · .cube").cameraNumericFont(11).foregroundStyle(CameraUITheme.muted)
                    }
                }
                Spacer()
                if entry.id == selectedID { Image(systemName: "checkmark").foregroundStyle(CameraUITheme.text) }
            }.frame(minHeight: 44).foregroundStyle(CameraUITheme.text)
        }
        .buttonStyle(.plain)
        .listRowBackground(CameraUITheme.panel)
        .disabled(!model.canAdjust)
    }
}
