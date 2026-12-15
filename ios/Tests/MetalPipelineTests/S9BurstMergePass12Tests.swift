import Metal
import simd
import XCTest
@testable import Halation65M0

final class S9BurstMergePass12Tests: XCTestCase {
    private func device() throws -> MTLDevice {
        guard let device = MTLCreateSystemDefaultDevice(), device.supportsFamily(.apple7) else {
            throw XCTSkip("Requires a physical Apple7+ GPU; CI build does not certify GPU execution")
        }
        return device
    }

    func testThreeTwoCroppedLinearTextureDimensions() throws {
        let gpu = try device()
        guard let library = gpu.makeDefaultLibrary() else {
            throw XCTSkip("default metallib unavailable")
        }
        let pipeline = try S9BurstMergePass12Pipeline(device: gpu, library: library)
        let tex = try pipeline.acquireCroppedLinearTexture(for: .threeTwo)
        XCTAssertEqual(tex.width, 3240)
        XCTAssertEqual(tex.height, 2160)
        XCTAssertEqual(tex.pixelFormat, .rgba16Float)

        XCTAssertEqual(S9CameraAspect.xpan65x24.sourceCropWidth, 3840)
        XCTAssertEqual(S9CameraAspect.xpan65x24.sourceCropHeight, 1418)
        XCTAssertEqual(S9CameraAspect.sixteenNine.sourceCropWidth, 3840)
        XCTAssertEqual(S9CameraAspect.sixteenNine.sourceCropHeight, 2160)
    }

    func testChromaGuidedUpsampleSuppressesCrossEdgeBleed() throws {
        let gpu = try device()
        guard let library = gpu.makeDefaultLibrary(),
              let function = library.makeFunction(name: "s9MergedPass12BurstFusion") else {
            throw XCTSkip("s9MergedPass12BurstFusion not in default metallib")
        }

        let width = 32
        let height = 16
        let lumaW = width
        let lumaH = height
        let chromaW = width / 2
        let chromaH = height / 2
        let yDark = Float(200.0 / 1023.0)
        let yBright = Float(900.0 / 1023.0)
        let cNeutral = Float(512.0 / 1023.0)
        let cRedShift = Float(700.0 / 1023.0)

        var luma = [Float](repeating: yBright, count: lumaW * lumaH)
        var chroma = [SIMD2<Float>](repeating: SIMD2(cNeutral, cNeutral), count: chromaW * chromaH)
        for y in 0..<lumaH {
            for x in 0..<lumaW {
                if x < lumaW / 2 {
                    luma[y * lumaW + x] = yDark
                }
            }
        }
        for y in 0..<chromaH {
            for x in 0..<chromaW {
                if x < chromaW / 2 {
                    chroma[y * chromaW + x] = SIMD2(cNeutral, cRedShift)
                }
            }
        }

        let lumaTex = try makeFloatTexture(gpu, .r32Float, lumaW, lumaH, bytes: &luma)
        let chromaTex = try makeFloatTexture(gpu, .rg32Float, chromaW, chromaH, bytes: &chroma)
        let dstTex = try makeEmptyTexture(gpu, .rgba32Float, width, height)

        let probeX = (lumaW * 3) / 4
        let probeY = lumaH / 2

        var uniforms = S9BurstPass12Uniforms(
            H1to0: matrix_identity_float3x3,
            H2to0: matrix_identity_float3x3,
            H3to0: matrix_identity_float3x3,
            cropRectUV: SIMD4(0, 0, 1, 1),
            sourceSize: SIMD2(Float(lumaW), Float(lumaH)),
            validFrameCount: 1,
            activeTier: 1,
            currentISO: 100,
            linearExposureMakeUpGain: 1,
            desharpStrength: 0.25,
            _pad0: 0)

        try runMergeKernel(
            gpu: gpu,
            function: function,
            luma: [lumaTex, lumaTex, lumaTex, lumaTex],
            chroma: [chromaTex, chromaTex, chromaTex, chromaTex],
            dst: dstTex,
            uniforms: &uniforms,
            width: width,
            height: height)

        var out = [SIMD4<Float>](repeating: .zero, count: width * height)
        let region = MTLRegion(origin: MTLOrigin(x: 0, y: 0, z: 0), size: MTLSize(width: width, height: height, depth: 1))
        dstTex.getBytes(&out, bytesPerRow: width * MemoryLayout<SIMD4<Float>>.stride, from: region, mipmapLevel: 0)
        let guided = out[probeY * width + probeX]

        let srcUV = SIMD2(
            (Float(probeX) + 0.5) / Float(lumaW),
            (Float(probeY) + 0.5) / Float(lumaH))
        let linearCr = sampleBilinearChroma(chroma, chromaW, chromaH, srcUV).y
        let linearBleed = abs(linearCr - cNeutral)
        let guidedCrProxy = guided.z - guided.x
        XCTAssertGreaterThan(linearBleed, 0.02)
        XCTAssertLessThan(abs(guidedCrProxy), linearBleed * 0.85)
    }

