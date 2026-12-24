import SwiftUI
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#endif

struct LUTLibrarySheet: View {
    var model: CameraUIModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var shelfFilter: ShelfFilter = .all
    @State private var inspectorEntry: LUTEntry?
    @State private var showingImportSheet = false
    @State private var importSlot: LUTSlot = .base
    @State private var importName = ""
    @State private var fileImporterPresented = false
    @State private var deleting: LUTEntry?
    @State private var renaming: LUTEntry?
    @State private var renameText = ""
    @State private var workshopEntry: LUTEntry?
    @State private var cameraPickerEntry: LUTEntry?
    @State private var settledEntryID: String?
    @State private var isSettling = false

    private var shelfRecedeAnimation: Animation? {
        reduceMotion ? nil : .timingCurve(0.22, 1, 0.36, 1, duration: 0.26)
    }

    private var cartridgeSettleAnimation: Animation? {
        reduceMotion ? nil : .timingCurve(0.22, 1, 0.36, 1, duration: 0.42)
    }

    var body: some View {
        ZStack {
            CameraUITheme.surface.ignoresSafeArea()
            VStack(spacing: 0) {
                headerBar
                filterCapsules
                readoutLine
                ScrollView {
                    VStack(alignment: .leading, spacing: 28) {
                        if shelfFilter != .look { baseShelfSection }
                        if shelfFilter != .base { lookShelfSection }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    .padding(.bottom, 40)
                }
                .scrollIndicators(.hidden)
            }
            .scaleEffect(workshopEntry != nil ? 0.95 : 1, anchor: UnitPoint(x: 0.5, y: 0.42))
            .opacity(workshopEntry != nil ? 0.32 : 1)
            .animation(shelfRecedeAnimation, value: workshopEntry?.id)
            .allowsHitTesting(workshopEntry == nil)
            if inspectorEntry != nil {
                inspectorOverlay
            }
            if showingImportSheet {
                importOverlay
            }
        }
        .fileImporter(isPresented: $fileImporterPresented, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls):
                Task { await performImport(urls) }
            case .failure(let error):
                model.errorMessage = error.localizedDescription
            }
        }
        .confirmationDialog(L10n.tr("删除这个 LUT？"), isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            if let entry = deleting {
                Button("删除「\(entry.name)」", role: .destructive) { model.deleteLUT(entry); deleting = nil; inspectorEntry = nil }
            }
        } message: {
            if let entry = deleting {
                let usage = model.lutUsage(entry)
                if usage.inCurrentGrade || usage.recipeCount > 0 {
                    Text(L10n.tr("删除后，当前画面或相关预设将自动切回默认内置 LUT。"))
                }
            }
        }
        .alert(L10n.tr("重命名 LUT"), isPresented: Binding(
            get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField(L10n.tr("名称"), text: $renameText)
            Button(L10n.tr("取消"), role: .cancel) { renaming = nil }
            Button(L10n.tr("保存")) {
                if let entry = renaming { model.renameLUT(entry, to: renameText) }
                renaming = nil
            }
        }
        .alert(L10n.tr("无法完成操作"), isPresented: Binding(
            get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button(L10n.tr("好"), role: .cancel) { model.errorMessage = nil }
        } message: { Text(model.errorMessage ?? "") }
        .tint(CameraUITheme.accent)
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled(model.isImporting)
        .onAppear {
            model.isLUTPickerPresented = true
            model.transport.submit(.setViewfinderActive(false, pauseCaptureStream: false))
        }
        .onDisappear {
            model.isLUTPickerPresented = false
            model.transport.submit(.setViewfinderActive(
                model.panel != .settings && !model.showingLUTManager,
                pauseCaptureStream: false
            ))
        }
        .onChange(of: model.isImporting) { _, importing in
            model.transport.submit(.setViewfinderActive(!importing && model.panel != .settings && !model.showingLUTManager, pauseCaptureStream: false))
        }
        .onChange(of: workshopEntry?.id) { _, id in
            if id != nil {
                model.transport.submit(.setViewfinderActive(false, pauseCaptureStream: false))
            } else {
                model.transport.submit(.setViewfinderActive(
                    model.panel != .settings && !model.showingLUTManager,
                    pauseCaptureStream: false
                ))
            }
        }
        .sheet(item: $cameraPickerEntry) { entry in
            CameraIconPickerSheet(
                entry: entry,
                currentIconID: entry.cameraIconID ?? CameraIconCatalog.matchByKeywords(fileName: entry.fileName ?? entry.name, title: entry.name)
            ) { iconID in
                model.updateLUTCameraIcon(entry, to: iconID)
                if let refreshed = model.importedLUTs.first(where: { $0.id == entry.id }) {
                    inspectorEntry = refreshed
                }
            } onResetAuto: {
                Task {
                    let iconID = await model.suggestCameraIconID(for: entry)
                    model.updateLUTCameraIcon(entry, to: iconID)
                    if let refreshed = model.importedLUTs.first(where: { $0.id == entry.id }) {
                        inspectorEntry = refreshed
                    }
                }
            }
        }
        .fullScreenCover(item: $workshopEntry) { entry in
            FilmWorkshopView(model: model, entry: entry) { savedEntry in
                workshopEntry = nil
                settledEntryID = savedEntry.id
                isSettling = false
                if reduceMotion {
                    isSettling = true
                } else {
                    withAnimation(cartridgeSettleAnimation) {
                        isSettling = true
                    }
                }
                Task {
                    try? await Task.sleep(for: .milliseconds(800))
                    if settledEntryID == savedEntry.id {
                        settledEntryID = nil
                    }
                }
            }
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 12) {
            GlassCircleButton(symbol: "arrow.left", label: L10n.tr("返回")) { dismiss() }
            Text(L10n.tr("LUT 管理"))
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(CameraUITheme.text)
            Spacer(minLength: 0)
            Button {
                importSlot = .base
                importName = ""
                showingImportSheet = true
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(CameraUITheme.text)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .disabled(model.isImporting || !model.canAdjust)
            .accessibilityLabel(L10n.tr("导入 LUT"))
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 4)
    }

  private var filterCapsules: some View {
      ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 8) {
              ForEach(ShelfFilter.allCases) { filter in
                  Button {
                      shelfFilter = filter
                  } label: {
                      Text(filter.title)
                          .font(.system(size: 13, weight: filter == shelfFilter ? .medium : .regular))
                          .foregroundStyle(filter == shelfFilter ? CameraUITheme.text : CameraUITheme.muted)
                          .padding(.horizontal, 14)
                          .frame(height: 34)
                          .background(filter == shelfFilter ? CameraUITheme.elevated : CameraUITheme.panel, in: Capsule())
                          .overlay {
                              if filter == shelfFilter {
                                  Capsule().stroke(CameraUITheme.record, lineWidth: 1)
                              }
                          }
                  }
                  .buttonStyle(.plain)
              }
          }
          .padding(.horizontal, 16)
      }
      .padding(.vertical, 8)
  }

