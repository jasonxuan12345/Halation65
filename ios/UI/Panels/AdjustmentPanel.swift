import SwiftUI

struct AdjustmentPanel: View {
    @Bindable var model: CameraUIModel
    var landscape: Bool
    var bottomSafeArea: CGFloat = 0
    var onHandleDragChanged: ((CGFloat) -> Void)? = nil
    var onHandleDragEnded: ((CGFloat, CGFloat) -> Void)? = nil
    @Namespace private var tabNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var tabAnimation: Animation? {
        reduceMotion ? nil : .spring(duration: 0.34, bounce: 0.12)
    }

    var body: some View {
        VStack(spacing: 0) {
            grabber
            header
            lutTabBar.padding(.top, 4)
            tabBody
                .padding(.top, 12)
            homeIndicator
        }
        .padding(.horizontal, landscape ? 12 : 16)
        .padding(.top, landscape ? 8 : 4)
        .padding(.bottom, landscape ? 0 : max(0, bottomSafeArea - 10))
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
        .accessibilityIdentifier("panel.adjustments")
    }

    private var grabber: some View {
        Capsule()
            .fill(CameraUITheme.muted.opacity(0.4))
            .frame(width: 36, height: 4)
            .padding(.top, landscape ? 0 : 6)
            .frame(maxWidth: .infinity, minHeight: landscape ? 12 : 44)
            .contentShape(Rectangle())
            .modifier(AdjustmentHandleDragModifier(
                enabled: !landscape && (onHandleDragChanged != nil || onHandleDragEnded != nil),
                onChanged: onHandleDragChanged,
                onEnded: onHandleDragEnded
            ))
            .accessibilityHidden(true)
    }

    private var header: some View {
        HStack {
            Text(L10n.tr("双 LUT 调色"))
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(CameraUITheme.text)
            Spacer()
            HStack(spacing: 8) {
                Button { model.resetAdjustment() } label: {
                    Text(L10n.tr("重置"))
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(CameraUITheme.muted)
                        .padding(.horizontal, 12)
                        .frame(height: 28)
                        .background(CameraUITheme.recessed, in: Capsule())
                        .recessedWell(cornerRadius: 14)
                }
                .buttonStyle(CameraPressStyle())
                Button { model.show(nil) } label: {
                    Text(L10n.tr("完成"))
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(CameraUITheme.text)
                        .padding(.horizontal, 12)
                        .frame(height: 28)
                        .background(CameraUITheme.elevated, in: Capsule())
                        .tactileCap(cornerRadius: 14)
                }
                .buttonStyle(CameraPressStyle())
            }
        }
        .padding(.top, 8)
    }