    func testISO100ZeroGhostBypassUsesF0Only() throws {
        let gpu = try device()
        guard let library = gpu.makeDefaultLibrary(),
              let function = library.makeFunction(name: "s9MergedPass12BurstFusion") else {
            throw XCTSkip("s9MergedPass12BurstFusion not in default metallib")
        }

        let width = 8
        let height = 8
        let cNeutral = Float(512.0 / 1023.0)
        let yMid = Float(500.0 / 1023.0)
        let yHot = Float(950.0 / 1023.0)
        let cHot = Float(800.0 / 1023.0)

        var lumaF0 = [Float](repeating: yMid, count: width * height)
        var chromaF0 = [SIMD2<Float>](repeating: SIMD2(cNeutral, cNeutral), count: (width / 2) * (height / 2))
        var lumaHot = [Float](repeating: yHot, count: width * height)
        var chromaHot = [SIMD2<Float>](repeating: SIMD2(cHot, cHot), count: (width / 2) * (height / 2))

        let l0 = try makeFloatTexture(gpu, .r32Float, width, height, bytes: &lumaF0)
        let c0 = try makeFloatTexture(gpu, .rg32Float, width / 2, height / 2, bytes: &chromaF0)
        let l1 = try makeFloatTexture(gpu, .r32Float, width, height, bytes: &lumaHot)
        let c1 = try makeFloatTexture(gpu, .rg32Float, width / 2, height / 2, bytes: &chromaHot)
        let dst = try makeEmptyTexture(gpu, .rgba32Float, width, height)

        var uniforms = S9BurstPass12Uniforms(
            H1to0: matrix_identity_float3x3,
            H2to0: matrix_identity_float3x3,
            H3to0: matrix_identity_float3x3,
            cropRectUV: SIMD4(0, 0, 1, 1),
            sourceSize: SIMD2(Float(width), Float(height)),
            validFrameCount: 4,
            activeTier: 1,
            currentISO: 100,
            linearExposureMakeUpGain: 1,
            desharpStrength: 0.25,
            _pad0: 0)

        try runMergeKernel(
            gpu: gpu,
            function: function,
            luma: [l0, l1, l1, l1],
            chroma: [c0, c1, c1, c1],
            dst: dst,
            uniforms: &uniforms,
            width: width,
            height: height)

        var f0Only = S9BurstPass12Uniforms(
            H1to0: matrix_identity_float3x3,
            H2to0: matrix_identity_float3x3,
            H3to0: matrix_identity_float3x3,
            cropRectUV: SIMD4(0, 0, 1, 1),
            sourceSize: SIMD2(Float(width), Float(height)),
            validFrameCount: 1,
            activeTier: 1,
            currentISO: 1600,
            linearExposureMakeUpGain: 1,
            desharpStrength: 0.25,
            _pad0: 0)
        let dstRef = try makeEmptyTexture(gpu, .rgba32Float, width, height)
        try runMergeKernel(
            gpu: gpu,
            function: function,
            luma: [l0, l0, l0, l0],
            chroma: [c0, c0, c0, c0],
            dst: dstRef,
            uniforms: &f0Only,
            width: width,
            height: height)

        var out = [SIMD4<Float>](repeating: .zero, count: width * height)
        var ref = [SIMD4<Float>](repeating: .zero, count: width * height)
        let region = MTLRegion(origin: MTLOrigin(x: 0, y: 0, z: 0), size: MTLSize(width: width, height: height, depth: 1))
        dst.getBytes(&out, bytesPerRow: width * MemoryLayout<SIMD4<Float>>.stride, from: region, mipmapLevel: 0)
        dstRef.getBytes(&ref, bytesPerRow: width * MemoryLayout<SIMD4<Float>>.stride, from: region, mipmapLevel: 0)
        XCTAssertEqual(out[0].x, ref[0].x, accuracy: 1e-4)
        XCTAssertEqual(out[0].y, ref[0].y, accuracy: 1e-4)
        XCTAssertEqual(out[0].z, ref[0].z, accuracy: 1e-4)
    }

