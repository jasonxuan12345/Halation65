import SwiftUI
#if canImport(PhotosUI) && canImport(UIKit)
import PhotosUI
#endif
#if canImport(UIKit)
import UIKit
#endif

struct FilmWorkshopView: View {
    var model: CameraUIModel
    let entry: LUTEntry
    var onSaved: ((LUTEntry) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var draft: CartridgeAppearance
    @State private var selectedTab: WorkshopTab = .palette
    @State private var heroPreviewLarge = true
    @State private var undoStack: [CartridgeAppearance] = []
    @State private var redoStack: [CartridgeAppearance] = []
    @State private var showCoverPicker = false
    @State private var toastMessage: String?
    @State private var toastToken = 0
#if canImport(PhotosUI) && canImport(UIKit)
    @State private var photoPickerItem: PhotosPickerItem?
#endif

    private static let paperPalette = ["#EFE7D8", "#D6BE9B", "#DDD9CF", "#262523"]
    private static let accentPalette = [
        "#5C4030", "#6D8EA0", "#9E3D52", "#2F664A", "#B89B5E",
        "#8E2454", "#4A3828", "#1C2A44", "#C98F3A", "#7A6E5C",
    ]

    init(model: CameraUIModel, entry: LUTEntry, onSaved: ((LUTEntry) -> Void)? = nil) {
        self.model = model
        self.entry = entry
        self.onSaved = onSaved
        let seed = entry.cartridgeAppearance ?? CartridgeAppearance.automatic(for: entry)
        _draft = State(initialValue: seed)
    }

    private var canUndo: Bool { !undoStack.isEmpty }
    private var canRedo: Bool { !redoStack.isEmpty }
    private var smallPreviewSize: CGSize {
        heroPreviewLarge ? CGSize(width: 64, height: 78) : CGSize(width: 48, height: 58)
    }

    var body: some View {
        ZStack(alignment: .top) {
            CameraUITheme.surface.ignoresSafeArea()
            VStack(spacing: 0) {
                headerBar
                previewStage
                toolBar
                tabPicker
                editorPane
            }
            if let toastMessage {
                toastBanner(toastMessage)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .sheet(isPresented: $showCoverPicker) { coverPickerSheet }
#if canImport(PhotosUI) && canImport(UIKit)
        .onChange(of: photoPickerItem) { _, item in
            guard let item else { return }
            Task { await importPhotoItem(item) }
        }
#endif
        .tint(CameraUITheme.accent)
        .preferredColorScheme(.dark)
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 8) {
            Button(L10n.tr("取消")) { dismiss() }
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(CameraUITheme.muted)
            Spacer(minLength: 0)
            Text(L10n.tr("胶卷工坊"))
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(CameraUITheme.text)
            Spacer(minLength: 0)
            Menu {
                Button(L10n.tr("复制外观")) {
                    model.copiedCartridgeAppearance = draft
                    showToast(L10n.tr("已复制外观"))
                }
                Button(L10n.tr("粘贴外观")) {
                    guard let copied = model.copiedCartridgeAppearance else { return }
                    mutateDraft { $0 = $0.applyingStyle(from: copied) }
                    showToast(L10n.tr("已粘贴外观"))
                }
                .disabled(model.copiedCartridgeAppearance == nil)
                Button(L10n.tr("应用到全部自导入")) {
                    model.applyAppearanceToAllImported(draft)
                    showToast(L10n.tr("已应用到全部自导入"))
                }
                Button(L10n.tr("恢复默认")) {
                    mutateDraft { $0 = CartridgeAppearance.automatic(for: entry) }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(CameraUITheme.text)
                    .frame(width: 44, height: 44)
            }
            Button(L10n.tr("保存"), action: save)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(CameraUITheme.record)
                .disabled(!model.canAdjust)
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 4)
    }

    // MARK: - Preview

    private var previewStage: some View {
        VStack(spacing: 10) {
            HStack(alignment: .bottom, spacing: 16) {
                VStack(spacing: 8) {
                    FilmCartridgeArtworkView(
                        entry: entry,
                        isSelected: false,
                        size: CGSize(width: 132, height: 164),
                        appearanceOverride: draft,
                        coverDirectory: model.coverDirectory,
                        showBadges: false
                    )
                    VStack(spacing: 2) {
                        Text(entry.name)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(CameraUITheme.text)
                            .lineLimit(1)
                        if let fileName = entry.fileName {
                            Text(fileName)
                                .font(CameraUITheme.filmName(11, weight: .medium))
                                .foregroundStyle(CameraUITheme.muted)
                                .lineLimit(1)
                        }
                    }
                }
                Button {
                    heroPreviewLarge.toggle()
                } label: {
                    VStack(spacing: 6) {
                        FilmCartridgeArtworkView(
                            entry: entry,
                            isSelected: false,
                            size: smallPreviewSize,
                            appearanceOverride: draft,
                            coverDirectory: model.coverDirectory,
                            showBadges: false
                        )
                        Text(heroPreviewLarge ? "64px" : "48px")
                            .cameraNumericFont(10)
                            .foregroundStyle(CameraUITheme.muted)
                    }
                    .padding(8)
                    .background(CameraUITheme.panel, in: RoundedRectangle(cornerRadius: 10))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10)
                            .stroke(CameraUITheme.outline, lineWidth: 1)
                    }
                }
                .buttonStyle(.plain)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 16)
            .padding(.top, 8)
        }
        .padding(.bottom, 8)
        .background(CameraUITheme.panel.opacity(0.35))
    }

    private var toolBar: some View {
        HStack(spacing: 10) {
            workshopToolButton(L10n.tr("随机搭配"), symbol: "shuffle") { randomizeUnlocked() }
            workshopToolButton(L10n.tr("撤销"), symbol: "arrow.uturn.backward") { undo() }
                .disabled(!canUndo)
            workshopToolButton(L10n.tr("重做"), symbol: "arrow.uturn.forward") { redo() }
                .disabled(!canRedo)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var tabPicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(WorkshopTab.allCases) { tab in
                    Button { selectedTab = tab } label: {
                        Text(tab.title)
                            .font(.system(size: 13, weight: selectedTab == tab ? .semibold : .regular))
                            .foregroundStyle(selectedTab == tab ? CameraUITheme.text : CameraUITheme.muted)
                            .padding(.horizontal, 14)
                            .frame(height: 34)
                            .background(selectedTab == tab ? CameraUITheme.elevated : CameraUITheme.panel, in: Capsule())
                            .overlay {
                                if selectedTab == tab {
                                    Capsule().stroke(CameraUITheme.record, lineWidth: 1)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
        }
        .padding(.bottom, 8)
    }

    @ViewBuilder
    private var editorPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                switch selectedTab {
                case .palette: paletteEditor
                case .cover: coverEditor
                case .text: textEditor
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 32)
        }
        .scrollIndicators(.hidden)
        .background(CameraUITheme.recessed)
    }

    // MARK: - Tab editors

    private var paletteEditor: some View {
        VStack(alignment: .leading, spacing: 16) {
            sectionHeader(L10n.tr("基础纸色"))
            paperSwatchRow(selection: draft.labelBgHex) { hex in
                mutateDraft { $0.labelBgHex = hex }
            }
            sectionHeader(L10n.tr("个性色带"))
            accentSwatchGrid(selection: draft.accentHex) { hex in
                mutateDraft { $0.accentHex = hex }
            }
            sectionHeader(L10n.tr("色带样式"))
            optionRow("斜切", selected: draft.stripe == .diagonal) {
                mutateDraft { $0.stripe = .diagonal }
            }
            optionRow("横带", selected: draft.stripe == .single) {
                mutateDraft { $0.stripe = .single }
            }
            optionRow("双线", selected: draft.stripe == .double) {
                mutateDraft { $0.stripe = .double }
            }
            optionRow("无色带", selected: draft.stripe == .none) {
                mutateDraft { $0.stripe = .none }
            }
        }
        .padding(.top, 12)
    }

    private var coverEditor: some View {
        VStack(alignment: .leading, spacing: 16) {
            sectionHeader(L10n.tr("卷标封面"))
            optionRow("分装卷版式（无色带图）", selected: draft.motif == .none) {
                mutateDraft {
                    $0.motif = .none
                    $0.customImageFileName = nil
                }
            }
            optionRow("自定义封面图", selected: draft.motif == .customImage) {
                showCoverPicker = true
            }
            sectionHeader(L10n.tr("内置封面预设"))
            HStack(spacing: 12) {
                ForEach(1...3, id: \.self) { index in
                    Button { applyBuiltInCover(index) } label: {
                        coverThumbnail(index: index)
                    }
                    .buttonStyle(.plain)
                }
            }
#if canImport(PhotosUI) && canImport(UIKit)
            let importFromAlbumTitle = L10n.tr("从相册导入")
            PhotosPicker(selection: $photoPickerItem, matching: .images, photoLibrary: .shared()) {
                Label(importFromAlbumTitle, systemImage: "photo.on.rectangle")
                    .font(.system(size: 14, weight: .medium))
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(CameraUITheme.panel, in: RoundedRectangle(cornerRadius: 8))
            }
#endif
        }
        .padding(.top, 12)
    }

    private var textEditor: some View {
        VStack(alignment: .leading, spacing: 16) {
            sectionHeader(L10n.tr("卷标文字"))
            HStack(spacing: 8) {
                TextField(L10n.tr("短标题"), text: shortTitleBinding)
                    .font(CameraUITheme.filmName(14, weight: .medium))
                    .padding(12)
                    .background(CameraUITheme.panel, in: RoundedRectangle(cornerRadius: 8))
                Button {
                    mutateDraft { $0.shortTitle = nil }
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .foregroundStyle(CameraUITheme.muted)
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
            }
            sectionHeader(L10n.tr("副标 / ISO"))
            ForEach(SubtextPreset.allCases) { preset in
                optionRow(preset.title, selected: draft.subtext == preset.value) {
                    mutateDraft { $0.subtext = preset.value }
                }
            }
            sectionHeader(L10n.tr("文字排版"))
            optionRow("居中", selected: draft.textAlign == .center) {
                mutateDraft { $0.textAlign = .center }
            }
            optionRow("左对齐", selected: draft.textAlign == .left) {
                mutateDraft { $0.textAlign = .left }
            }
            optionRow("竖排", selected: draft.textAlign == .vertical) {
                mutateDraft { $0.textAlign = .vertical }
            }
        }
        .padding(.top, 12)
    }

    // MARK: - Cover picker

    private var coverPickerSheet: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                Text(L10n.tr("选择卷标主图"))
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(CameraUITheme.text)
                HStack(spacing: 12) {
                    ForEach(1...3, id: \.self) { index in
                        Button { applyBuiltInCover(index) } label: {
                            coverThumbnail(index: index)
                        }
                        .buttonStyle(.plain)
                    }
                }
#if canImport(PhotosUI) && canImport(UIKit)
                let pickFromAlbumTitle = L10n.tr("从相册选择")
                PhotosPicker(selection: $photoPickerItem, matching: .images, photoLibrary: .shared()) {
                    Label(pickFromAlbumTitle, systemImage: "photo.on.rectangle")
                        .font(.system(size: 14, weight: .medium))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(CameraUITheme.panel, in: RoundedRectangle(cornerRadius: 8))
                }
#endif
                Spacer(minLength: 0)
            }
            .padding(20)
            .background(CameraUITheme.surface)
            .navigationTitle(L10n.tr("自选主图"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.tr("关闭")) { showCoverPicker = false }
                }
            }
        }
        .presentationDetents([.medium])
        .preferredColorScheme(.dark)
    }