    private var readoutLine: some View {
        HStack {
            Text(totalReadout)
                .cameraNumericFont(12)
                .foregroundStyle(CameraUITheme.muted)
            Spacer()
            if model.isImporting {
                ProgressView().controlSize(.small)
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 4)
    }

    // MARK: - Shelves

    private var baseShelfSection: some View {
        shelfSection(title: L10n.tr("底色 · 相机"), tag: "BASE · \(baseEntries.count)") {
            shelfRows(entries: baseEntries, isBase: true)
        }
    }

    private var lookShelfSection: some View {
        shelfSection(title: L10n.tr("氛围 · 胶卷"), tag: "LOOK · \(lookEntries.count)") {
            shelfRows(entries: lookEntries, isBase: false)
        }
    }

    private func shelfSection<Content: View>(title: String, tag: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(CameraUITheme.text)
                Spacer()
                Text(tag.uppercased()).cameraMicroLabelStyle(10.5)
            }
            content()
        }
    }

    private func shelfRows(entries: [LUTEntry], isBase: Bool) -> some View {
        let slots = entries.map { ShelfSlot.item($0) } + [.empty(isBase ? .base : .look)]
        let rows = stride(from: 0, to: slots.count, by: 3).map { index in
            Array(slots[index..<min(index + 3, slots.count)])
        }
        return VStack(spacing: 20) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                VStack(spacing: 6) {
                    HStack(spacing: 12) {
                        ForEach(0..<3, id: \.self) { column in
                            if column < row.count {
                                shelfSlotView(row[column], isBase: isBase)
                            } else {
                                Color.clear.frame(maxWidth: .infinity, minHeight: 56)
                            }
                        }
                    }
                    HStack(spacing: 12) {
                        ForEach(0..<3, id: \.self) { column in
                            if column < row.count {
                                shelfLabel(for: row[column])
                            } else {
                                Color.clear.frame(maxWidth: .infinity)
                            }
                        }
                    }
                    shelfPlank
                }
            }
        }
    }

    @ViewBuilder
    private func shelfSlotView(_ slot: ShelfSlot, isBase: Bool) -> some View {
        switch slot {
        case .item(let entry):
            let selected = isBase ? model.grade.baseID == entry.id : model.grade.lookID == entry.id
            let settlingThis = !isBase && settledEntryID == entry.id
            let settleLift = settlingThis && !isSettling
            Button {
                inspectorEntry = entry
            } label: {
                VStack(spacing: 0) {
                    if isBase {
                        CameraBodyArtworkView(entry: entry, isSelected: selected)
                    } else {
                        FilmCartridgeArtworkView(
                            entry: entry,
                            isSelected: selected,
                            coverDirectory: model.coverDirectory
                        )
                    }
                    instrumentShadow
                }
                .offset(y: settleLift ? -6 : 0)
                .scaleEffect(settleLift ? 1.08 : 1)
                .animation(cartridgeSettleAnimation, value: isSettling)
            }
            .buttonStyle(ShelfItemButtonStyle())
            .disabled(!model.canAdjust)
            .frame(maxWidth: .infinity)
            .contextMenu {
                if entry.isImported, entry.slot == .base {
                    Button(L10n.tr("更换相机图标"), systemImage: "camera") {
                        cameraPickerEntry = entry
                    }
                }
                if entry.isImported, entry.slot == .look, !entry.isTechnicalLogBase {
                    Button(L10n.tr("编辑外观"), systemImage: "paintbrush.pointed") {
                        openWorkshop(for: entry)
                    }
                }
            }
        case .empty(let slot):
            Button {
                importSlot = slot
                importName = ""
                showingImportSheet = true
            } label: {
                VStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(CameraUITheme.elevated, style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                        .frame(width: 56, height: isBase ? 48 : 54)
                        .overlay {
                            Image(systemName: "plus")
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(CameraUITheme.muted)
                        }
                    instrumentShadow.opacity(0.35)
                }
                .frame(maxWidth: .infinity, minHeight: 56)
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder
    private func shelfLabel(for slot: ShelfSlot) -> some View {
        switch slot {
        case .item(let entry):
            HStack(spacing: 5) {
                if entry.isImported {
                    Circle().fill(CameraUITheme.record).frame(width: 5, height: 5)
                }
                Text(entry.name)
                    .font(CameraUITheme.filmName(13, weight: .medium))
                    .foregroundStyle(CameraUITheme.text)
                    .multilineTextAlignment(.center)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .frame(height: 20)
            }
            .frame(maxWidth: .infinity)
        case .empty:
            Text(L10n.tr("导入 .cube"))
                .font(.system(size: 11))
                .foregroundStyle(CameraUITheme.muted)
                .frame(maxWidth: .infinity)
        }
    }

    private var shelfPlank: some View {
        Rectangle()
            .fill(CameraUITheme.panel)
            .frame(height: 6)
            .overlay(alignment: .top) { Rectangle().fill(CameraUITheme.elevated).frame(height: 1) }
            .overlay(alignment: .bottom) { Rectangle().fill(CameraUITheme.recessed).frame(height: 1) }
    }

    private var instrumentShadow: some View {
        Ellipse()
            .fill(.black.opacity(0.72))
            .frame(width: 56, height: 4)
            .blur(radius: 2)
    }

    // MARK: - Inspector

    private var inspectorOverlay: some View {
        ZStack {
            Color.black.opacity(0.62).ignoresSafeArea()
                .onTapGesture { closeInspector() }
            if let entry = inspectorEntry {
                VStack(spacing: 0) {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                if entry.isImported {
                                    Circle().fill(CameraUITheme.record).frame(width: 6, height: 6)
                                }
                                Text(entry.name)
                                    .font(.system(size: 17, weight: .semibold))
                                    .foregroundStyle(CameraUITheme.text)
                            }
                            Text(entry.slot == .base ? "BASE" : "LOOK")
                                .cameraMicroLabelStyle(10.5)
                        }
                        Spacer()
                        Button(action: closeInspector) {
                            Image(systemName: "xmark")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(CameraUITheme.text)
                                .frame(width: 40, height: 40)
                                .contentShape(Circle())
                                .background(CameraUITheme.elevated, in: Circle())
                        }
                        .buttonStyle(.plain)
                    }
                    .zIndex(10)
                    .padding(.horizontal, 16)
                    .padding(.top, 16)

                    inspectorArtwork(for: entry)
                        .padding(.horizontal, 16)
                        .padding(.top, 12)

                    VStack(spacing: 10) {
                        Button {
                            model.selectLUT(entry, for: entry.slot)
                        } label: {
                            Text(entry.slot == .base ? "应用到底色" : "应用到氛围")
                                .font(.system(size: 14, weight: .medium))
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .background(CameraUITheme.elevated, in: RoundedRectangle(cornerRadius: 8))
                                .overlay(RoundedRectangle(cornerRadius: 8).stroke(CameraUITheme.record, lineWidth: 1))
                                .foregroundStyle(CameraUITheme.record)
                        }
                        .disabled(!model.canAdjust)

                        if entry.isImported {
                            HStack(spacing: 8) {
                                inspectorAction(L10n.tr("重命名"), symbol: "pencil") {
                                    renameText = entry.name
                                    renaming = entry
                                }
                                if !entry.isTechnicalLogBase {
                                    inspectorAction(
                                        entry.slot == .base ? "移至氛围" : "移至底色",
                                        symbol: "arrow.left.arrow.right"
                                    ) {
                                        model.setLUTSlot(entry, to: entry.slot == .base ? .look : .base)
                                        if let refreshed = model.importedLUTs.first(where: { $0.id == entry.id }) {
                                            inspectorEntry = refreshed
                                        }
                                    }
                                }
                                inspectorAction(L10n.tr("删除"), symbol: "trash", destructive: true) {
                                    deleting = entry
                                }
                            }
                        }

                        if entry.isImported, entry.slot == .base {
                            Button {
                                cameraPickerEntry = entry
                            } label: {
                                HStack {
                                    Image(systemName: "camera")
                                        .foregroundStyle(CameraUITheme.record)
                                    Text(L10n.tr("更换相机图标"))
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundStyle(CameraUITheme.text)
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(CameraUITheme.record)
                                }
                                .padding(.horizontal, 12)
                                .frame(minHeight: 44)
                                .background(CameraUITheme.panel, in: RoundedRectangle(cornerRadius: 8))
                                .overlay(RoundedRectangle(cornerRadius: 8).stroke(CameraUITheme.record.opacity(0.35), lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                            .disabled(!model.canAdjust)
                        }

                        if entry.isImported, entry.slot == .look {
                            Button {
                                openWorkshop(for: entry)
                            } label: {
                                HStack {
                                    Image(systemName: "paintbrush.pointed")
                                        .foregroundStyle(CameraUITheme.record)
                                    Text(L10n.tr("胶卷工坊 · 外观涂装"))
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundStyle(CameraUITheme.text)
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(CameraUITheme.record)
                                }
                                .padding(.horizontal, 12)
                                .frame(minHeight: 44)
                                .background(CameraUITheme.panel, in: RoundedRectangle(cornerRadius: 8))
                                .overlay(RoundedRectangle(cornerRadius: 8).stroke(CameraUITheme.record.opacity(0.35), lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                            .disabled(!model.canAdjust)
                        }
                    }
                    .padding(16)
                }
                .background(CameraUITheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .padding(.horizontal, 12)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : CameraUITheme.sheetAnimation, value: inspectorEntry?.id)
    }

    private func inspectorAction(_ title: String, symbol: String, destructive: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: 13, weight: .medium))
                .frame(maxWidth: .infinity, minHeight: 40)
                .background(CameraUITheme.panel, in: RoundedRectangle(cornerRadius: 8))
                .foregroundStyle(destructive ? CameraUITheme.record : CameraUITheme.text)
        }
        .buttonStyle(.plain)
        .disabled(!model.canAdjust)
    }

    private func inspectorArtwork(for entry: LUTEntry) -> some View {
        VStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(CameraUITheme.panel)
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(
                        RadialGradient(
                            colors: [CameraUITheme.elevated.opacity(0.4), Color.clear],
                            center: .center,
                            startRadius: 16,
                            endRadius: 120
                        )
                    )
                if entry.slot == .base {
                    CameraBodyArtworkView(
                        entry: entry,
                        isSelected: false,
                        size: CGSize(width: 140, height: 122),
                        showBadges: false
                    )
                } else {
                    FilmCartridgeArtworkView(
                        entry: entry,
                        isSelected: false,
                        size: CGSize(width: 128, height: 136),
                        coverDirectory: model.coverDirectory,
                        showBadges: false
                    )
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 220)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            Text(inspectorSpecLine(for: entry))
                .font(CameraUITheme.filmName(11, weight: .medium))
                .foregroundStyle(CameraUITheme.muted)
                .multilineTextAlignment(.center)
        }
    }

    private func inspectorSpecLine(for entry: LUTEntry) -> String {
        let slotLabel = entry.slot == .base ? "BASE · 相机底色" : "LOOK · 胶卷氛围"
        if let fileName = entry.fileName {
            return "\(slotLabel) · \(fileName)"
        }
        return slotLabel
    }

    // MARK: - Import sheet

    private var importOverlay: some View {
        ZStack {
            Color.black.opacity(0.62).ignoresSafeArea()
                .onTapGesture { showingImportSheet = false }
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text(L10n.tr("导入 LUT"))
                        .font(.system(size: 17, weight: .semibold))
                    Spacer()
                    Button { showingImportSheet = false } label: {
                        Image(systemName: "xmark").font(.system(size: 14, weight: .bold))
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text(L10n.tr("自定义名称（可选）")).font(.system(size: 12)).foregroundStyle(CameraUITheme.muted)
                    TextField("KODAK VISION3", text: $importName)
                        .font(CameraUITheme.filmName(13, weight: .medium))
                        .padding(.horizontal, 12)
                        .frame(height: 40)
                        .background(Color.black, in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(CameraUITheme.elevated, lineWidth: 1))
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text(L10n.tr("归属槽位")).font(.system(size: 12)).foregroundStyle(CameraUITheme.muted)
                    HStack(spacing: 8) {
                        importSlotButton(.base, title: L10n.tr("底色 · 相机"))
                        importSlotButton(.look, title: L10n.tr("氛围 · 胶卷"))
                    }
                }
                Button {
                    showingImportSheet = false
                    fileImporterPresented = true
                } label: {
                    Text(L10n.tr("确认放入防潮箱"))
                        .font(.system(size: 13, weight: .medium))
                        .frame(maxWidth: .infinity, minHeight: 42)
                        .foregroundStyle(CameraUITheme.record)
                        .background(Color(hex: 0x242428), in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(CameraUITheme.record, lineWidth: 1))
                }
                .disabled(!model.canAdjust || model.isImporting)
            }
            .foregroundStyle(CameraUITheme.text)
            .padding(16)
            .background(CameraUITheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .padding(.horizontal, 16)
        }
    }

    private func importSlotButton(_ slot: LUTSlot, title: String) -> some View {
        Button {
            importSlot = slot
        } label: {
            Text(title)
                .font(.system(size: 13, weight: importSlot == slot ? .medium : .regular))
                .frame(maxWidth: .infinity, minHeight: 38)
                .foregroundStyle(importSlot == slot ? CameraUITheme.text : CameraUITheme.muted)
                .background(importSlot == slot ? Color(hex: 0x242428) : Color.black, in: RoundedRectangle(cornerRadius: 6))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(importSlot == slot ? CameraUITheme.record : CameraUITheme.elevated, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Data

    private var baseEntries: [LUTEntry] {
        LUTEntry.builtIns.filter { $0.slot == .base } + model.importedLUTs.filter { $0.slot == .base }
    }

    private var lookEntries: [LUTEntry] {
        LUTEntry.builtIns.filter { $0.slot == .look }
            + model.importedLUTs.filter { $0.slot == .look && !$0.isTechnicalLogBase }
    }

    private var totalReadout: String {
        let count: Int
        switch shelfFilter {
        case .all: count = baseEntries.count + lookEntries.count
        case .base: count = baseEntries.count
        case .look: count = lookEntries.count
        }
        return "\(count) 个 LUT"
    }

    private func closeInspector() {
        inspectorEntry = nil
    }

    private func openWorkshop(for entry: LUTEntry) {
        closeInspector()
        workshopEntry = entry
    }

    private func performImport(_ urls: [URL]) async {
        let trimmedName = importName.trimmingCharacters(in: .whitespacesAndNewlines)
        if urls.count == 1, importSlot == .base || importSlot == .look {
            await model.importLUT(urls[0], slot: importSlot)
        } else {
            _ = await model.importLUTs(urls, preferredSlot: importSlot)
        }
        if urls.count == 1, !trimmedName.isEmpty,
           let entry = model.importedLUTs.last(where: { $0.slot == importSlot }) {
            model.renameLUT(entry, to: trimmedName)
        }
    }
}

private enum ShelfFilter: String, CaseIterable, Identifiable {
    case all, base, look
    var id: String { rawValue }
    @MainActor var title: String {
        switch self {
        case .all: return L10n.tr("全部")
        case .base: return L10n.tr("底色 · 相机")
        case .look: return L10n.tr("氛围 · 胶卷")
        }
    }
}

private enum ShelfSlot: Hashable {
    case item(LUTEntry)
    case empty(LUTSlot)
}

private struct ShelfItemButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .offset(y: configuration.isPressed ? 1 : 0)
            .animation(CameraUITheme.detentAnimation, value: configuration.isPressed)
    }
}