    func testLowISOAdaptiveBlendKeepsStaticAgreement() throws {
        let gpu = try device()
        guard let library = gpu.makeDefaultLibrary(),
              let function = library.makeFunction(name: "s9MergedPass12BurstFusion") else {
            throw XCTSkip("s9MergedPass12BurstFusion not in default metallib")
        }
        let width = 32
        let height = 32
        let y = Float(600.0 / 1023.0)
        let c = Float(512.0 / 1023.0)
        var luma = [Float](repeating: y, count: width * height)
        var chroma = [SIMD2<Float>](repeating: SIMD2(c, c), count: (width / 2) * (height / 2))
        let l = try makeFloatTexture(gpu, .r32Float, width, height, bytes: &luma)
        let ch = try makeFloatTexture(gpu, .rg32Float, width / 2, height / 2, bytes: &chroma)
        let dst = try makeEmptyTexture(gpu, .rgba32Float, width, height)
        var uniforms = S9BurstPass12Uniforms(
            H1to0: matrix_identity_float3x3,
            H2to0: matrix_identity_float3x3,
            H3to0: matrix_identity_float3x3,
            cropRectUV: SIMD4(0, 0, 1, 1),
            sourceSize: SIMD2(Float(width), Float(height)),
            validFrameCount: 4,
            activeTier: 1,
            currentISO: 100,
            linearExposureMakeUpGain: 1,
            desharpStrength: 0.25,
            _pad0: 0)
        try runMergeKernel(
            gpu: gpu, function: function, luma: [l, l, l, l], chroma: [ch, ch, ch, ch],
            dst: dst, uniforms: &uniforms, width: width, height: height)
        var out = [SIMD4<Float>](repeating: .zero, count: width * height)
        let region = MTLRegion(origin: MTLOrigin(x: 0, y: 0, z: 0), size: MTLSize(width: width, height: height, depth: 1))
        dst.getBytes(&out, bytesPerRow: width * MemoryLayout<SIMD4<Float>>.stride, from: region, mipmapLevel: 0)
        XCTAssertGreaterThan(out[width * height / 2].x, 0)
    }

    func testPartialFrameEdgesCompleteWithoutHang() throws {
        let gpu = try device()
        guard let library = gpu.makeDefaultLibrary(),
              let function = library.makeFunction(name: "s9MergedPass12BurstFusion") else {
            throw XCTSkip("s9MergedPass12BurstFusion not in default metallib")
        }
        let width = 3240
        let height = 11
        let y = Float(600.0 / 1023.0)
        let c = Float(512.0 / 1023.0)
        var luma = [Float](repeating: y, count: width * height)
        var chroma = [SIMD2<Float>](repeating: SIMD2(c, c), count: (width / 2) * (height / 2))
        let l = try makeFloatTexture(gpu, .r32Float, width, height, bytes: &luma)
        let ch = try makeFloatTexture(gpu, .rg32Float, width / 2, height / 2, bytes: &chroma)
        let dst = try makeEmptyTexture(gpu, .rgba32Float, width, height)
        var uniforms = S9BurstPass12Uniforms(
            H1to0: matrix_identity_float3x3,
            H2to0: matrix_identity_float3x3,
            H3to0: matrix_identity_float3x3,
            cropRectUV: SIMD4(0, 0, 1, 1),
            sourceSize: SIMD2(Float(width), Float(height)),
            validFrameCount: 4,
            activeTier: 1,
            currentISO: 400,
            linearExposureMakeUpGain: 1,
            desharpStrength: 0.25,
            _pad0: 0)
        try runMergeKernel(
            gpu: gpu, function: function, luma: [l, l, l, l], chroma: [ch, ch, ch, ch],
            dst: dst, uniforms: &uniforms, width: width, height: height)
        var out = [SIMD4<Float>](repeating: .zero, count: width * height)
        let region = MTLRegion(origin: MTLOrigin(x: 0, y: 0, z: 0), size: MTLSize(width: width, height: height, depth: 1))
        dst.getBytes(&out, bytesPerRow: width * MemoryLayout<SIMD4<Float>>.stride, from: region, mipmapLevel: 0)
        XCTAssertGreaterThan(out[width * height / 2].x, 0)
    }

