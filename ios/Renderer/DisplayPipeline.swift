import Metal

// All PSOs are built before capture. Assist LUT input/output are display signal
// RGB; extended surfaces decode that signal to linear sRGB before EDR finishing.
final class DisplayPipeline {
    private struct Key: Hashable {
        let tier: Int
        let debug: Bool
        let assist: Bool
        let format: UInt
    }
    private var states: [Key: MTLRenderPipelineState] = [:]

    init(device: MTLDevice, library: MTLLibrary) throws {
        for tier in CaptureTier.allCases {
            for debug in [false, true] {
                for assist in [false, true] {
                    for format in [MTLPixelFormat.bgr10a2Unorm, .rgba16Float, .bgra8Unorm] {
                        let constants = MTLFunctionConstantValues()
                        var base = UInt32(tier.idtMode), dbg = debug, lut = assist
                        var extended = format == .rgba16Float
                        constants.setConstantValue(&base, type: .uint, index: Int(kFC_BaseplateMode.rawValue))
                        constants.setConstantValue(&dbg, type: .bool, index: Int(kFC_EnableDebugView.rawValue))
                        constants.setConstantValue(&lut, type: .bool, index: Int(kFC_EnableAssistLut.rawValue))
                        constants.setConstantValue(&extended, type: .bool, index: Int(kFC_DisplayExtendedRange.rawValue))
                        let descriptor = MTLRenderPipelineDescriptor()
                        descriptor.vertexFunction = library.makeFunction(name: "pass2Vertex")
                        descriptor.fragmentFunction = try library.makeFunction(name: "pass2Fragment", constantValues: constants)
                        descriptor.colorAttachments[0].pixelFormat = format
                        states[Key(tier: tier.idtMode, debug: debug, assist: assist, format: format.rawValue)] =
                            try device.makeRenderPipelineState(descriptor: descriptor)
                    }
                }
            }
        }
    }

    func state(tier: CaptureTier, debug: Bool, assist: Bool, format: MTLPixelFormat) -> MTLRenderPipelineState? {
        states[Key(tier: tier.idtMode, debug: debug, assist: assist, format: format.rawValue)]
    }
}