    @ViewBuilder
    private func coverThumbnail(index: Int) -> some View {
#if canImport(UIKit)
        if let image = Self.bundledCoverImage(index: index) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: 72, height: 96)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(CameraUITheme.outline, lineWidth: 1)
                }
        } else {
            CameraUITheme.panel.frame(width: 72, height: 96)
        }
#else
        CameraUITheme.panel.frame(width: 72, height: 96)
#endif
    }

    // MARK: - Helpers

    private var shortTitleBinding: Binding<String> {
        Binding(
            get: { draft.shortTitle ?? "" },
            set: { newValue in
                let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                draft.shortTitle = trimmed.isEmpty ? nil : String(trimmed.prefix(18))
            }
        )
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(CameraUITheme.text)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func optionRow(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title)
                    .font(.system(size: 14, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? CameraUITheme.text : CameraUITheme.muted)
                Spacer()
                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(CameraUITheme.record)
                }
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 40)
            .background(selected ? CameraUITheme.panel : Color.clear, in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
    }

    private func paperSwatchRow(selection: String, onPick: @escaping (String) -> Void) -> some View {
        HStack(spacing: 10) {
            ForEach(Self.paperPalette, id: \.self) { hex in
                swatchButton(hex: hex, selected: selection.uppercased() == hex.uppercased(), onPick: onPick)
            }
        }
    }

    private func accentSwatchGrid(selection: String, onPick: @escaping (String) -> Void) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 32), spacing: 10)], spacing: 10) {
            ForEach(Self.accentPalette, id: \.self) { hex in
                swatchButton(hex: hex, selected: selection.uppercased() == hex.uppercased(), onPick: onPick)
            }
        }
    }

    private func swatchButton(hex: String, selected: Bool, onPick: @escaping (String) -> Void) -> some View {
        Button { onPick(hex) } label: {
            Circle()
                .fill(workshopColor(hex))
                .frame(width: 28, height: 28)
                .overlay {
                    if selected {
                        Circle().stroke(CameraUITheme.record, lineWidth: 2)
                    }
                }
        }
        .buttonStyle(.plain)
    }

    private func workshopToolButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: 13, weight: .medium))
                .frame(maxWidth: .infinity, minHeight: 40)
                .background(CameraUITheme.panel, in: RoundedRectangle(cornerRadius: 8))
                .foregroundStyle(CameraUITheme.text)
        }
        .buttonStyle(.plain)
    }

    private func toastBanner(_ message: String) -> some View {
        Text(message)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(CameraUITheme.text)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(CameraUITheme.panel.opacity(0.95), in: Capsule())
            .overlay(Capsule().stroke(CameraUITheme.record.opacity(0.6), lineWidth: 1))
            .padding(.top, 56)
    }

    private func showToast(_ message: String) {
        toastToken &+= 1
        let token = toastToken
        withAnimation(reduceMotion ? nil : CameraUITheme.detentAnimation) {
            toastMessage = message
        }
        Task {
            try? await Task.sleep(for: .seconds(1.6))
            await MainActor.run {
                guard token == toastToken else { return }
                withAnimation(reduceMotion ? nil : CameraUITheme.detentAnimation) {
                    toastMessage = nil
                }
            }
        }
    }

    private func mutateDraft(_ transform: (inout CartridgeAppearance) -> Void) {
        var next = draft
        transform(&next)
        guard next != draft else { return }
        undoStack.append(draft)
        if undoStack.count > 40 { undoStack.removeFirst() }
        redoStack.removeAll()
        draft = next
    }

    private func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(draft)
        draft = previous
    }

    private func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(draft)
        draft = next
    }

    private func randomizeUnlocked() {
        mutateDraft { appearance in
            appearance.labelBgHex = Self.paperPalette.randomElement() ?? appearance.labelBgHex
            appearance.accentHex = Self.accentPalette.randomElement() ?? appearance.accentHex
            appearance.stripe = CartridgeAppearance.StripeStyle.allCases.randomElement() ?? appearance.stripe
            appearance.motif = .none
            appearance.customImageFileName = nil
            appearance.subtext = SubtextPreset.allCases.randomElement()?.value ?? appearance.subtext
            appearance.textAlign = CartridgeAppearance.TextAlign.allCases.randomElement() ?? appearance.textAlign
            appearance.capStyle = .darkMetal
            appearance.tongueStyle = .amber
            appearance.tongueLength = .standard
            appearance.wrapStyle = .full
        }
    }

    private func save() {
        guard model.canAdjust else { return }
        model.updateLUTAppearance(entry, to: draft)
        if let updated = model.importedLUTs.first(where: { $0.id == entry.id }) {
            onSaved?(updated)
        } else {
            var saved = entry
            saved.cartridgeAppearance = draft
            onSaved?(saved)
        }
        dismiss()
    }

    private func applyBuiltInCover(_ index: Int) {
#if canImport(UIKit)
        guard let data = Self.bundledCoverJPEG(index: index) else { return }
        Task {
            do {
                let name = try model.saveCartridgeCoverImageData(data, for: entry.id)
                await MainActor.run {
                    mutateDraft {
                        $0.motif = .customImage
                        $0.customImageFileName = name
                    }
                    showCoverPicker = false
                }
            } catch {
                await MainActor.run { model.errorMessage = error.localizedDescription }
            }
        }
#endif
    }

