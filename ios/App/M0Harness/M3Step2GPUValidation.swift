import Metal
import CoreVideo

enum M3Step2GPUValidation {
    struct Case: Codable {
        let bitDepth: Int
        let fixture: String
        let sharedBytes: Int
        let lumaChecks: Int
        let chromaChecks: Int
        let lumaMismatches: Int
        let chromaMismatches: Int
        let writeCountViolations: Int
        let gpuMS: Double
        var passed: Bool { lumaMismatches == 0 && chromaMismatches == 0 && writeCountViolations == 0 }
    }
    static func run(device: MTLDevice, crossDepth: Bool = false) throws -> [Case] {
        guard let queue = device.makeCommandQueue(), let library = device.makeDefaultLibrary(),
              let mapper = MetalPipelineBridge(device:device) else { throw MediaEncoderError.invalidFrame }
        let previewDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.rgba16Float,width:1920,height:1080,mipmapped:false)
        previewDesc.storageMode = .private; previewDesc.usage = [.shaderRead,.shaderWrite]
        guard let preview = device.makeTexture(descriptor:previewDesc),
              let writes = device.makeBuffer(length:3840*2160*4,options:.storageModeShared) else { throw MediaEncoderError.invalidFrame }
        var results: [Case] = []
        for ten in [true,false] {
            let profile: VideoEncodingProfile = ten ? .hevc10BitSDR_1_1_1(width:3840,height:2160,fps:60) :
                .hevc8BitSDR_1_1_1(width:3840,height:2160,fps:60)
            let pool = try BoundedIOSurfaceBufferPool(profile:profile)
            for left in [false,true] {
                let result: Case = try autoreleasepool {
                    guard let buffer = try pool.acquire() else { throw MediaEncoderError.invalidFrame }
                    let mapped = try mapper.mapRecording(buffer,leftChroma:left)
                    let constants = MTLFunctionConstantValues()
                    var mode: UInt32 = (ten != crossDepth) ? 2:1
                    constants.setConstantValue(&mode,type:.uint,index:0)
                    var output8 = !ten
                    constants.setConstantValue(&output8,type:.bool,index:10)
                    let name = left ? "m3Step2LeftFixture":"m3Step2PackingFixture"
                    let fn = try library.makeFunction(name:name,constantValues:constants)
                    let pso = try device.makeComputePipelineState(function:fn)
                    guard pso.staticThreadgroupMemoryLength == (left ? 1024:0),
                          let command = queue.makeCommandBuffer(), let encoder = command.makeComputeCommandEncoder() else {
                        throw MediaEncoderError.invalidFrame
                    }
                    memset(writes.contents(),0,writes.length)
                    encoder.setComputePipelineState(pso)
                    encoder.setTexture(mapped.luma,index:0); encoder.setTexture(mapped.chroma,index:1)
                    encoder.setTexture(preview,index:2)
                    if left { encoder.setBuffer(writes,offset:0,index:0) }
                    encoder.dispatchThreadgroups(MTLSize(width:left ? 128:240,height:left ? 270:135,depth:1),
                        threadsPerThreadgroup:MTLSize(width:left ? 32:16,height:left ? 8:16,depth:1))
                    encoder.endEncoding(); command.commit(); command.waitUntilCompleted()
                    guard command.status == .completed else { throw command.error ?? MediaEncoderError.invalidFrame }
                    let status = CVPixelBufferLockBaseAddress(buffer,.readOnly)
                    guard status == kCVReturnSuccess else { throw MediaEncoderError.coreVideo(status) }
                    defer { CVPixelBufferUnlockBaseAddress(buffer,.readOnly) }
                    guard let yBase = CVPixelBufferGetBaseAddressOfPlane(buffer,0),
                          let uvBase = CVPixelBufferGetBaseAddressOfPlane(buffer,1) else { throw MediaEncoderError.invalidFrame }
                    let yStride = CVPixelBufferGetBytesPerRowOfPlane(buffer,0), uvStride = CVPixelBufferGetBytesPerRowOfPlane(buffer,1)
                    let counts = writes.contents().assumingMemoryBound(to:UInt32.self)
                    var yErrors=0, uvErrors=0, writeErrors=0
                    for y in 0..<2160 {
                        for x in 0..<3840 {
                            let band=min(2,x/1280)
                            let expected = left ? (ten ? 64<<6:16) :
                                (ten ? (band==0 ? 64<<6:(band==1 ? 512<<6:940<<6)) : (band==0 ? 16:(band==1 ? 128:235)))
                            let actual = ten ? Int(yBase.advanced(by:y*yStride).assumingMemoryBound(to:UInt16.self)[x]) :
                                Int(yBase.advanced(by:y*yStride).assumingMemoryBound(to:UInt8.self)[x])
                            if actual != expected { yErrors += 1 }
                            if left && counts[y*3840+x] != 1 { writeErrors += 1 }
                        }
                    }
                    func pattern(_ x: Int, _ y: Int) -> SIMD2<Double> {
                        SIMD2(Double(min(3839,max(0,x))%17-8)/32,Double(y%7-3)/16)
                    }
                    for y in 0..<1080 {
                        for x in 0..<1920 {
                            var uv = SIMD2<Double>.zero
                            if left {
                                for dy in 0..<2 { for dx in -1...1 {
                                    uv += pattern(2*x+dx,2*y+dy) * (dx == 0 ? 0.25:0.125)
                                } }
                            }
                            for c in 0..<2 {
                                let expectedCode = Int((uv[c] * (ten ? 896:224) + (ten ? 512:128)).rounded())
                                let expected = ten ? expectedCode<<6:expectedCode
                                let actual = ten ? Int(uvBase.advanced(by:y*uvStride).assumingMemoryBound(to:UInt16.self)[x*2+c]) :
                                    Int(uvBase.advanced(by:y*uvStride).assumingMemoryBound(to:UInt8.self)[x*2+c])
                                if actual != expected { uvErrors += 1 }
                            }
                        }
                    }
                    return Case(bitDepth:ten ? 10:8,fixture:(crossDepth ? "cross-input-depth ":"") + (left ? "Left 6-tap full-UHD apron/edge":"float black/grey/white packer"),
                        sharedBytes:pso.staticThreadgroupMemoryLength,lumaChecks:3840*2160,chromaChecks:1920*1080*2,
                        lumaMismatches:yErrors,chromaMismatches:uvErrors,writeCountViolations:writeErrors,
                        gpuMS:max(0,(command.gpuEndTime-command.gpuStartTime)*1000))
                }
                results.append(result)
            }
            mapper.flushCache(); pool.flushAfterRecordingStopped()
        }
        return results
    }
}