    private var lutTabBar: some View {
        HStack(spacing: 16) {
            ForEach(AdjustmentTab.allCases) { tab in
                Button {
                    withAnimation(tabAnimation) { model.adjustmentTab = tab }
                } label: {
                    Text(tab.rawValue)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(model.adjustmentTab == tab ? CameraUITheme.text : CameraUITheme.muted)
                        .frame(minHeight: 40, alignment: .bottom)
                        .padding(.bottom, 10)
                        .overlay(alignment: .bottom) {
                            if model.adjustmentTab == tab {
                                Capsule()
                                    .fill(Color.white)
                                    .frame(height: 2)
                                    .matchedGeometryEffect(id: "lut-tab-underline", in: tabNamespace)
                            }
                        }
                }
                .buttonStyle(.plain)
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

    @ViewBuilder private var tabBody: some View {
        switch model.adjustmentTab {
        case .color:
            ScrollView {
                colorControls
                    .padding(.bottom, landscape ? 20 : 28)
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
            .accessibilityIdentifier("adjustments.scroll")
        case .texture:
            ScrollView {
                textureControls
                    .padding(.bottom, 20)
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: landscape ? nil : 280)
            .accessibilityIdentifier("adjustments.scroll")
        case .optical:
            ScrollView {
                opticalControls
                    .padding(.bottom, landscape ? 20 : 28)
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: landscape ? nil : 320)
            .accessibilityIdentifier("adjustments.scroll")
        case .whiteBalance:
            ScrollView {
                WhiteBalanceControls(model: model)
                    .padding(.bottom, landscape ? 20 : 28)
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
            .accessibilityIdentifier("adjustments.scroll")
        }
    }

    private var homeIndicator: some View {
        Capsule()
            .fill(CameraUITheme.text.opacity(0.9))
            .frame(width: 134, height: 4)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity)
            .accessibilityHidden(true)
    }

    private var colorControls: some View {
        VStack(spacing: 20) {
            lutColorRow(
                title: L10n.tr("底色 · 相机"),
                slot: .base,
                strength: model.gradeBinding(\.baseStrength),
                selectedID: model.grade.baseID
            )
            lutColorRow(
                title: L10n.tr("氛围 · 胶卷"),
                slot: .look,
                strength: model.gradeBinding(\.lookStrength),
                selectedID: model.grade.lookID
            )
        }
    }

    private func lutColorRow(
        title: String,
        slot: LUTSlot,
        strength: Binding<Double>,
        selectedID: String
    ) -> some View {
        let selectedLookReason = slot == .look
            ? Self.recommendedLookReason(baseID: model.grade.baseID, lookID: selectedID)
            : nil
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 8) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(CameraUITheme.text)
                        .fixedSize()
                    if let selectedLookReason {
                        Image(systemName: "star.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(Self.recommendationGold)
                            .accessibilityHidden(true)
                        Text(selectedLookReason)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(CameraUITheme.muted)
                            .fixedSize()
                    }
                    Text(monoLUTName(selectedID))
                        .font(CameraUITheme.filmName(11, weight: .medium))
                        .foregroundStyle(CameraUITheme.muted)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .layoutPriority(-1)
                }
                Spacer(minLength: 4)
                Text("\(Int((strength.wrappedValue * 100).rounded()))%")
                    .cameraNumericFont(11)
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
                haptics: model.preferences.haptics,
                label: slot == .base ? "底色 LUT 强度" : "氛围 LUT 强度"
            )
            .disabled(selectedID == LUTEntry.noneID)
        }
    }

    private var textureControls: some View {
        VStack(spacing: 16) {
            textureRow(L10n.tr("细节柔化"), \.deSharpen)
            textureRow(L10n.tr("局部反差"), \.microContrast)
            textureRow(L10n.tr("暗角"), \.vignette)
            textureRow(L10n.tr("光晕"), \.halation)
            textureRow(L10n.tr("颗粒"), \.grain)
        }
    }

    private var opticalControls: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(L10n.tr("光学滤镜"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(CameraUITheme.text)
                Spacer()
                Button { model.resetOpticalFilters() } label: {
                    Text(L10n.tr("重置"))
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(CameraUITheme.muted)
                        .padding(.horizontal, 12)
                        .frame(height: 28)
                        .background(CameraUITheme.recessed, in: Capsule())
                        .recessedWell(cornerRadius: 14)
                }
                .buttonStyle(CameraPressStyle())
                .disabled(!model.canAdjust)
                .accessibilityIdentifier("optical.reset")
            }

            Text(L10n.tr("柔光滤镜"))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(CameraUITheme.text)

            HStack(spacing: 12) {
                ForEach(DiffusionFilterType.allCases) { type in
                    diffusionLensButton(type)
                }
            }
            .frame(maxWidth: .infinity)

            if model.grade.diffusionType != .off {
                VStack(spacing: 8) {
                    Text(diffusionEnglishName(model.grade.diffusionType))
                        .font(.system(size: 10, weight: .semibold))
                        .tracking(1.2)
                        .foregroundStyle(CameraUITheme.muted)
                    HStack(spacing: 8) {
                        ForEach(DiffusionFilterGrade.allCases) { grade in
                            diffusionGradeCapsule(grade)
                        }
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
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
        }
        .animation(reduceMotion ? nil : .spring(duration: 0.36, bounce: 0.12), value: model.grade.diffusionType)
        .animation(reduceMotion ? nil : .spring(duration: 0.32, bounce: 0.10), value: model.grade.gndEV)
    }

    private var gndSummary: String {
        let width = Int((model.grade.gndWidth * 100).rounded())
        let flipped = model.grade.gndFlipped ? L10n.tr("已翻转") : L10n.tr("未翻转")
        return "\(L10n.tr("宽度")) \(width)% · \(flipped)"
    }

    private func diffusionLensButton(_ type: DiffusionFilterType) -> some View {
        let selected = model.grade.diffusionType == type
        return Button {
            model.setDiffusionType(type)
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

    private func diffusionGradeCapsule(_ grade: DiffusionFilterGrade) -> some View {
        let selected = model.grade.diffusionGrade == grade && model.grade.legacyMistOverride == nil
        return Button {
            model.setDiffusionGrade(grade)
        } label: {
            Text(diffusionGradeTitle(grade))
                .font(.system(size: 12, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? CameraUITheme.text : CameraUITheme.muted)
                .frame(maxWidth: .infinity, minHeight: 36)
                .background(selected ? CameraUITheme.elevated : CameraUITheme.recessed, in: Capsule())
                .recessedWell(cornerRadius: 18)
        }
        .buttonStyle(CameraPressStyle())
        .disabled(!model.canAdjust)
        .accessibilityIdentifier("optical.grade.\(grade.rawValue)")
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    private func gndEVCapsule(_ ev: Double, title: String) -> some View {
        let selected = abs(model.grade.gndEV - ev) < 0.1
        return Button {
            model.setGNDEV(ev)
        } label: {
            Text(title)
                .font(.system(size: 12, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? CameraUITheme.text : CameraUITheme.muted)
                .frame(maxWidth: .infinity, minHeight: 36)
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

    private func textureRow(_ title: String, _ path: WritableKeyPath<GradeSettings, Double>) -> some View {
        let binding = model.gradeBinding(path)
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(CameraUITheme.text)
                Spacer()
                Text("\(Int((binding.wrappedValue * 100).rounded()))%")
                    .cameraNumericFont(11)
                    .foregroundStyle(CameraUITheme.text)
                    .frame(minWidth: 36, alignment: .trailing)
            }
            OpticalRulerSlider(value: binding, haptics: model.preferences.haptics)
                .accessibilityLabel(title)
                .accessibilityIdentifier("dial.\(title)")
        }
    }

    private func monoLUTName(_ id: String) -> String {
        id == LUTEntry.noneID ? "无" : model.lutName(id).uppercased()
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

private struct AdjustmentHandleDragModifier: ViewModifier {
    var enabled: Bool
    var onChanged: ((CGFloat) -> Void)?
    var onEnded: ((CGFloat, CGFloat) -> Void)?

    @ViewBuilder func body(content: Content) -> some View {
        if enabled {
            content.highPriorityGesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { value in
                        onChanged?(value.translation.height)
                    }
                    .onEnded { value in
                        onEnded?(value.translation.height, value.predictedEndTranslation.height)
                    }
            )
        } else {
            content
        }
    }
}

private struct FilmLUTCarousel: View {
    var model: CameraUIModel
    var slot: LUTSlot
    var selectedID: String
    var baseID: String

    private let cardWidth: CGFloat = 100
    private let cardHeight: CGFloat = 98

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var scrollCenterID: String?
    @State private var scrollDrivenSelectionEnabled = false
    @State private var selectionHapticTick = 0
    @State private var workshopEntry: LUTEntry?
    @State private var initialCenterPending = true

    private var itemIDs: [String] {
        [LUTEntry.noneID] + AdjustmentPanel.luts(for: slot, model: model).map(\.id)
    }

    var body: some View {
        GeometryReader { outer in
            let sideInset = max(24, (outer.size.width - cardWidth) / 2)
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(itemIDs, id: \.self) { id in
                            filmCard(id: id, viewportWidth: outer.size.width)
                                .id(id)
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollTargetBehavior(.viewAligned)
                .safeAreaPadding(.horizontal, sideInset)
                .scrollPosition(id: $scrollCenterID, anchor: .center)
                .onAppear {
                    alignScrollToSelected(viewportWidth: outer.size.width, proxy: proxy)
                }
                .onChange(of: outer.size.width) { _, width in
                    guard initialCenterPending, width > 0 else { return }
                    alignScrollToSelected(viewportWidth: width, proxy: proxy)
                }
            }
            .coordinateSpace(name: "filmCarousel")
            .simultaneousGesture(
                DragGesture(minimumDistance: 8)
                    .onChanged { value in
                        guard abs(value.translation.width) > abs(value.translation.height) else { return }
                        scrollDrivenSelectionEnabled = true
                    }
            )
            .onChange(of: scrollCenterID) { _, newID in
                guard scrollDrivenSelectionEnabled else { return }
                guard let newID, newID != selectedID else { return }
                select(newID)
                if model.preferences.haptics { selectionHapticTick += 1 }
            }
            .onChange(of: selectedID) { _, newID in
                guard scrollCenterID != newID else { return }
                beginProgrammaticScroll(to: newID)
            }
            .sensoryFeedback(.selection, trigger: selectionHapticTick) { _, _ in model.preferences.haptics }
        }
        .frame(height: cardHeight + 16)
        .fullScreenCover(item: $workshopEntry) { entry in
            FilmWorkshopView(model: model, entry: entry)
        }
    }

    private func beginProgrammaticScroll(to id: String) {
        scrollDrivenSelectionEnabled = false
        withAnimation(reduceMotion ? nil : .spring(duration: 0.36, bounce: 0.06)) {
            scrollCenterID = id
        }
    }

    private func alignScrollToSelected(viewportWidth: CGFloat, proxy: ScrollViewProxy) {
        guard viewportWidth > 0, initialCenterPending else { return }
        DispatchQueue.main.async {
            guard initialCenterPending else { return }
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                scrollCenterID = selectedID
                proxy.scrollTo(selectedID, anchor: .center)
                initialCenterPending = false
            }
        }
    }

    private func filmCard(id: String, viewportWidth: CGFloat) -> some View {
        let selected = id == selectedID
        let recommendationReason = slot == .look
            ? AdjustmentPanel.recommendedLookReason(baseID: baseID, lookID: id)
            : nil
        return GeometryReader { geo in
            let midX = geo.frame(in: .named("filmCarousel")).midX
            let centerX = viewportWidth / 2
            let delta = midX - centerX
            let normalized = delta / max(cardWidth, 1)
            let absNorm = min(1, abs(normalized))

            Button { tapSelect(id) } label: {
                VStack(spacing: 6) {
                    ZStack {
                        if id == LUTEntry.noneID {
                            Image(systemName: "slash.circle")
                                .font(.system(size: 36, weight: .light))
                                .foregroundStyle(selected ? CameraUITheme.text : CameraUITheme.muted)
                        } else if let entry = model.allLUTs.first(where: { $0.id == id }) {
                            Group {
                                if slot == .base {
                                    CameraBodyArtworkView(
                                        entry: entry,
                                        isSelected: false,
                                        size: CGSize(width: 62, height: 56),
                                        showBadges: false
                                    )
                                } else {
                                    FilmCartridgeArtworkView(
                                        entry: entry,
                                        isSelected: false,
                                        size: CGSize(width: 60, height: 62),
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
                    .scaleEffect(1.16 - absNorm * 0.32)
                    .shadow(color: .black.opacity(0.45), radius: 6, y: 4)
                    .overlay(alignment: .topTrailing) {
                        if recommendationReason != nil {
                            Image(systemName: "star.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(AdjustmentPanel.recommendationGold)
                                .shadow(color: .black.opacity(0.55), radius: 1, y: 1)
                                .padding(5)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
                    Text(label(for: id))
                        .font(CameraUITheme.filmName(13, weight: .medium))
                        .foregroundStyle(selected ? CameraUITheme.text : CameraUITheme.muted)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .multilineTextAlignment(.center)
                        .frame(height: 20)
                }
                .frame(width: cardWidth)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(cardAccessibilityLabel(id: id, recommendationReason: recommendationReason))
            .contextMenu {
                if let entry = importedLookEntry(id: id) {
                    Button(L10n.tr("编辑胶卷外观"), systemImage: "paintbrush.pointed") {
                        workshopEntry = entry
                    }
                }
            }
            .opacity(1.0 - absNorm * 0.42)
        }
        .frame(width: cardWidth, height: cardHeight)
    }

    private func label(for id: String) -> String {
        if id == LUTEntry.noneID { return "无" }
        return model.lutName(id)
    }

    private func cardAccessibilityLabel(id: String, recommendationReason: String?) -> String {
        let name = label(for: id)
        if let recommendationReason {
            return "\(name)，推荐：\(recommendationReason)"
        }
        return name
    }

    private func tapSelect(_ id: String) {
        let changed = id != selectedID
        beginProgrammaticScroll(to: id)
        select(id)
        if changed, model.preferences.haptics { selectionHapticTick += 1 }
    }

    private func select(_ id: String) {
        if id == LUTEntry.noneID {
            model.clearLUT(for: slot)
        } else if let entry = AdjustmentPanel.luts(for: slot, model: model).first(where: { $0.id == id }) {
            model.selectLUT(entry, for: slot)
        }
    }

    private func importedLookEntry(id: String) -> LUTEntry? {
        guard id != LUTEntry.noneID else { return nil }
        guard let entry = model.importedLUTs.first(where: { $0.id == id }) else { return nil }
        guard entry.slot == .look, !entry.isTechnicalLogBase else { return nil }
        return entry
    }
}

private struct LUTStrengthSlider: View {
    @Binding var value: Double
    var haptics: Bool
    var label: String
    @Environment(\.isEnabled) private var isEnabled

    private var fraction: Double { min(1, max(0, value)) }

    var body: some View {
        GeometryReader { geometry in
            let thumbX = 12 + max(0, geometry.size.width - 24) * CGFloat(fraction)
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(CameraUITheme.recessed)
                    .recessedWell(cornerRadius: 8)
                Canvas { context, size in
                    for index in 0...20 {
                        let x = 12 + (size.width - 24) * CGFloat(index) / 20
                        let tickHeight: CGFloat = index.isMultiple(of: 5) ? 12 : 7
                        var path = Path()
                        path.move(to: CGPoint(x: x, y: (size.height - tickHeight) / 2))
                        path.addLine(to: CGPoint(x: x, y: (size.height + tickHeight) / 2))
                        context.stroke(
                            path,
                            with: .color(index.isMultiple(of: 5) ? CameraUITheme.muted.opacity(0.6) : CameraUITheme.outline),
                            lineWidth: 1
                        )
                    }
                }
                Rectangle()
                    .fill(Color.white)
                    .frame(width: 2.5)
                    .shadow(color: .black.opacity(0.85), radius: 3, y: 1)
                    .offset(x: thumbX - 1.25)
            }
            .frame(height: 32)
            .contentShape(Rectangle())
            .gesture(SpatialTapGesture().onEnded { tap in
                updateValue(at: tap.location.x, width: geometry.size.width)
            })
            .simultaneousGesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        updateValue(at: drag.location.x, width: geometry.size.width)
                    }
            )
        }
        .frame(height: 32)
        .opacity(isEnabled ? 1 : 0.45)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue("\(Int((fraction * 100).rounded()))%")
        .sensoryFeedback(.selection, trigger: Int((value / 0.05).rounded())) { _, _ in haptics && isEnabled }
    }

    private func updateValue(at x: CGFloat, width: CGFloat) {
        guard isEnabled else { return }
        let progress = min(1, max(0, (x - 12) / max(1, width - 24)))
        value = (progress * 20).rounded() / 20
    }
}

struct WhiteBalanceControls: View {
    var model: CameraUIModel

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Text(L10n.tr("自动白平衡"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(CameraUITheme.text)
                Spacer()
                Toggle("", isOn: model.gradeBinding(\.autoWhiteBalance))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(CameraUITheme.record)
                    .accessibilityIdentifier("自动白平衡")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .background(CameraUITheme.recessed, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .recessedWell(cornerRadius: 10)

            HStack(spacing: 8) {
                ForEach(AWBWarmMode.allCases) { mode in
                    let selected = model.preferences.awbWarmMode == mode
                    Button {
                        model.setPreference(\.awbWarmMode, mode)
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
                }
            }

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
    }

    private func preset(_ label: String, temperature: Double) -> some View {
        Button {
            model.setGrade(\.autoWhiteBalance, false)
            model.setGrade(\.temperature, temperature)
            model.setGrade(\.tint, 0)
        } label: {
            Text(label).font(.system(size: 12)).frame(maxWidth: .infinity, minHeight: 44)
                .background(CameraUITheme.surface, in: RoundedRectangle(cornerRadius: 6))
        }
    }
}