import Metal
import QuartzCore

final class LutTextureRing {
    struct Lease {
        let slot: Int
        let texture: MTLTexture
        let vlogTexture: MTLTexture
        let generation: UInt32
        let tier: CaptureTier
        let checksum: UInt32
    }
    struct BakeResult {
        let milliseconds: Double
        let published: Bool
        let contended: Bool
        let status: Int
        let exposureMeta: AELutExposureMeta?
    }
    private let bridge = LutEngineBridge()
    private final class Slot {
        let texture: MTLTexture
        let vlogTexture: MTLTexture
        var generation: UInt32 = 0
        var tier: CaptureTier = .b
        var checksum: UInt32 = 0
        init(texture: MTLTexture, vlogTexture: MTLTexture) {
            self.texture = texture
            self.vlogTexture = vlogTexture
        }
    }
    // Immutable array of separate objects avoids concurrent mutation of Swift Array
    // storage/exclusivity. Metadata is accessed only while its slot is owned.
    private let slots: [Slot]
    private var sequence: UInt32 = 0

    init(device: MTLDevice) throws {
        let descriptor = MTLTextureDescriptor()
        descriptor.textureType = .type3D
        descriptor.pixelFormat = .rgba16Float
        descriptor.width = 33
        descriptor.height = 33
        descriptor.depth = 33
        descriptor.storageMode = .shared
        descriptor.usage = .shaderRead
        slots = try (0..<3).map { slot in
            guard let texture = device.makeTexture(descriptor: descriptor),
                  let vlogTexture = device.makeTexture(descriptor: descriptor) else {
                throw NSError(domain: "Halation65.LUT", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "无法分配 LUT 纹理槽"])
            }
            texture.label = "LUT slot \(slot)"
            vlogTexture.label = "V-Log LUT slot \(slot)"
            return Slot(texture: texture, vlogTexture: vlogTexture)
        }
    }

    // Single producer queue only. No Data/NSData staging copy; upload the Bake payload.
    func bake(tier: CaptureTier, whiteBalance: Float) -> BakeResult {
        var recipe = LutEngineBridge.defaultRecipe(mode: tier.idtMode)
        recipe.whiteBalanceAB = whiteBalance
        return bake(tier: tier, recipe: recipe)
    }

    func loadCubes(base: Data, look: Data) -> Int { bridge.loadCubes(base: base, look: look) }
    #if H65_LIVE_UI
    func loadUICubes(base: Data, baseName: String, look: Data, lookName: String) -> Int {
        bridge.loadCubes(base: base, baseName: baseName, look: look, lookName: lookName)
    }
    #endif
    func clearCubes() { bridge.clearCubes() }

    func bake(tier: CaptureTier, recipe: H65ColorRecipe,
              publication: ((() -> Void) -> Bool)? = nil) -> BakeResult {
        let slot = bridge.reserveWriteSlot()
        guard slot >= 0 else {
            return BakeResult(milliseconds: 0, published: false, contended: true, status: 0, exposureMeta: nil)
        }
        let start = CACurrentMediaTime()
        var controls = recipe
        controls.idtMode = UInt32(tier.idtMode)
        let status = bridge.bake(slot: slot, recipe: controls)
        let milliseconds = (CACurrentMediaTime() - start) * 1000
        guard status == 0 else {
            bridge.cancelWrite()
            return BakeResult(milliseconds: milliseconds, published: false, contended: false, status: status, exposureMeta: nil)
        }
        let vlogStatus = bridge.bakeVLog(slot: slot, recipe: controls)
        guard vlogStatus == 0 else {
            bridge.cancelWrite()
            return BakeResult(milliseconds: milliseconds, published: false, contended: false, status: vlogStatus, exposureMeta: nil)
        }
        let bakedMeta = bridge.exposureMeta(slot: slot, recipe: controls)
        let exposureMeta = AELutExposureMeta(midtoneBiasEV: bakedMeta.midtoneBiasEV,
                                             headroomBiasEV: bakedMeta.headroomBiasEV)
        slots[slot].texture.replace(region: MTLRegionMake3D(0, 0, 0, 33, 33, 33),
                               mipmapLevel: 0, slice: 0, withBytes: bridge.bytes(forSlot: slot),
                               bytesPerRow: 264, bytesPerImage: 8712)
        slots[slot].vlogTexture.replace(region: MTLRegionMake3D(0, 0, 0, 33, 33, 33),
                                        mipmapLevel: 0, slice: 0,
                                        withBytes: bridge.vlogBytes(forSlot: slot),
                                        bytesPerRow: 264, bytesPerImage: 8712)
        sequence &+= 1
        slots[slot].generation = sequence
        slots[slot].tier = tier
        slots[slot].checksum = bridge.checksum(forSlot: slot)
        if let publication {
            guard publication({ self.bridge.publishSlot(slot) }) else {
                bridge.cancelWrite()
                return BakeResult(milliseconds: milliseconds, published: false, contended: false, status: 0, exposureMeta: nil)
            }
        } else { bridge.publishSlot(slot) }
        return BakeResult(milliseconds: milliseconds, published: true, contended: false, status: 0, exposureMeta: exposureMeta)
    }

    func acquire() -> Lease? {
        let slot = bridge.acquireReadSlot()
        guard slot >= 0 else { return nil }
        return Lease(slot: slot, texture: slots[slot].texture, vlogTexture: slots[slot].vlogTexture,
                     generation: slots[slot].generation,
                     tier: slots[slot].tier, checksum: slots[slot].checksum)
    }
    func release(_ lease: Lease) { bridge.releaseReadSlot(lease.slot) }
}
