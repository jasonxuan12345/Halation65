import SwiftUI

struct AdjustmentPanel: View {
    @Bindable var model: CameraUIModel
    var landscape: Bool
    var bottomSafeArea: CGFloat = 0
    var onHandleDragChanged: ((CGFloat) -> Void)? = nil
    var onHandleDragEnded: ((CGFloat, CGFloat) -> Void)? = nil
    var onHandleDragCancelled: (() -> Void)? = nil
    @Namespace private var tabNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var adjustmentResetTick = 0

    private var tabAnimation: Animation? {
        reduceMotion ? nil : CameraUITheme.selectionAnimation
    }

    var body: some View {
        VStack(spacing: 0) {
            grabber
            header
            lutTabBar.padding(.top, 4)
            tabBody
                .padding(.top, 8)
        }
        .padding(.horizontal, landscape ? 12 : 16)
        .padding(.top, landscape ? 8 : 4)
        .padding(.bottom, landscape ? 0 : max(8, bottomSafeArea))
        .background(
            CameraUITheme.panel,
            in: UnevenRoundedRectangle(
                topLeadingRadius: landscape ? 16 : 28,
                bottomLeadingRadius: 0,
                bottomTrailingRadius: 0,
                topTrailingRadius: landscape ? 16 : 28,
                style: .continuous
            )
        )
        .disabled(!model.canAdjust)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(model.panel == .adjustments ? "panel.adjustments" : "")
        .accessibilityHidden(model.panel != .adjustments)
        .sensoryFeedback(CameraUITheme.Haptic.reset, trigger: adjustmentResetTick) { _, _ in model.preferences.haptics }
    }

    private var handleDragModifier: AdjustmentHandleDragModifier {
        AdjustmentHandleDragModifier(
            enabled: !landscape && (onHandleDragChanged != nil || onHandleDragEnded != nil || onHandleDragCancelled != nil),
            onChanged: onHandleDragChanged,
            onEnded: onHandleDragEnded,
            onCancelled: onHandleDragCancelled
        )
    }

    private var grabber: some View {
        Capsule()
            .fill(CameraUITheme.muted.opacity(0.4))
            .frame(width: 36, height: 4)
            .padding(.top, landscape ? 0 : 4)
            .frame(maxWidth: .infinity, minHeight: landscape ? 12 : 20)
            .contentShape(Rectangle())
            .modifier(handleDragModifier)
            .accessibilityHidden(true)
    }