#if canImport(PhotosUI) && canImport(UIKit)
    private func importPhotoItem(_ item: PhotosPickerItem) async {
        guard let data = try? await item.loadTransferable(type: Data.self) else { return }
        do {
            let name = try model.saveCartridgeCoverImageData(data, for: entry.id)
            await MainActor.run {
                mutateDraft {
                    $0.motif = .customImage
                    $0.customImageFileName = name
                }
                photoPickerItem = nil
                showCoverPicker = false
            }
        } catch {
            await MainActor.run { model.errorMessage = error.localizedDescription }
        }
    }
#endif

#if canImport(UIKit)
    private static func bundledCoverImage(index: Int) -> UIImage? {
        guard let data = bundledCoverJPEG(index: index) else { return nil }
        return UIImage(data: data)
    }

    private static func bundledCoverJPEG(index: Int) -> Data? {
        let name = "workshop_cover_\(index)"
        let subdirectories: [String?] = [nil, "Resources", "UI/Resources"]
        for subdirectory in subdirectories {
            if let url = Bundle.main.url(forResource: name, withExtension: "jpg", subdirectory: subdirectory),
               let data = try? Data(contentsOf: url) {
                return data
            }
        }
        return nil
    }
#endif
}

private enum WorkshopTab: String, CaseIterable, Identifiable {
    case palette, cover, text

    var id: String { rawValue }

    @MainActor var title: String {
        switch self {
        case .palette: return L10n.tr("纸色色带")
        case .cover: return L10n.tr("封面图片")
        case .text: return L10n.tr("卷标文字")
        }
    }
}

private enum SubtextPreset: String, CaseIterable, Identifiable {
    case mm35, custom, iso400, none

    var id: String { rawValue }

    @MainActor var title: String {
        switch self {
        case .mm35: return "35MM"
        case .custom: return "CUSTOM"
        case .iso400: return "400"
        case .none: return L10n.tr("无")
        }
    }

    var value: String {
        switch self {
        case .mm35: return "35MM"
        case .custom: return "CUSTOM"
        case .iso400: return "400"
        case .none: return ""
        }
    }
}

private func workshopColor(_ hex: String) -> Color {
    var body = hex.trimmingCharacters(in: .whitespacesAndNewlines)
    if body.hasPrefix("#") { body.removeFirst() }
    let value = UInt32(body, radix: 16) ?? 0x808080
    return Color(hex: value)
}