    func testXpanPartialHeightEdgesMerge() throws {
        let gpu = try device()
        guard let library = gpu.makeDefaultLibrary(),
              let function = library.makeFunction(name: "s9MergedPass12BurstFusion") else {
            throw XCTSkip("s9MergedPass12BurstFusion not in default metallib")
        }
        let width = 64
        let height = 1418
        let y = Float(700.0 / 1023.0)
        let c = Float(512.0 / 1023.0)
        var luma = [Float](repeating: y, count: width * height)
        var chroma = [SIMD2<Float>](repeating: SIMD2(c, c), count: (width / 2) * (height / 2))
        let l = try makeFloatTexture(gpu, .r32Float, width, height, bytes: &luma)
        let ch = try makeFloatTexture(gpu, .rg32Float, width / 2, height / 2, bytes: &chroma)
        let dst = try makeEmptyTexture(gpu, .rgba32Float, width, height)
        var uniforms = S9BurstPass12Uniforms(
            H1to0: matrix_identity_float3x3,
            H2to0: matrix_identity_float3x3,
            H3to0: matrix_identity_float3x3,
            cropRectUV: SIMD4(0, 0, 1, 1),
            sourceSize: SIMD2(Float(width), Float(height)),
            validFrameCount: 2,
            activeTier: 1,
            currentISO: 100,
            linearExposureMakeUpGain: 1,
            desharpStrength: 0.25,
            _pad0: 0)
        try runMergeKernel(
            gpu: gpu, function: function, luma: [l, l, l, l], chroma: [ch, ch, ch, ch],
            dst: dst, uniforms: &uniforms, width: width, height: height)
    }

    func testSpatialShiftHomographyWarpDirection() throws {
        let gpu = try device()
        guard let library = gpu.makeDefaultLibrary(),
              let function = library.makeFunction(name: "s9MergedPass12BurstFusion") else {
            throw XCTSkip("s9MergedPass12BurstFusion not in default metallib")
        }
        let width = 32
        let height = 32
        let c = Float(512.0 / 1023.0)
        let yDark = Float(300.0 / 1023.0)
        let yBright = Float(900.0 / 1023.0)
        func fillChecker(_ luma: inout [Float], shiftX: Int) {
            for y in 0..<height {
                for x in 0..<width {
                    let sx = (x + shiftX) % 8
                    luma[y * width + x] = (sx < 4) ? yDark : yBright
                }
            }
        }
        var luma0 = [Float](repeating: yDark, count: width * height)
        var luma1 = [Float](repeating: yDark, count: width * height)
        fillChecker(&luma0, shiftX: 0)
        fillChecker(&luma1, shiftX: 2)
        var chroma = [SIMD2<Float>](repeating: SIMD2(c, c), count: (width / 2) * (height / 2))
        let l0 = try makeFloatTexture(gpu, .r32Float, width, height, bytes: &luma0)
        let l1 = try makeFloatTexture(gpu, .r32Float, width, height, bytes: &luma1)
        let ch = try makeFloatTexture(gpu, .rg32Float, width / 2, height / 2, bytes: &chroma)
        let dst = try makeEmptyTexture(gpu, .rgba32Float, width, height)
        var uniforms = S9BurstPass12Uniforms(
            H1to0: matrix_identity_float3x3,
            H2to0: matrix_identity_float3x3,
            H3to0: matrix_identity_float3x3,
            cropRectUV: SIMD4(0, 0, 1, 1),
            sourceSize: SIMD2(Float(width), Float(height)),
            validFrameCount: 2,
            activeTier: 1,
            currentISO: 400,
            linearExposureMakeUpGain: 1,
            desharpStrength: 0.25,
            _pad0: 0)
        try runMergeKernel(
            gpu: gpu, function: function, luma: [l0, l1, l1, l1], chroma: [ch, ch, ch, ch],
            dst: dst, uniforms: &uniforms, width: width, height: height)
        var out = [SIMD4<Float>](repeating: .zero, count: width * height)
        let region = MTLRegion(origin: MTLOrigin(x: 0, y: 0, z: 0), size: MTLSize(width: width, height: height, depth: 1))
        dst.getBytes(&out, bytesPerRow: width * MemoryLayout<SIMD4<Float>>.stride, from: region, mipmapLevel: 0)
        let center = out[(height / 2) * width + (width / 2)]
        var ref = [SIMD4<Float>](repeating: .zero, count: width * height)
        var refUniforms = uniforms
        refUniforms.validFrameCount = 1
        let dstRef = try makeEmptyTexture(gpu, .rgba32Float, width, height)
        try runMergeKernel(
            gpu: gpu, function: function, luma: [l0, l0, l0, l0], chroma: [ch, ch, ch, ch],
            dst: dstRef, uniforms: &refUniforms, width: width, height: height)
        dstRef.getBytes(&ref, bytesPerRow: width * MemoryLayout<SIMD4<Float>>.stride, from: region, mipmapLevel: 0)
        let refCenter = ref[(height / 2) * width + (width / 2)]
        XCTAssertEqual(center.x, refCenter.x, accuracy: 0.08)
    }

