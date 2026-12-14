enum CameraPipelineTier: String, Codable, Equatable, Sendable {
    case standard   // 标准原色：系统 HDR 直通，拍照走 AVCapturePhotoOutput，Bypass LUT
    case tierA      // 默认：10-bit HLG (.HLG_BT2020 / HLG_BT2100, x420)，全镜头 4K/1080p @ 24/30/60fps
    case tierS      // Pro 手动开关：按当前物理镜头动态探测 .appleLog，不支持时无感降级 tierA
}

struct CameraTierRequest: Equatable, Sendable {
    let isStandardNaturalColor: Bool      // 选“标准原色”（无 Base/Look LUT）
    let proAppleLogEnabled: Bool          // Pro 手动开关
    let resolution: CaptureResolution     // .uhd4k / .fhd1080p
    let fps: Int                          // 24 / 30 / 60
    let forceTierBMock: Bool
}

struct CameraTierNegotiation: Equatable, Sendable {
    let effectiveTier: CameraPipelineTier
    let selection: CaptureSelection
    let enableSystemVideoHDR: Bool        // standard 为 true，tierA/tierS 为 false
    let useNativePhotoOutput: Bool        // standard 为 true
    let bypassLUT: Bool                   // standard 为 true
    let downgradedFromTierS: Bool         // 请求 tierS 但镜头不支持 .appleLog 降级到 tierA
}

enum CameraTierNegotiator {
    // Tier-A 色域用 SDK 的 AVCaptureColorSpace.HLG_BT2020（即 HLG BT.2100），像素 x420。
    static func supportsAppleLog(lens: LensCapability, resolution: CaptureResolution, fps: Int) -> Bool {
        DeviceTierPolicy.select(lens: lens, fps: fps, requested: .s, resolution: resolution) != nil
    }

    static func negotiate(lens: LensCapability, request: CameraTierRequest) -> CameraTierNegotiation? {
        if request.isStandardNaturalColor {
            guard let selection = select(.a, lens: lens, request: request) ?? select(.b, lens: lens, request: request) else { return nil }
            return make(.standard, selection: selection, downgraded: false)
        }
        if request.proAppleLogEnabled {
            if supportsAppleLog(lens: lens, resolution: request.resolution, fps: request.fps),
               let selection = select(.s, lens: lens, request: request), selection.tier == .s {
                return make(.tierS, selection: selection, downgraded: false)
            }
            guard let selection = select(.a, lens: lens, request: request) else { return nil }
            return make(.tierA, selection: selection, downgraded: true)
        }
        guard let selection = select(.a, lens: lens, request: request) else { return nil }
        return make(.tierA, selection: selection, downgraded: false)
    }

    private static func select(_ tier: CaptureTier, lens: LensCapability, request: CameraTierRequest) -> CaptureSelection? {
        DeviceTierPolicy.select(lens: lens, fps: request.fps, requested: tier,
                                forceTierBMock: request.forceTierBMock, resolution: request.resolution)
    }

    private static func make(_ tier: CameraPipelineTier, selection: CaptureSelection, downgraded: Bool) -> CameraTierNegotiation {
        let standard = tier == .standard
        return CameraTierNegotiation(effectiveTier: tier, selection: selection,
            enableSystemVideoHDR: standard, useNativePhotoOutput: standard,
            bypassLUT: standard, downgradedFromTierS: downgraded)
    }
}
