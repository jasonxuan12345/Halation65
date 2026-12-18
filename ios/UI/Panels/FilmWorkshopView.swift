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
    @State private var selectedTab: WorkshopTab = .body
    @State private var heroPreviewLarge = true
    @State private var undoStack: [CartridgeAppearance] = []
    @State private var redoStack: [CartridgeAppearance] = []
    @State private var lockBody = false
    @State private var lockWrap = false
    @State private var lockMotif = false
    @State private var lockStripe = false
    @State private var lockText = false
    @State private var lockTexture = false
    @State private var showCoverPicker = false
    @State private var toastMessage: String?
    @State private var toastToken = 0
#if canImport(PhotosUI) && canImport(UIKit)
    @State private var photoPickerItem: PhotosPickerItem?
#endif

    private static let labelPalette = ["#1C2A44", "#E6DDD0", "#275947", "#3A2C23", "#3D5266", "#252724", "#5A333D"]
    private static let accentPalette = ["#C8A85A", "#D8A2AD", "#EAE4D2", "#B89B5E", "#6D8EA0", "#B8BAB4", "#E53935"]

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
            Button("取消") { dismiss() }
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(CameraUITheme.muted)
            Spacer(minLength: 0)
            Text("胶卷工坊")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(CameraUITheme.text)
            Spacer(minLength: 0)
            Menu {
                Button("复制外观") {
                    model.copiedCartridgeAppearance = draft
                    showToast("已复制外观")
                }
                Button("粘贴外观") {
                    guard let copied = model.copiedCartridgeAppearance else { return }
                    mutateDraft { $0 = $0.applyingStyle(from: copied) }
                    showToast("已粘贴外观")
                }
                .disabled(model.copiedCartridgeAppearance == nil)
                Button("应用到全部自导入") {
                    model.applyAppearanceToAllImported(draft)
                    showToast("已应用到全部自导入")
                }
                Button("解锁全部锁定项") {
                    lockBody = false
                    lockWrap = false
                    lockMotif = false
                    lockStripe = false
                    lockText = false
                    lockTexture = false
                }
                Button("恢复默认") {
                    mutateDraft { $0 = CartridgeAppearance.automatic(for: entry) }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(CameraUITheme.text)
                    .frame(width: 44, height: 44)
            }
            Button("保存", action: save)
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
                                .font(CameraUITheme.mono(11))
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
                            .font(CameraUITheme.mono(10))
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
            workshopToolButton("随机搭配", symbol: "shuffle") { randomizeUnlocked() }
            workshopToolButton("撤销", symbol: "arrow.uturn.backward") { undo() }
                .disabled(!canUndo)
            workshopToolButton("重做", symbol: "arrow.uturn.forward") { redo() }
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
                case .body: bodyEditor
                case .wrap: wrapEditor
                case .pattern: patternEditor
                case .text: textEditor
                case .texture: textureEditor
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 32)
        }
        .scrollIndicators(.hidden)
        .background(CameraUITheme.recessed)
    }

    // MARK: - Tab editors

    private var bodyEditor: some View {
        VStack(alignment: .leading, spacing: 16) {
            sectionHeader("金属顶底盖", locked: lockBody) {
                Toggle("锁定罐体", isOn: $lockBody).labelsHidden()
            }
            optionRow("深枪灰", selected: draft.capStyle == .darkMetal) {
                mutateDraft { $0.capStyle = .darkMetal }
            }
            optionRow("磨砂银", selected: draft.capStyle == .silver) {
                mutateDraft { $0.capStyle = .silver }
            }
            optionRow("旧黄铜", selected: draft.capStyle == .brass) {
                mutateDraft { $0.capStyle = .brass }
            }
            sectionHeader("片头色泽")
            optionRow("琥珀片头", selected: draft.tongueStyle == .amber) {
                mutateDraft { $0.tongueStyle = .amber }
            }
            optionRow("暗绿片头", selected: draft.tongueStyle == .olive) {
                mutateDraft { $0.tongueStyle = .olive }
            }
            optionRow("烟灰透明", selected: draft.tongueStyle == .clear) {
                mutateDraft { $0.tongueStyle = .clear }
            }
            sectionHeader("片头长度")
            optionRow("标准", selected: draft.tongueLength == .standard) {
                mutateDraft { $0.tongueLength = .standard }
            }
            optionRow("短片头", selected: draft.tongueLength == .short) {
                mutateDraft { $0.tongueLength = .short }
            }
            optionRow("无片头", selected: draft.tongueLength == .none) {
                mutateDraft { $0.tongueLength = .none }
            }
        }
        .padding(.top, 12)
    }

    private var wrapEditor: some View {
        VStack(alignment: .leading, spacing: 16) {
            sectionHeader("底纸色彩", locked: lockWrap) {
                Toggle("锁定包装", isOn: $lockWrap).labelsHidden()
            }
            colorSwatchRow(selection: draft.labelBgHex) { hex in
                mutateDraft { $0.labelBgHex = hex }
            }
            sectionHeader("包装样式")
            optionRow("全包", selected: draft.wrapStyle == .full) {
                mutateDraft { $0.wrapStyle = .full }
            }
            optionRow("半包", selected: draft.wrapStyle == .half) {
                mutateDraft { $0.wrapStyle = .half }
            }
            optionRow("双拼", selected: draft.wrapStyle == .split) {
                mutateDraft { $0.wrapStyle = .split }
            }
        }
        .padding(.top, 12)
    }

    private var patternEditor: some View {
        VStack(alignment: .leading, spacing: 16) {
            sectionHeader("主图", locked: lockMotif) {
                Toggle("锁定主图", isOn: $lockMotif).labelsHidden()
            }
            motifRow(.none, title: "无")
            motifRow(.skyline, title: "城市")
            motifRow(.mountain, title: "山峰")
            motifRow(.sakura, title: "樱花")
            motifRow(.wave, title: "波浪")
            optionRow("自选图", selected: draft.motif == .customImage) {
                showCoverPicker = true
            }
            sectionHeader("装饰线", locked: lockStripe) {
                Toggle("锁定装饰线", isOn: $lockStripe).labelsHidden()
            }
            optionRow("无", selected: draft.stripe == .none) {
                mutateDraft { $0.stripe = .none }
            }
            optionRow("单线", selected: draft.stripe == .single) {
                mutateDraft { $0.stripe = .single }
            }
            optionRow("双线", selected: draft.stripe == .double) {
                mutateDraft { $0.stripe = .double }
            }
            optionRow("斜切", selected: draft.stripe == .diagonal) {
                mutateDraft { $0.stripe = .diagonal }
            }
            sectionHeader("线条配色")
            colorSwatchRow(selection: draft.accentHex) { hex in
                mutateDraft { $0.accentHex = hex }
            }
        }
        .padding(.top, 12)
    }

    private var textEditor: some View {
        VStack(alignment: .leading, spacing: 16) {
            sectionHeader("卷标文字", locked: lockText) {
                Toggle("锁定文字", isOn: $lockText).labelsHidden()
            }
            HStack(spacing: 8) {
                TextField("短标题", text: shortTitleBinding)
                    .font(CameraUITheme.mono(14))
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
            sectionHeader("副标 / ISO")
            ForEach(SubtextPreset.allCases) { preset in
                optionRow(preset.title, selected: draft.subtext == preset.value) {
                    mutateDraft { $0.subtext = preset.value }
                }
            }
            sectionHeader("文字排版")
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

    private var textureEditor: some View {
        VStack(alignment: .leading, spacing: 16) {
            sectionHeader("纸面工艺", locked: lockTexture) {
                Toggle("锁定质感", isOn: $lockTexture).labelsHidden()
            }
            optionRow("哑光棉纸", selected: draft.paperFinish == .matte) {
                mutateDraft { $0.paperFinish = .matte }
            }
            optionRow("微绸金属", selected: draft.paperFinish == .satin) {
                mutateDraft { $0.paperFinish = .satin }
            }
            optionRow("粗纹牛皮", selected: draft.paperFinish == .textured) {
                mutateDraft { $0.paperFinish = .textured }
            }
            sectionHeader("做旧磨损")
            optionRow("全新", selected: draft.wearLevel == .mint) {
                mutateDraft { $0.wearLevel = .mint }
            }
            optionRow("轻微", selected: draft.wearLevel == .light) {
                mutateDraft { $0.wearLevel = .light }
            }
            optionRow("复古", selected: draft.wearLevel == .vintage) {
                mutateDraft { $0.wearLevel = .vintage }
            }
        }
        .padding(.top, 12)
    }

    // MARK: - Cover picker

    private var coverPickerSheet: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                Text("选择卷标主图")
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
                PhotosPicker(selection: $photoPickerItem, matching: .images, photoLibrary: .shared()) {
                    Label("从相册选择", systemImage: "photo.on.rectangle")
                        .font(.system(size: 14, weight: .medium))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(CameraUITheme.panel, in: RoundedRectangle(cornerRadius: 8))
                }
#endif
                Spacer(minLength: 0)
            }
            .padding(20)
            .background(CameraUITheme.surface)
            .navigationTitle("自选主图")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { showCoverPicker = false }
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

    private func motifRow(_ kind: CartridgeAppearance.MotifKind, title: String) -> some View {
        optionRow(title, selected: draft.motif == kind) {
            mutateDraft { $0.motif = kind }
        }
    }

    private func sectionHeader(_ title: String, locked: Bool = false, @ViewBuilder trailing: () -> some View = { EmptyView() }) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(CameraUITheme.text)
            if locked {
                Image(systemName: "lock.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(CameraUITheme.record)
            }
            Spacer()
            trailing()
        }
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

    private func colorSwatchRow(selection: String, onPick: @escaping (String) -> Void) -> some View {
        HStack(spacing: 10) {
            ForEach(Self.labelPalette, id: \.self) { hex in
                Button { onPick(hex) } label: {
                    Circle()
                        .fill(workshopColor(hex))
                        .frame(width: 28, height: 28)
                        .overlay {
                            if selection.uppercased() == hex.uppercased() {
                                Circle().stroke(CameraUITheme.record, lineWidth: 2)
                            }
                        }
                }
                .buttonStyle(.plain)
            }
        }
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
            .font(CameraUITheme.mono(12))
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
            if !lockBody {
                appearance.capStyle = CartridgeAppearance.CapStyle.allCases.randomElement() ?? appearance.capStyle
                appearance.tongueStyle = CartridgeAppearance.TongueStyle.allCases.randomElement() ?? appearance.tongueStyle
                appearance.tongueLength = CartridgeAppearance.TongueLength.allCases.randomElement() ?? appearance.tongueLength
            }
            if !lockWrap {
                appearance.labelBgHex = Self.labelPalette.randomElement() ?? appearance.labelBgHex
                appearance.wrapStyle = CartridgeAppearance.WrapStyle.allCases.randomElement() ?? appearance.wrapStyle
            }
            if !lockMotif, appearance.motif != .customImage {
                let choices = CartridgeAppearance.MotifKind.allCases.filter { $0 != .customImage }
                appearance.motif = choices.randomElement() ?? appearance.motif
            }
            if !lockStripe {
                appearance.stripe = CartridgeAppearance.StripeStyle.allCases.randomElement() ?? appearance.stripe
                appearance.accentHex = Self.accentPalette.randomElement() ?? appearance.accentHex
            }
            if !lockText {
                appearance.subtext = SubtextPreset.allCases.randomElement()?.value ?? appearance.subtext
                appearance.textAlign = CartridgeAppearance.TextAlign.allCases.randomElement() ?? appearance.textAlign
            }
            if !lockTexture {
                appearance.paperFinish = CartridgeAppearance.PaperFinish.allCases.randomElement() ?? appearance.paperFinish
                appearance.wearLevel = CartridgeAppearance.WearLevel.allCases.randomElement() ?? appearance.wearLevel
            }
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
    case body, wrap, pattern, text, texture

    var id: String { rawValue }

    var title: String {
        switch self {
        case .body: return "罐体"
        case .wrap: return "包装"
        case .pattern: return "图案"
        case .text: return "文字"
        case .texture: return "质感"
        }
    }
}

private enum SubtextPreset: String, CaseIterable, Identifiable {
    case iso400, iso800t, lut, none

    var id: String { rawValue }

    var title: String {
        switch self {
        case .iso400: return "400"
        case .iso800t: return "800T"
        case .lut: return "LUT"
        case .none: return "无"
        }
    }

    var value: String {
        switch self {
        case .iso400: return "400"
        case .iso800t: return "800T"
        case .lut: return "LUT"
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