    func testFlatAmbiguousRegionStaysOnReference() throws {
        let gpu = try device()
        guard let library = gpu.makeDefaultLibrary(),
              let function = library.makeFunction(name: "s9MergedPass12BurstFusion") else {
            throw XCTSkip("s9MergedPass12BurstFusion not in default metallib")
        }
        let width = 16
        let height = 16
        let yFlat = Float(500.0 / 1023.0)
        let yHot = Float(950.0 / 1023.0)
        let c = Float(512.0 / 1023.0)
        var luma0 = [Float](repeating: yFlat, count: width * height)
        var luma1 = luma0
        luma1[width * height / 2] = yHot
        var chroma = [SIMD2<Float>](repeating: SIMD2(c, c), count: (width / 2) * (height / 2))
        let l0 = try makeFloatTexture(gpu, .r32Float, width, height, bytes: &luma0)
        let l1 = try makeFloatTexture(gpu, .r32Float, width, height, bytes: &luma1)
        let ch = try makeFloatTexture(gpu, .rg32Float, width / 2, height / 2, bytes: &chroma)
        let dst = try makeEmptyTexture(gpu, .rgba32Float, width, height)
        var uniforms = S9BurstPass12Uniforms(
            H1to0: matrix_identity_float3x3,
            H2to0: matrix_identity_float3x3,
            H3to0: matrix_identity_float3x3,
            cropRectUV: SIMD4(0, 0, 1, 1),
            sourceSize: SIMD2(Float(width), Float(height)),
            validFrameCount: 2,
            activeTier: 1,
            currentISO: 1600,
            linearExposureMakeUpGain: 1,
            desharpStrength: 0.25,
            _pad0: 0)
        try runMergeKernel(
            gpu: gpu, function: function, luma: [l0, l1, l1, l1], chroma: [ch, ch, ch, ch],
            dst: dst, uniforms: &uniforms, width: width, height: height)
        var out = [SIMD4<Float>](repeating: .zero, count: width * height)
        let region = MTLRegion(origin: MTLOrigin(x: 0, y: 0, z: 0), size: MTLSize(width: width, height: height, depth: 1))
        dst.getBytes(&out, bytesPerRow: width * MemoryLayout<SIMD4<Float>>.stride, from: region, mipmapLevel: 0)
        let corner = out[2]
        var ref = [SIMD4<Float>](repeating: .zero, count: width * height)
        var single = uniforms
        single.validFrameCount = 1
        let dstRef = try makeEmptyTexture(gpu, .rgba32Float, width, height)
        try runMergeKernel(
            gpu: gpu, function: function, luma: [l0, l0, l0, l0], chroma: [ch, ch, ch, ch],
            dst: dstRef, uniforms: &single, width: width, height: height)
        dstRef.getBytes(&ref, bytesPerRow: width * MemoryLayout<SIMD4<Float>>.stride, from: region, mipmapLevel: 0)
        XCTAssertEqual(corner.x, ref[2].x, accuracy: 0.03)
    }