    private var header: some View {
        HStack {
            HStack {
                Text(L10n.tr("双 LUT 调色"))
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(CameraUITheme.text)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
            .modifier(handleDragModifier)

            HStack(spacing: 8) {
                Button {
                    model.resetAdjustment()
                    if model.preferences.haptics { adjustmentResetTick += 1 }
                } label: {
                    Text(L10n.tr("重置"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(CameraUITheme.muted)
                        .padding(.horizontal, 12)
                        .frame(height: 28)
                        .background(CameraUITheme.recessed, in: Capsule())
                        .recessedWell(cornerRadius: 14)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(CameraPressStyle())
                Button { model.show(nil) } label: {
                    Text(L10n.tr("完成"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(CameraUITheme.text)
                        .padding(.horizontal, 12)
                        .frame(height: 28)
                        .background(CameraUITheme.elevated, in: Capsule())
                        .tactileCap(cornerRadius: 14)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(CameraPressStyle())
            }
        }
        .padding(.top, 4)
    }

    private var lutTabBar: some View {
        HStack(spacing: 16) {
            ForEach(AdjustmentTab.allCases) { tab in
                Button {
                    withAnimation(tabAnimation) { model.adjustmentTab = tab }
                } label: {
                    Text(tab.localizedTitle)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(model.adjustmentTab == tab ? CameraUITheme.text : CameraUITheme.muted)
                        .frame(minWidth: 44, minHeight: 44, alignment: .center)
                        .contentShape(Rectangle())
                        .overlay(alignment: .bottom) {
                            if model.adjustmentTab == tab {
                                Capsule()
                                    .fill(Color.white)
                                    .frame(height: 2)
                                    .matchedGeometryEffect(id: "lut-tab-underline", in: tabNamespace)
                            }
                        }
                }
                .buttonStyle(CameraSubtlePressStyle())
                .accessibilityAddTraits(.isButton)
                .accessibilityIdentifier("adjustments.tab.\(tab.rawValue)")
                .accessibilityAddTraits(model.adjustmentTab == tab ? [.isSelected] : [])
            }
            Spacer(minLength: 0)
        }
        .overlay(alignment: .bottom) {
            Rectangle().fill(CameraUITheme.outline).frame(height: 0.5)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("adjustments.tabs")
    }

    private var tabBody: some View {
        ScrollView {
            switch model.adjustmentTab {
            case .color:
                ColorControls(model: model, landscape: landscape)
                    .padding(.bottom, landscape ? 20 : 28)
            case .texture:
                TextureControls(model: model)
                    .padding(.bottom, 20)
            case .optical:
                OpticalControls(model: model)
                    .padding(.bottom, landscape ? 20 : 28)
            case .whiteBalance:
                WhiteBalanceControls(model: model)
                    .padding(.bottom, landscape ? 20 : 28)
            }
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
        .accessibilityIdentifier("adjustments.scroll")
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(reduceMotion ? nil : CameraUITheme.crossfadeAnimation, value: model.adjustmentTab)
    }

    fileprivate static func luts(for slot: LUTSlot, model: CameraUIModel) -> [LUTEntry] {
        let imported = model.importedLUTs.filter { $0.slot == slot && (slot != .look || !$0.isTechnicalLogBase) }
        let builtIn = LUTEntry.builtIns.filter { $0.slot == slot }
        return builtIn + imported
    }

    fileprivate static let recommendationGold = Color(hex: 0xD9A441)

    fileprivate static let recommendedLooksByBase: [String: [String: String]] = [
        "lumix-standard": [
            "kodak-gold-200": L10n.tr("阳光旅行"),
            "fuji-classic-neg": L10n.tr("怀旧街景"),
            "fuji-astia": L10n.tr("清新人像"),
        ],
        "fuji-standard": [
            "fuji-classic-neg": L10n.tr("复古日常"),
            "fuji-classic-chrome": L10n.tr("纪实街拍"),
            "fuji-velvia": L10n.tr("鲜艳风光"),
        ],
        "arri-classic-709": [
            "fuji-eterna": L10n.tr("柔和电影"),
            "fuji-classic-chrome": L10n.tr("低饱和叙事"),
            "kodak-portra-400": L10n.tr("暖调人像"),
        ],
        "hasselblad-standard": [
            "kodak-portra-160": L10n.tr("细腻肤色"),
            "kodak-portra-400": L10n.tr("柔和人像"),
            "fuji-pro-neg-std": L10n.tr("棚拍人像"),
        ],
        "leica-classic": [
            "kodak-trix-400": L10n.tr("黑白街拍"),
            "kodachrome-64": L10n.tr("复古人文"),
            "fuji-classic-chrome": L10n.tr("冷静纪实"),
        ],
        "olympus-om": [
            "kodak-gold-200": L10n.tr("暖阳日常"),
            "kodak-ektar-100": L10n.tr("明快旅行"),
            "fuji-velvia": L10n.tr("浓郁风光"),
        ],
    ]

    fileprivate static func recommendedLookReason(baseID: String, lookID: String) -> String? {
        recommendedLooksByBase[baseID]?[lookID]
    }
}

private enum ColorShelfSlot: String, CaseIterable, Identifiable {
    case camera, lens, film
    var id: String { rawValue }
    @MainActor var title: String {
        switch self {
        case .camera: L10n.tr("相机")
        case .lens: L10n.tr("镜头")
        case .film: L10n.tr("胶卷")
        }
    }
}

private struct ColorControls: View {
    @Bindable var model: CameraUIModel
    var landscape: Bool
    @State private var colorShelf: ColorShelfSlot = .camera
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 12) {
            colorShelfSwitcher
            switch colorShelf {
            case .camera:
                lutColorRow(
                    title: L10n.tr("底色 · 相机"),
                    slot: .base,
                    strength: model.gradeBinding(\.baseStrength),
                    selectedID: model.grade.baseID
                )
            case .lens:
                lensColorRow
            case .film:
                lutColorRow(
                    title: L10n.tr("氛围 · 胶卷"),
                    slot: .look,
                    strength: model.gradeBinding(\.lookStrength),
                    selectedID: model.grade.lookID
                )
            }
        }
    }

    private var colorShelfSwitcher: some View {
        HStack(spacing: 8) {
            ForEach(ColorShelfSlot.allCases) { slot in
                Button {
                    withAnimation(reduceMotion ? nil : CameraUITheme.selectionAnimation) {
                        colorShelf = slot
                    }
                } label: {
                    Text(slot.title)
                        .font(.system(size: 13, weight: colorShelf == slot ? .semibold : .regular))
                        .foregroundStyle(colorShelf == slot ? CameraUITheme.text : CameraUITheme.muted)
                        .frame(maxWidth: .infinity)
                        .frame(height: 34)
                        .background(colorShelf == slot ? CameraUITheme.elevated : CameraUITheme.panel, in: Capsule())
                        .overlay {
                            Capsule()
                                .stroke(CameraUITheme.record, lineWidth: 1)
                                .opacity(colorShelf == slot ? 1 : 0)
                        }
                }
                .buttonStyle(CameraSubtlePressStyle())
                .accessibilityAddTraits(colorShelf == slot ? [.isSelected] : [])
            }
        }
        .sensoryFeedback(CameraUITheme.Haptic.tick, trigger: colorShelf) { _, _ in model.preferences.haptics }
    }

    private var selectedLens: OpticalLensProfile {
        OpticalLensProfile.resolved(model.grade.lensID)
    }

    private var lensColorRow: some View {
        let profile = selectedLens
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                Text(L10n.tr("光学 · 镜头"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(CameraUITheme.text)
                    .fixedSize()
                Text(profile == .none ? L10n.tr("原生") : profile.displayName.uppercased())
                    .font(CameraUITheme.filmName(12, weight: .medium))
                    .foregroundStyle(CameraUITheme.muted)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(-1)
                Spacer(minLength: 4)
                Text(profile.formattedAperture(for: model.grade.lensStrength))
                    .cameraNumericFont(12)
                    .foregroundStyle(CameraUITheme.text)
                    .fixedSize()
            }
            .frame(minHeight: 18)
            LensProfileCarousel(model: model, selectedID: profile.id)
            LUTStrengthSlider(
                value: Binding(
                    get: { model.grade.lensStrength },
                    set: { model.setLensStrength($0) }
                ),
                defaultValue: 0.78,
                haptics: model.preferences.haptics,
                label: L10n.tr("镜头")
            )
            .disabled(profile == .none)
        }
    }

    private func lutColorRow(
        title: String,
        slot: LUTSlot,
        strength: Binding<Double>,
        selectedID: String
    ) -> some View {
        let selectedLookReason = slot == .look
            ? AdjustmentPanel.recommendedLookReason(baseID: model.grade.baseID, lookID: selectedID)
            : nil
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(CameraUITheme.text)
                        .fixedSize()
                    if let selectedLookReason {
                        Image(systemName: "star.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(AdjustmentPanel.recommendationGold)
                            .accessibilityHidden(true)
                        Text(selectedLookReason)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(CameraUITheme.muted)
                            .fixedSize()
                    }
                    Text(monoLUTName(selectedID))
                        .font(CameraUITheme.filmName(12, weight: .medium))
                        .foregroundStyle(CameraUITheme.muted)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .layoutPriority(-1)
                }
                Spacer(minLength: 4)
                Text("\(Int((strength.wrappedValue * 100).rounded()))%")
                    .cameraNumericFont(12)
                    .foregroundStyle(CameraUITheme.text)
                    .fixedSize()
            }
            .frame(minHeight: 18)
            FilmLUTCarousel(
                model: model,
                slot: slot,
                selectedID: selectedID,
                baseID: model.grade.baseID
            )
            LUTStrengthSlider(
                value: strength,
                defaultValue: slot == .base ? 1.0 : 0.5,
                haptics: model.preferences.haptics,
                label: slot == .base ? L10n.tr("底色 LUT 强度") : L10n.tr("氛围 LUT 强度")
            )
            .disabled(selectedID == LUTEntry.noneID)
        }
    }

    private func monoLUTName(_ id: String) -> String {
        id == LUTEntry.noneID ? L10n.tr("无") : model.lutName(id).uppercased()
    }
}

private struct TextureControls: View {
    @Bindable var model: CameraUIModel

    var body: some View {
        VStack(spacing: 16) {
            textureRow(L10n.tr("细节柔化"), \.deSharpen)
            textureRow(L10n.tr("局部反差"), \.microContrast)
            textureRow(L10n.tr("暗角"), \.vignette)
            textureRow(L10n.tr("光晕"), \.halation)
            textureRow(L10n.tr("颗粒"), \.grain)
        }
    }

    private func textureRow(_ title: String, _ path: WritableKeyPath<GradeSettings, Double>) -> some View {
        let binding = model.gradeBinding(path)
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(CameraUITheme.text)
                Spacer()
                Text("\(Int((binding.wrappedValue * 100).rounded()))%")
                    .cameraNumericFont(12)
                    .foregroundStyle(CameraUITheme.text)
                    .frame(minWidth: 36, alignment: .trailing)
            }
            OpticalRulerSlider(value: binding, haptics: model.preferences.haptics)
                .accessibilityLabel(title)
                .accessibilityIdentifier("dial.\(title)")
        }
    }
}

private struct OpticalControls: View {
    @Bindable var model: CameraUIModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var opticalResetTick = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L10n.tr("柔光滤镜"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(CameraUITheme.text)
                Spacer()
                Button {
                    withAnimation(reduceMotion ? nil : CameraUITheme.selectionAnimation) {
                        model.resetOpticalFilters()
                    }
                    if model.preferences.haptics { opticalResetTick += 1 }
                } label: {
                    Text(L10n.tr("重置"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(CameraUITheme.muted)
                        .padding(.horizontal, 12)
                        .frame(height: 28)
                        .background(CameraUITheme.recessed, in: Capsule())
                        .recessedWell(cornerRadius: 14)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(CameraPressStyle())
                .disabled(!model.canAdjust)
                .accessibilityIdentifier("optical.reset")
            }

            HStack(spacing: 12) {
                ForEach(DiffusionFilterType.allCases) { type in
                    diffusionLensButton(type)
                }
            }
            .frame(maxWidth: .infinity)

            if model.grade.diffusionType != .off {
                VStack(spacing: 8) {
                    Text(diffusionEnglishName(model.grade.diffusionType))
                        .font(.system(size: 11, weight: .semibold))
                        .tracking(1.2)
                        .foregroundStyle(CameraUITheme.muted)
                    Picker(L10n.tr("柔光强度"), selection: Binding(
                        get: { model.grade.diffusionGrade },
                        set: { model.setDiffusionGrade($0) }
                    )) {
                        ForEach(DiffusionFilterGrade.allCases) { grade in
                            Text(diffusionGradeTitle(grade)).tag(grade)
                        }
                    }
                    .pickerStyle(.segmented)
                    .disabled(!model.canAdjust)
                    .accessibilityIdentifier("optical.grade.picker")
                }
                .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
                .clipped()
            }

            Rectangle()
                .fill(CameraUITheme.outline)
                .frame(height: 0.5)
                .padding(.vertical, 4)

            Text(L10n.tr("GND 渐变灰"))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(CameraUITheme.text)

            HStack(spacing: 8) {
                gndEVCapsule(0, title: L10n.tr("关闭"))
                gndEVCapsule(1, title: "1EV")
                gndEVCapsule(2, title: "2EV")
                gndEVCapsule(3, title: "3EV")
            }

            if model.grade.gndEV > 0 {
                VStack(alignment: .leading, spacing: 8) {
                    Button { model.beginGNDEdit() } label: {
                        Text(L10n.tr("在取景器中调整"))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(CameraUITheme.text)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(CameraUITheme.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .tactileCap(cornerRadius: 12)
                    }
                    .buttonStyle(CameraPressStyle())
                    .disabled(!model.canAdjust)
                    .accessibilityIdentifier("optical.gnd.edit")

                    Text(gndSummary)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(CameraUITheme.muted)
                }
                .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
                .clipped()
            }
        }
        .sensoryFeedback(CameraUITheme.Haptic.reset, trigger: opticalResetTick) { _, _ in model.preferences.haptics }
    }

    private var gndSummary: String {
        let width = Int((model.grade.gndWidth * 100).rounded())
        let flipped = model.grade.gndFlipped ? L10n.tr("已翻转") : L10n.tr("未翻转")
        return "\(L10n.tr("宽度")) \(width)% · \(flipped)"
    }

    private func diffusionLensButton(_ type: DiffusionFilterType) -> some View {
        let selected = model.grade.diffusionType == type
        return Button {
            withAnimation(reduceMotion ? nil : CameraUITheme.selectionAnimation) {
                model.setDiffusionType(type)
            }
        } label: {
            VStack(spacing: 6) {
                ZStack {
                    Circle()
                        .fill(diffusionLensFill(type))
                        .frame(width: 52, height: 52)
                        .overlay {
                            Circle().stroke(Color.white.opacity(selected ? 0.85 : 0.18), lineWidth: selected ? 2 : 1)
                        }
                        .shadow(color: .black.opacity(0.45), radius: 6, y: 3)
                    if type == .off {
                        Image(systemName: "slash.circle")
                            .font(.system(size: 20, weight: .light))
                            .foregroundStyle(selected ? CameraUITheme.text : CameraUITheme.muted)
                    } else if type == .pearlescent {
                        Circle()
                            .fill(
                                RadialGradient(
                                    colors: [Color.white.opacity(0.55), Color(hex: 0xE8D7B8).opacity(0.15), .clear],
                                    center: .topLeading,
                                    startRadius: 2,
                                    endRadius: 28
                                )
                            )
                            .frame(width: 52, height: 52)
                    }
                }
                Text(diffusionTitle(type))
                    .font(.system(size: 11, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected ? CameraUITheme.text : CameraUITheme.muted)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(CameraPressStyle())
        .disabled(!model.canAdjust)
        .accessibilityIdentifier("optical.diffusion.\(type.rawValue)")
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    private func gndEVCapsule(_ ev: Double, title: String) -> some View {
        let selected = abs(model.grade.gndEV - ev) < 0.1
        return Button {
            withAnimation(reduceMotion ? nil : CameraUITheme.selectionAnimation) {
                model.setGNDEV(ev)
            }
        } label: {
            Text(title)
                .font(.system(size: 12, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? CameraUITheme.text : CameraUITheme.muted)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
                .background(selected ? CameraUITheme.elevated : CameraUITheme.recessed, in: Capsule())
                .recessedWell(cornerRadius: 18)
        }
        .buttonStyle(CameraPressStyle())
        .disabled(!model.canAdjust)
        .accessibilityIdentifier("optical.gnd.\(Int(ev))")
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    private func diffusionTitle(_ type: DiffusionFilterType) -> String {
        switch type {
        case .off: L10n.tr("关闭")
        case .blackMist: L10n.tr("黑柔")
        case .whiteMist: L10n.tr("白柔")
        case .pearlescent: L10n.tr("珠光")
        }
    }

    private func diffusionEnglishName(_ type: DiffusionFilterType) -> String {
        switch type {
        case .off: "OFF"
        case .blackMist: "BLACK MIST"
        case .whiteMist: "WHITE MIST"
        case .pearlescent: "PEARLESCENT"
        }
    }

    private func diffusionGradeTitle(_ grade: DiffusionFilterGrade) -> String {
        switch grade {
        case .eighth: "1/8"
        case .quarter: "1/4"
        case .half: "1/2"
        case .full: "1"
        }
    }

    private func diffusionLensFill(_ type: DiffusionFilterType) -> Color {
        switch type {
        case .off: CameraUITheme.recessed
        case .blackMist: Color(hex: 0x2A2A2E)
        case .whiteMist: Color(hex: 0xE8E4DC)
        case .pearlescent: Color(hex: 0xD9C7A4)
        }
    }
}

private struct AdjustmentHandleDragModifier: ViewModifier {
    var enabled: Bool
    var onChanged: ((CGFloat) -> Void)?
    var onEnded: ((CGFloat, CGFloat) -> Void)?
    var onCancelled: (() -> Void)?
    @GestureState private var dragActive = false
    @State private var dragEndedSuccessfully = false
    @State private var dragToken = 0

    @ViewBuilder func body(content: Content) -> some View {
        if enabled {
            content.highPriorityGesture(
                DragGesture(minimumDistance: 2)
                    .updating($dragActive) { _, state, _ in
                        state = true
                    }
                    .onChanged { value in
                        onChanged?(value.translation.height)
                    }
                    .onEnded { value in
                        dragEndedSuccessfully = true
                        onEnded?(value.translation.height, value.predictedEndTranslation.height)
                    }
            )
            .onChange(of: dragActive) { _, active in
                if active {
                    dragToken += 1
                    dragEndedSuccessfully = false
                    return
                }
                let currentToken = dragToken
                DispatchQueue.main.async {
                    if dragToken == currentToken && !dragEndedSuccessfully {
                        onCancelled?()
                    }
                    dragEndedSuccessfully = false
                }
            }
        } else {
            content
        }
    }
}

private struct FilmCarouselItem: Identifiable {
    let id: String
    let entry: LUTEntry?
}

private struct FilmLUTCarousel: View {
    var model: CameraUIModel
    var slot: LUTSlot
    var selectedID: String
    var baseID: String

    private let cardWidth: CGFloat = 92
    private let cardHeight: CGFloat = 78

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var scrollCenterID: String?
    @State private var programmaticTargetID: String?
    @State private var programmaticToken = 0
    @State private var selectionHapticTick = 0
    @State private var workshopEntry: LUTEntry?
    @State private var initialCenterPending = true

    private var items: [FilmCarouselItem] {
        let availableLuts = AdjustmentPanel.luts(for: slot, model: model)
        let noneItem = FilmCarouselItem(id: LUTEntry.noneID, entry: nil)
        let lutItems = availableLuts.map { FilmCarouselItem(id: $0.id, entry: $0) }
        return [noneItem] + lutItems
    }

    var body: some View {
        GeometryReader { outer in
            let sideInset = max(24, (outer.size.width - cardWidth) / 2)
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 10) {
                        ForEach(items) { item in
                            filmCard(item: item)
                                .id(item.id)
                                .scrollTransition(.interactive, axis: .horizontal) { [reduceMotion] content, phase in
                                    content
                                        .scaleEffect(reduceMotion ? 1.0 : (phase.isIdentity ? 1.04 : max(0.88, 1.04 - min(1.0, abs(phase.value)) * 0.08)))
                                        .opacity(phase.isIdentity ? 1.0 : max(0.65, 1.0 - min(1.0, abs(phase.value)) * 0.18))
                                }
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollIndicators(.hidden)
                .scrollTargetBehavior(.viewAligned(limitBehavior: .never))
                .safeAreaPadding(.horizontal, sideInset)
                .scrollPosition(id: $scrollCenterID, anchor: .center)
                .simultaneousGesture(
                    DragGesture(minimumDistance: 2)
                        .onChanged { _ in
                            programmaticTargetID = nil
                        }
                )
                .onAppear {
                    alignScrollToSelected(viewportWidth: outer.size.width, proxy: proxy)
                }
                .onChange(of: outer.size.width) { _, width in
                    guard initialCenterPending, width > 0 else { return }
                    alignScrollToSelected(viewportWidth: width, proxy: proxy)
                }
            }
            .task(id: programmaticToken) {
                guard programmaticTargetID != nil else { return }
                if reduceMotion {
                    programmaticTargetID = nil
                    return
                }
                do {
                    try await Task.sleep(for: .milliseconds(240))
                    programmaticTargetID = nil
                } catch {
                    return
                }
            }
            .onChange(of: scrollCenterID) { _, newID in
                guard let newID else { return }
                if let target = programmaticTargetID {
                    if newID == target {
                        programmaticTargetID = nil
                    }
                    return
                }
                guard newID != selectedID else { return }
                select(newID)
                if model.preferences.haptics { selectionHapticTick += 1 }
            }
            .onChange(of: selectedID) { _, newID in
                guard scrollCenterID != newID else { return }
                beginProgrammaticScroll(to: newID)
            }
            .sensoryFeedback(CameraUITheme.Haptic.tick, trigger: selectionHapticTick) { _, _ in model.preferences.haptics }
        }
        .frame(height: cardHeight + 8)
        .fullScreenCover(item: $workshopEntry) { entry in
            FilmWorkshopView(model: model, entry: entry)
        }
    }

    private func beginProgrammaticScroll(to id: String) {
        programmaticTargetID = id
        programmaticToken += 1
        if reduceMotion {
            scrollCenterID = id
            programmaticTargetID = nil
        } else {
            withAnimation(CameraUITheme.selectionAnimation) {
                scrollCenterID = id
            } completion: {
                if programmaticTargetID == id {
                    programmaticTargetID = nil
                }
            }
        }
    }

    private func alignScrollToSelected(viewportWidth: CGFloat, proxy: ScrollViewProxy) {
        guard viewportWidth > 0, initialCenterPending else { return }
        DispatchQueue.main.async {
            guard initialCenterPending else { return }
            if scrollCenterID != selectedID {
                programmaticTargetID = selectedID
                DispatchQueue.main.async {
                    programmaticTargetID = nil
                }
            } else {
                programmaticTargetID = nil
            }
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                scrollCenterID = selectedID
                proxy.scrollTo(selectedID, anchor: .center)
                initialCenterPending = false
            }
        }
    }

    private func filmCard(item: FilmCarouselItem) -> some View {
        let id = item.id
        let selected = id == selectedID
        let recommendationReason = slot == .look
            ? AdjustmentPanel.recommendedLookReason(baseID: baseID, lookID: id)
            : nil

        let card = Button { tapSelect(id) } label: {
            VStack(spacing: 6) {
                ZStack {
                    if id == LUTEntry.noneID {
                        Image(systemName: "slash.circle")
                            .font(.system(size: 32, weight: .light))
                            .foregroundStyle(selected ? CameraUITheme.text : CameraUITheme.muted)
                    } else if let entry = item.entry {
                        Group {
                            if slot == .base {
                                CameraBodyArtworkView(
                                    entry: entry,
                                    isSelected: false,
                                    size: CGSize(width: 56, height: 48),
                                    showBadges: false
                                )
                            } else {
                                FilmCartridgeArtworkView(
                                    entry: entry,
                                    isSelected: false,
                                    size: CGSize(width: 52, height: 50),
                                    coverDirectory: model.coverDirectory,
                                    showBadges: false
                                )
                            }
                        }
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    }
                }
                .frame(height: cardHeight - 22)
                .shadow(color: .black.opacity(0.45), radius: 6, y: 4)
                .overlay(alignment: .topTrailing) {
                    if recommendationReason != nil {
                        Image(systemName: "star.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(AdjustmentPanel.recommendationGold)
                            .shadow(color: .black.opacity(0.55), radius: 1, y: 1)
                            .padding(5)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                Text(label(for: id))
                    .font(CameraUITheme.filmName(12, weight: .medium))
                    .foregroundStyle(selected ? CameraUITheme.text : CameraUITheme.muted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .multilineTextAlignment(.center)
                    .frame(height: 18)
            }
            .frame(width: cardWidth)
        }
        .buttonStyle(CameraSubtlePressStyle())
        .accessibilityLabel(cardAccessibilityLabel(id: id, recommendationReason: recommendationReason))
        .accessibilityAddTraits(selected ? [.isSelected] : [])

        return Group {
            if let entry = importedLookEntry(item: item) {
                card.contextMenu {
                    Button(L10n.tr("编辑胶卷外观"), systemImage: "paintbrush.pointed") {
                        workshopEntry = entry
                    }
                }
            } else {
                card
            }
        }
        .frame(width: cardWidth, height: cardHeight)
    }

    private func label(for id: String) -> String {
        if id == LUTEntry.noneID { return L10n.tr("无") }
        return model.lutName(id)
    }

    private func cardAccessibilityLabel(id: String, recommendationReason: String?) -> String {
        let name = label(for: id)
        if let recommendationReason {
            return "\(name)，\(L10n.tr("推荐"))：\(recommendationReason)"
        }
        return name
    }

    private func tapSelect(_ id: String) {
        let changed = id != selectedID
        select(id)
        if scrollCenterID != id {
            beginProgrammaticScroll(to: id)
        }
        if changed, model.preferences.haptics { selectionHapticTick += 1 }
    }

    private func select(_ id: String) {
        if id == LUTEntry.noneID {
            model.clearLUT(for: slot)
        } else if let entry = AdjustmentPanel.luts(for: slot, model: model).first(where: { $0.id == id }) {
            model.selectLUT(entry, for: slot)
        }
    }

    private func importedLookEntry(item: FilmCarouselItem) -> LUTEntry? {
        guard let entry = item.entry else { return nil }
        guard entry.slot == .look, !entry.isTechnicalLogBase, entry.isImported else { return nil }
        return entry
    }
}

private struct LensCarouselItem: Identifiable {
    let id: String
    let profile: OpticalLensProfile
}

private struct LensProfileCarousel: View {
    var model: CameraUIModel
    var selectedID: String

    private let cardWidth: CGFloat = 92
    private let cardHeight: CGFloat = 78

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var scrollCenterID: String?
    @State private var programmaticTargetID: String?
    @State private var programmaticToken = 0
    @State private var selectionHapticTick = 0
    @State private var initialCenterPending = true

    private var items: [LensCarouselItem] {
        OpticalLensProfile.allCases.map { LensCarouselItem(id: $0.id, profile: $0) }
    }

    var body: some View {
        GeometryReader { outer in
            let sideInset = max(24, (outer.size.width - cardWidth) / 2)
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 10) {
                        ForEach(items) { item in
                            lensCard(item: item)
                                .id(item.id)
                                .scrollTransition(.interactive, axis: .horizontal) { [reduceMotion] content, phase in
                                    content
                                        .scaleEffect(reduceMotion ? 1.0 : (phase.isIdentity ? 1.04 : max(0.88, 1.04 - min(1.0, abs(phase.value)) * 0.08)))
                                        .opacity(phase.isIdentity ? 1.0 : max(0.65, 1.0 - min(1.0, abs(phase.value)) * 0.18))
                                }
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollIndicators(.hidden)
                .scrollTargetBehavior(.viewAligned(limitBehavior: .never))
                .safeAreaPadding(.horizontal, sideInset)
                .scrollPosition(id: $scrollCenterID, anchor: .center)
                .simultaneousGesture(
                    DragGesture(minimumDistance: 2)
                        .onChanged { _ in
                            programmaticTargetID = nil
                        }
                )
                .onAppear {
                    alignScrollToSelected(viewportWidth: outer.size.width, proxy: proxy)
                }
                .onChange(of: outer.size.width) { _, width in
                    guard initialCenterPending, width > 0 else { return }
                    alignScrollToSelected(viewportWidth: width, proxy: proxy)
                }
            }
            .task(id: programmaticToken) {
                guard programmaticTargetID != nil else { return }
                if reduceMotion {
                    programmaticTargetID = nil
                    return
                }
                do {
                    try await Task.sleep(for: .milliseconds(240))
                    programmaticTargetID = nil
                } catch {
                    return
                }
            }
            .onChange(of: scrollCenterID) { _, newID in
                guard let newID else { return }
                if let target = programmaticTargetID {
                    if newID == target {
                        programmaticTargetID = nil
                    }
                    return
                }
                guard newID != selectedID else { return }
                select(newID)
                if model.preferences.haptics { selectionHapticTick += 1 }
            }
            .onChange(of: selectedID) { _, newID in
                guard scrollCenterID != newID else { return }
                beginProgrammaticScroll(to: newID)
            }
            .sensoryFeedback(CameraUITheme.Haptic.tick, trigger: selectionHapticTick) { _, _ in model.preferences.haptics }
        }
        .frame(height: cardHeight + 8)
    }

    private func beginProgrammaticScroll(to id: String) {
        programmaticTargetID = id
        programmaticToken += 1
        if reduceMotion {
            scrollCenterID = id
            programmaticTargetID = nil
        } else {
            withAnimation(CameraUITheme.selectionAnimation) {
                scrollCenterID = id
            } completion: {
                if programmaticTargetID == id {
                    programmaticTargetID = nil
                }
            }
        }
    }

    private func alignScrollToSelected(viewportWidth: CGFloat, proxy: ScrollViewProxy) {
        guard viewportWidth > 0, initialCenterPending else { return }
        DispatchQueue.main.async {
            guard initialCenterPending else { return }
            if scrollCenterID != selectedID {
                programmaticTargetID = selectedID
                DispatchQueue.main.async {
                    programmaticTargetID = nil
                }
            } else {
                programmaticTargetID = nil
            }
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                scrollCenterID = selectedID
                proxy.scrollTo(selectedID, anchor: .center)
                initialCenterPending = false
            }
        }
    }

    private func lensCard(item: LensCarouselItem) -> some View {
        let selected = item.id == selectedID
        return Button { tapSelect(item.id) } label: {
            VStack(spacing: 6) {
                LensBarrelArtworkView(profile: item.profile, isSelected: false, compact: true)
                    .allowsHitTesting(false)
                    .frame(height: cardHeight - 22)
                    .shadow(color: .black.opacity(0.45), radius: 6, y: 4)
                Text(item.profile == .none ? L10n.tr("原生") : item.profile.displayName)
                    .font(CameraUITheme.filmName(12, weight: .medium))
                    .foregroundStyle(selected ? CameraUITheme.text : CameraUITheme.muted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .multilineTextAlignment(.center)
                    .frame(height: 18)
            }
            .frame(width: cardWidth)
        }
        .buttonStyle(CameraSubtlePressStyle())
        .accessibilityLabel(item.profile == .none ? L10n.tr("原生") : item.profile.displayName)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .frame(width: cardWidth, height: cardHeight)
    }

    private func tapSelect(_ id: String) {
        let changed = id != selectedID
        select(id)
        if scrollCenterID != id {
            beginProgrammaticScroll(to: id)
        }
        if changed, model.preferences.haptics { selectionHapticTick += 1 }
    }

    private func select(_ id: String) {
        if id == LUTEntry.noneID {
            model.selectLens(.none)
        } else if let profile = OpticalLensProfile.allCases.first(where: { $0.id == id }) {
            model.selectLens(profile)
        }
    }
}

private struct LUTStrengthSlider: View {
    @Binding var value: Double
    var defaultValue: Double = 0.5
    var haptics: Bool
    var label: String

    var body: some View {
        OpticalRulerSlider(
            value: $value,
            range: 0...1,
            step: 0.01,
            defaultValue: defaultValue,
            haptics: haptics
        )
        .accessibilityLabel(label)
    }
}

struct WhiteBalanceControls: View {
    var model: CameraUIModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 14) {
            Toggle(L10n.tr("自动白平衡"), isOn: Binding(
                get: { model.grade.autoWhiteBalance },
                set: { next in
                    withAnimation(reduceMotion ? nil : CameraUITheme.selectionAnimation) {
                        model.setGrade(\.autoWhiteBalance, next)
                    }
                }
            ))
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(CameraUITheme.text)
            .toggleStyle(.switch)
            .tint(CameraUITheme.record)
            .accessibilityIdentifier("自动白平衡")
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .background(CameraUITheme.recessed, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .recessedWell(cornerRadius: 10)

            HStack(spacing: 8) {
                ForEach(AWBWarmMode.allCases) { mode in
                    let selected = model.preferences.awbWarmMode == mode
                    Button {
                        withAnimation(reduceMotion ? nil : CameraUITheme.selectionAnimation) {
                            model.setPreference(\.awbWarmMode, mode)
                        }
                    } label: {
                        Text(mode.rawValue)
                            .font(.system(size: 12, weight: selected ? .semibold : .medium))
                            .foregroundStyle(selected ? CameraUITheme.text : CameraUITheme.muted)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(selected ? CameraUITheme.elevated : CameraUITheme.recessed,
                                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .recessedWell(cornerRadius: 10)
                    }
                    .buttonStyle(CameraPressStyle())
                    .disabled(model.grade.autoWhiteBalance)
                    .opacity(model.grade.autoWhiteBalance ? 0.35 : 1)
                    .accessibilityAddTraits(selected ? [.isSelected] : [])
                }
            }

            VStack(spacing: 14) {
                WhiteBalancePad(temperature: model.gradeBinding(\.temperature), tint: model.gradeBinding(\.tint),
                                haptics: model.preferences.haptics)
                    .disabled(model.grade.autoWhiteBalance)
                DetentDial(title: L10n.tr("色温"), value: model.gradeBinding(\.temperature), range: 2000...10000, step: 50,
                           formatted: { "\(Int($0)) K" }, haptics: model.preferences.haptics)
                    .disabled(model.grade.autoWhiteBalance)
                DetentDial(title: L10n.tr("色调 · G / M"), value: model.gradeBinding(\.tint), range: -100...100, step: 1,
                           formatted: { String(format: "%+.0f", $0) }, haptics: model.preferences.haptics)
                    .disabled(model.grade.autoWhiteBalance)
                HStack(spacing: 8) {
                    preset(L10n.tr("钨丝灯"), temperature: 3200)
                    preset(L10n.tr("日光"), temperature: 5500)
                    preset(L10n.tr("阴天"), temperature: 6500)
                }
            }
            .animation(reduceMotion ? nil : CameraUITheme.crossfadeAnimation, value: model.grade.autoWhiteBalance)
        }
    }

    private func preset(_ label: String, temperature: Double) -> some View {
        let selected = !model.grade.autoWhiteBalance && abs(model.grade.temperature - temperature) < 25 && abs(model.grade.tint) < 2
        return Button {
            withAnimation(reduceMotion ? nil : CameraUITheme.selectionAnimation) {
                model.setGrade(\.autoWhiteBalance, false)
                model.setGrade(\.temperature, temperature)
                model.setGrade(\.tint, 0)
            }
        } label: {
            Text(label)
                .font(.system(size: 12, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? CameraUITheme.text : CameraUITheme.muted)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(selected ? CameraUITheme.elevated : CameraUITheme.surface, in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(CameraPressStyle())
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}