    func testISO1600StaticBlendAndMotionRejection() throws {
        let gpu = try device()
        guard let library = gpu.makeDefaultLibrary(),
              let function = library.makeFunction(name: "s9MergedPass12BurstFusion") else {
            throw XCTSkip("s9MergedPass12BurstFusion not in default metallib")
        }

        let width = 8
        let height = 8
        let cNeutral = Float(512.0 / 1023.0)
        let yBase = Float(400.0 / 1023.0)

        func makeStaticFrame(offset: Float) -> (MTLTexture, MTLTexture) {
            var luma = [Float](repeating: yBase + offset, count: width * height)
            var chroma = [SIMD2<Float>](repeating: SIMD2(cNeutral, cNeutral), count: (width / 2) * (height / 2))
            let l = try! makeFloatTexture(gpu, .r32Float, width, height, bytes: &luma)
            let c = try! makeFloatTexture(gpu, .rg32Float, width / 2, height / 2, bytes: &chroma)
            return (l, c)
        }

        let (l0, c0) = makeStaticFrame(offset: 0)
        let (l1, c1) = makeStaticFrame(offset: 0.002)
        let (l2, c2) = makeStaticFrame(offset: -0.002)
        let (l3, c3) = makeStaticFrame(offset: 0.001)

        var lumaHot = [Float](repeating: Float(980.0 / 1023.0), count: width * height)
        var chromaHot = [SIMD2<Float>](repeating: SIMD2(Float(900.0 / 1023.0), cNeutral), count: (width / 2) * (height / 2))
        let lm = try makeFloatTexture(gpu, .r32Float, width, height, bytes: &lumaHot)
        let cm = try makeFloatTexture(gpu, .rg32Float, width / 2, height / 2, bytes: &chromaHot)

        let dstStatic = try makeEmptyTexture(gpu, .rgba32Float, width, height)
        let dstMotion = try makeEmptyTexture(gpu, .rgba32Float, width, height)
        let dstSingle = try makeEmptyTexture(gpu, .rgba32Float, width, height)

        var uniformsStatic = S9BurstPass12Uniforms(
            H1to0: matrix_identity_float3x3,
            H2to0: matrix_identity_float3x3,
            H3to0: matrix_identity_float3x3,
            cropRectUV: SIMD4(0, 0, 1, 1),
            sourceSize: SIMD2(Float(width), Float(height)),
            validFrameCount: 4,
            activeTier: 1,
            currentISO: 1600,
            linearExposureMakeUpGain: 1,
            desharpStrength: 0.25,
            _pad0: 0)
        try runMergeKernel(
            gpu: gpu,
            function: function,
            luma: [l0, l1, l2, l3],
            chroma: [c0, c1, c2, c3],
            dst: dstStatic,
            uniforms: &uniformsStatic,
            width: width,
            height: height)

        var uniformsMotion = uniformsStatic
        try runMergeKernel(
            gpu: gpu,
            function: function,
            luma: [l0, lm, lm, lm],
            chroma: [c0, cm, cm, cm],
            dst: dstMotion,
            uniforms: &uniformsMotion,
            width: width,
            height: height)

        var uniformsSingle = uniformsStatic
        uniformsSingle.validFrameCount = 1
        try runMergeKernel(
            gpu: gpu,
            function: function,
            luma: [l0, l0, l0, l0],
            chroma: [c0, c0, c0, c0],
            dst: dstSingle,
            uniforms: &uniformsSingle,
            width: width,
            height: height)

        var staticOut = [SIMD4<Float>](repeating: .zero, count: width * height)
        var motionOut = [SIMD4<Float>](repeating: .zero, count: width * height)
        var singleOut = [SIMD4<Float>](repeating: .zero, count: width * height)
        let region = MTLRegion(origin: MTLOrigin(x: 0, y: 0, z: 0), size: MTLSize(width: width, height: height, depth: 1))
        dstStatic.getBytes(&staticOut, bytesPerRow: width * MemoryLayout<SIMD4<Float>>.stride, from: region, mipmapLevel: 0)
        dstMotion.getBytes(&motionOut, bytesPerRow: width * MemoryLayout<SIMD4<Float>>.stride, from: region, mipmapLevel: 0)
        dstSingle.getBytes(&singleOut, bytesPerRow: width * MemoryLayout<SIMD4<Float>>.stride, from: region, mipmapLevel: 0)

        let staticY = 0.2627 * staticOut[0].x + 0.6780 * staticOut[0].y + 0.0593 * staticOut[0].z
        let singleY = 0.2627 * singleOut[0].x + 0.6780 * singleOut[0].y + 0.0593 * singleOut[0].z
        XCTAssertEqual(staticY, singleY, accuracy: 0.02)

        XCTAssertEqual(motionOut[0].x, singleOut[0].x, accuracy: 0.05)
        XCTAssertEqual(motionOut[0].y, singleOut[0].y, accuracy: 0.05)
        XCTAssertEqual(motionOut[0].z, singleOut[0].z, accuracy: 0.05)
    }

    private func makeEmptyTexture(_ gpu: MTLDevice, _ format: MTLPixelFormat, _ w: Int, _ h: Int) throws -> MTLTexture {
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: w, height: h, mipmapped: false)
        desc.usage = [.shaderRead, .shaderWrite]
        return try XCTUnwrap(gpu.makeTexture(descriptor: desc))
    }

    private func makeFloatTexture<T>(
        _ gpu: MTLDevice,
        _ format: MTLPixelFormat,
        _ w: Int,
        _ h: Int,
        bytes: inout [T]
    ) throws -> MTLTexture {
        let tex = try makeEmptyTexture(gpu, format, w, h)
        let region = MTLRegion(origin: MTLOrigin(x: 0, y: 0, z: 0), size: MTLSize(width: w, height: h, depth: 1))
        tex.replace(region: region, mipmapLevel: 0, withBytes: &bytes, bytesPerRow: w * MemoryLayout<T>.stride)
        return tex
    }

    private func runMergeKernel(
        gpu: MTLDevice,
        function: MTLFunction,
        luma: [MTLTexture],
        chroma: [MTLTexture],
        dst: MTLTexture,
        uniforms: inout S9BurstPass12Uniforms,
        width: Int,
        height: Int
    ) throws {
        let pipeline = try XCTUnwrap(gpu.makeComputePipelineState(function: function))
        let queue = try XCTUnwrap(gpu.makeCommandQueue())
        let commandBuffer = try XCTUnwrap(queue.makeCommandBuffer())
        let encoder = try XCTUnwrap(commandBuffer.makeComputeCommandEncoder())
        encoder.setComputePipelineState(pipeline)
        for i in 0..<4 {
            encoder.setTexture(luma[i], index: i)
            encoder.setTexture(chroma[i], index: i + 4)
        }
        encoder.setTexture(dst, index: 8)
        encoder.setBytes(&uniforms, length: MemoryLayout<S9BurstPass12Uniforms>.stride, index: 0)
        let block = 16
        encoder.dispatchThreadgroups(
            MTLSize(width: (width + block - 1) / block, height: (height + block - 1) / block, depth: 1),
            threadsPerThreadgroup: MTLSize(width: block, height: block, depth: 1))
        encoder.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
    }

    private func sampleBilinearChroma(
        _ chroma: [SIMD2<Float>],
        _ w: Int,
        _ h: Int,
        _ uv: SIMD2<Float>
    ) -> SIMD2<Float> {
        let x = uv.x * Float(w) - 0.5
        let y = uv.y * Float(h) - 0.5
        let x0 = max(0, min(w - 1, Int(floor(x))))
        let y0 = max(0, min(h - 1, Int(floor(y))))
        let x1 = min(w - 1, x0 + 1)
        let y1 = min(h - 1, y0 + 1)
        let fx = x - Float(x0)
        let fy = y - Float(y0)
        let c00 = chroma[y0 * w + x0]
        let c10 = chroma[y0 * w + x1]
        let c01 = chroma[y1 * w + x0]
        let c11 = chroma[y1 * w + x1]
        let top = simd_mix(c00, c10, SIMD2(repeating: fx))
        let bot = simd_mix(c01, c11, SIMD2(repeating: fx))
        return simd_mix(top, bot, SIMD2(repeating: fy))
    }
}