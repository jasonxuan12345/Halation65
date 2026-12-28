import Metal
import XCTest
@testable import Halation65M0

final class OpticalFiltersTests: XCTestCase {
    private func device() throws -> MTLDevice {
        guard let device = MTLCreateSystemDefaultDevice(), device.supportsFamily(.apple7) else {
            throw XCTSkip("Requires a physical Apple7+ GPU; CI build does not certify GPU execution")
        }
        return device
    }

    func testOpticalFilterUniformsABI() {
        XCTAssertEqual(MemoryLayout<OpticalFilterUniforms>.size, 64)
        XCTAssertEqual(MemoryLayout<OpticalFilterUniforms>.alignment, 16)
        XCTAssertEqual(MemoryLayout<OpticalFilterUniforms>.stride, 64)
        XCTAssertEqual(MemoryLayout<OpticalFilterUniforms>.offset(of: \OpticalFilterUniforms.gndAx), Optional(48))
        XCTAssertEqual(MemoryLayout<OpticalFilterUniforms>.offset(of: \OpticalFilterUniforms.gndStops), Optional(60))
    }

    func testLensOpticsUniformsABI() {
        XCTAssertEqual(MemoryLayout<LensOpticsUniforms>.size, 80)
        XCTAssertEqual(MemoryLayout<LensOpticsUniforms>.alignment, 16)
        XCTAssertEqual(MemoryLayout<LensOpticsUniforms>.stride, 80)
        XCTAssertEqual(MemoryLayout<LensOpticsUniforms>.offset(of: \LensOpticsUniforms.lensType), Optional(0))
        XCTAssertEqual(MemoryLayout<LensOpticsUniforms>.offset(of: \LensOpticsUniforms.lateralCA), Optional(40))
        XCTAssertEqual(MemoryLayout<LensOpticsUniforms>.offset(of: \LensOpticsUniforms.opticalTintR), Optional(64))
        XCTAssertEqual(MemoryLayout<LensOpticsUniforms>.offset(of: \LensOpticsUniforms.flags), Optional(76))
    }

    func testLensOpticsBypassAndPresets() {
        let off = OpticalModulator.makeLensOpticsUniforms(state: .off, aspect: 16.0 / 9.0, rotationQuadrants: 0)
        XCTAssertEqual(off.lensType, 0)
        XCTAssertEqual(off.strength, 0)

        let zeroStrength = OpticalModulator.makeLensOpticsUniforms(
            state: LensOpticsState(kind: .noct50, strength: 0, apertureFStop: 0.95),
            aspect: 1.5, rotationQuadrants: 0)
        XCTAssertEqual(zeroStrength.strength, 0)

        let noct = OpticalModulator.makeLensOpticsUniforms(
            state: LensOpticsState(kind: .noct50, strength: 1, apertureFStop: 0.95),
            aspect: 1.5, rotationQuadrants: 0)
        XCTAssertEqual(noct.lensType, 1)
        XCTAssertEqual(noct.sphericalGlowGain, 0.62, accuracy: 1e-6)
        XCTAssertEqual(noct.sphericalGlowKnee, 0.25, accuracy: 1e-6)
        XCTAssertEqual(noct.microContrastGain, 0.10, accuracy: 1e-6)
        XCTAssertEqual(noct.vignetteK, 0.48, accuracy: 1e-6)
        XCTAssertEqual(noct.lateralCA, 0.0012, accuracy: 1e-7)

        let classic = OpticalModulator.makeLensOpticsUniforms(
            state: LensOpticsState(kind: .classic35, strength: 1, apertureFStop: 2),
            aspect: 1.5, rotationQuadrants: 1)
        XCTAssertEqual(classic.lensType, 2)
        XCTAssertEqual(classic.swirlStrength, 0.0018, accuracy: 1e-7)
        XCTAssertEqual(classic.flags & 1, 1)

        let anamorphic = OpticalModulator.makeLensOpticsUniforms(
            state: LensOpticsState(kind: .anamorphic40, strength: 1, apertureFStop: 2),
            aspect: 1.5, rotationQuadrants: 0)
        XCTAssertEqual(anamorphic.lensType, 3)
        XCTAssertEqual(anamorphic.streakGain, 0.78, accuracy: 1e-6)
        XCTAssertEqual(anamorphic.streakThreshold, 0.72, accuracy: 1e-6)
        XCTAssertEqual(anamorphic.opticalTintB, 1.55, accuracy: 1e-6)
        XCTAssertEqual(anamorphic.flags & 1, 0)

        let helios = OpticalModulator.makeLensOpticsUniforms(
            state: LensOpticsState(kind: .helios58, strength: 1, apertureFStop: 2),
            aspect: 1.5, rotationQuadrants: 3)
        XCTAssertEqual(helios.lensType, 4)
        XCTAssertEqual(helios.swirlStrength, 0.0085, accuracy: 1e-7)
        XCTAssertEqual(helios.microContrastGain, -0.04, accuracy: 1e-6)
        XCTAssertEqual(helios.flags & 1, 1)
    }

    func testPass1AndS9OffBypassZeroDeviation() throws {
        let gpu = try device()
        guard let library = gpu.makeDefaultLibrary() else {
            throw XCTSkip("default metallib unavailable")
        }
        let queue = try XCTUnwrap(gpu.makeCommandQueue())
        let zero = OpticalFilterUniforms()
        let builtOff = OpticalModulator.makeOpticalFilterUniforms(state: .off)

        let s9Off = try renderS9(
            gpu: gpu, library: library, queue: queue,
            fill: SIMD3(repeating: 0.18), opticalFilters: zero)
        let s9Built = try renderS9(
            gpu: gpu, library: library, queue: queue,
            fill: SIMD3(repeating: 0.18), opticalFilters: builtOff)
        XCTAssertTrue(s9Off.allSatisfy(\.isFinite))
        XCTAssertEqual(s9Off.count, s9Built.count)
        for (a, b) in zip(s9Off, s9Built) {
            XCTAssertEqual(a, b, accuracy: 1.0e-6)
        }

        let pass1Off = try renderPass1(
            gpu: gpu, library: library, queue: queue, opticalFilters: zero)
        let pass1Built = try renderPass1(
            gpu: gpu, library: library, queue: queue, opticalFilters: builtOff)
        XCTAssertTrue(pass1Off.allSatisfy(\.isFinite))
        XCTAssertEqual(pass1Off.count, pass1Built.count)
        for (a, b) in zip(pass1Off, pass1Built) {
            XCTAssertEqual(a, b, accuracy: 1.0e-6)
        }

        let lensOff = LensOpticsUniforms()
        let lensBuiltOff = OpticalModulator.makeLensOpticsUniforms(
            state: .off, aspect: 1, rotationQuadrants: 0)
        let s9LensOff = try renderS9(
            gpu: gpu, library: library, queue: queue,
            fill: SIMD3(repeating: 0.18), opticalFilters: zero, lensOptics: lensOff)
        let s9LensBuilt = try renderS9(
            gpu: gpu, library: library, queue: queue,
            fill: SIMD3(repeating: 0.18), opticalFilters: zero, lensOptics: lensBuiltOff)
        for (a, b) in zip(s9LensOff, s9Off) {
            XCTAssertEqual(a, b, accuracy: 1.0e-6)
        }
        for (a, b) in zip(s9LensBuilt, s9Off) {
            XCTAssertEqual(a, b, accuracy: 1.0e-6)
        }
        let pass1LensOff = try renderPass1(
            gpu: gpu, library: library, queue: queue, opticalFilters: zero, lensOptics: lensOff)
        for (a, b) in zip(pass1LensOff, pass1Off) {
            XCTAssertEqual(a, b, accuracy: 1.0e-6)
        }
    }

    func testGNDLinearAttenuationAccuracy() throws {
        let gpu = try device()
        guard let library = gpu.makeDefaultLibrary() else {
            throw XCTSkip("default metallib unavailable")
        }
        let queue = try XCTUnwrap(gpu.makeCommandQueue())
        let width = 64
        let height = 64
        let base: Float = 0.18
        let off = try renderS9(
            gpu: gpu, library: library, queue: queue,
            fill: SIMD3(repeating: base), opticalFilters: OpticalFilterUniforms(),
            width: width, height: height)
        XCTAssertTrue(off.allSatisfy(\.isFinite))

        var previousTop = luma(off, x: width / 2, y: 1, width: width)
        for stops in [Float(1), Float(2), Float(3)] {
            let filters = OpticalModulator.makeOpticalFilterUniforms(state: gndState(stops: stops))
            let graded = try renderS9(
                gpu: gpu, library: library, queue: queue,
                fill: SIMD3(repeating: base), opticalFilters: filters,
                width: width, height: height)
            XCTAssertTrue(graded.allSatisfy(\.isFinite))
            let scaled = try renderS9(
                gpu: gpu, library: library, queue: queue,
                fill: SIMD3(repeating: base * exp2(-stops)), opticalFilters: OpticalFilterUniforms(),
                width: width, height: height)
            let top = luma(graded, x: width / 2, y: 1, width: width)
            let expectedTop = luma(scaled, x: width / 2, y: 1, width: width)
            XCTAssertEqual(top, expectedTop, accuracy: 0.02)
            XCTAssertLessThan(top, previousTop - 0.005)
            previousTop = top

            var column: [Float] = []
            column.reserveCapacity(height)
            for y in 0..<height {
                column.append(luma(graded, x: width / 2, y: y, width: width))
            }
            for y in 1..<height {
                XCTAssertGreaterThanOrEqual(column[y] + 1.0e-4, column[y - 1])
            }
            let bottom = luma(graded, x: width / 2, y: height - 2, width: width)
            let offBottom = luma(off, x: width / 2, y: height - 2, width: width)
            XCTAssertEqual(bottom, offBottom, accuracy: 0.02)
        }

        let pass1Off = try renderPass1(
            gpu: gpu, library: library, queue: queue,
            opticalFilters: OpticalFilterUniforms(), width: width, height: height)
        var previousPass1Top = luma(pass1Off, x: width / 2, y: 1, width: width)
        for stops in [Float(1), Float(2), Float(3)] {
            let filters = OpticalModulator.makeOpticalFilterUniforms(state: gndState(stops: stops))
            let graded = try renderPass1(
                gpu: gpu, library: library, queue: queue,
                opticalFilters: filters, width: width, height: height)
            XCTAssertTrue(graded.allSatisfy(\.isFinite))
            let top = luma(graded, x: width / 2, y: 1, width: width)
            let bottom = luma(graded, x: width / 2, y: height - 2, width: width)
            XCTAssertLessThan(top, previousPass1Top)
            XCTAssertLessThan(top, bottom)
            previousPass1Top = top
            var column: [Float] = []
            for y in 0..<height {
                column.append(luma(graded, x: width / 2, y: y, width: width))
            }
            for y in 1..<height {
                XCTAssertGreaterThanOrEqual(column[y] + 1.0e-3, column[y - 1])
            }
        }
    }

    func testDiffusionModesDifferentiation() throws {
        let gpu = try device()
        guard let library = gpu.makeDefaultLibrary() else {
            throw XCTSkip("default metallib unavailable")
        }
        let queue = try XCTUnwrap(gpu.makeCommandQueue())
        let width = 64
        let height = 64
        let cx = width / 2
        let cy = height / 2

        var pointPixels = [SIMD4<Float16>](
            repeating: SIMD4(Float16(0.012), Float16(0.012), Float16(0.012), Float16(1)),
            count: width * height)
        pointPixels[cy * width + cx] = SIMD4(Float16(4), Float16(4), Float16(4), Float16(1))
        let pointOff = try renderS9Pixels(
            gpu: gpu, library: library, queue: queue, pixels: &pointPixels,
            opticalFilters: OpticalFilterUniforms(), width: width, height: height)

        var midPixels = [SIMD4<Float16>](
            repeating: SIMD4(Float16(0.28), Float16(0.28), Float16(0.28), Float16(1)),
            count: width * height)
        let midOff = try renderS9Pixels(
            gpu: gpu, library: library, queue: queue, pixels: &midPixels,
            opticalFilters: OpticalFilterUniforms(), width: width, height: height)

        var edgePixels = [SIMD4<Float16>](
            repeating: SIMD4(Float16(0.12), Float16(0.12), Float16(0.12), Float16(1)),
            count: width * height)
        for y in 0..<height {
            for x in (width / 2)..<width {
                edgePixels[y * width + x] = SIMD4(Float16(0.62), Float16(0.62), Float16(0.62), Float16(1))
            }
        }
        let edgeOff = try renderS9Pixels(
            gpu: gpu, library: library, queue: queue, pixels: &edgePixels,
            opticalFilters: OpticalFilterUniforms(), width: width, height: height)

        func renderKind(_ kind: OpticalDiffusionKind, strength: Float, pixels: inout [SIMD4<Float16>]) throws -> [Float] {
            let filters = OpticalModulator.makeOpticalFilterUniforms(
                state: OpticalFilterState(
                    diffusionKind: kind, diffusionStrength: strength,
                    gndStops: 0, gndCenterX: 0.5, gndCenterY: 0.33,
                    gndAngleDeg: 0, gndWidth: 0.35, gndFlipped: false))
            return try renderS9Pixels(
                gpu: gpu, library: library, queue: queue, pixels: &pixels,
                opticalFilters: filters, width: width, height: height)
        }

        var pointCopy = pointPixels
        let blackPoint = try renderKind(.blackMist, strength: 1, pixels: &pointCopy)
        pointCopy = pointPixels
        let whitePoint = try renderKind(.whiteMist, strength: 1, pixels: &pointCopy)
        pointCopy = pointPixels
        let pearlPoint = try renderKind(.pearlescent, strength: 1, pixels: &pointCopy)
        XCTAssertTrue(blackPoint.allSatisfy(\.isFinite))
        XCTAssertTrue(whitePoint.allSatisfy(\.isFinite))
        XCTAssertTrue(pearlPoint.allSatisfy(\.isFinite))

        let darkIdx = (cy * width + 4) * 3
        let haloIdx = (cy * width + (cx + 3)) * 3
        let blackDarkDelta = abs(blackPoint[darkIdx] - pointOff[darkIdx])
        let whiteDarkDelta = abs(whitePoint[darkIdx] - pointOff[darkIdx])
        XCTAssertLessThan(blackDarkDelta, whiteDarkDelta)
        XCTAssertGreaterThan(blackPoint[haloIdx], pointOff[haloIdx] + 0.002)

        var midCopy = midPixels
        let blackMid = try renderKind(.blackMist, strength: 1, pixels: &midCopy)
        midCopy = midPixels
        let whiteMid = try renderKind(.whiteMist, strength: 1, pixels: &midCopy)
        let whiteAir = meanAbsDelta(whiteMid, midOff)
        let blackAir = meanAbsDelta(blackMid, midOff)
        XCTAssertGreaterThan(whiteAir, blackAir)
        XCTAssertGreaterThan(meanLuma(whiteMid), meanLuma(midOff))

        var edgeCopy = edgePixels
        let whiteEdge = try renderKind(.whiteMist, strength: 1, pixels: &edgeCopy)
        edgeCopy = edgePixels
        let pearlEdge = try renderKind(.pearlescent, strength: 1, pixels: &edgeCopy)
        let sampleY = height / 2
        let left = ((sampleY * width) + (width / 2 - 2)) * 3
        let right = ((sampleY * width) + (width / 2 + 2)) * 3
        let offContrast = abs(edgeOff[right] - edgeOff[left])
        let whiteContrast = abs(whiteEdge[right] - whiteEdge[left])
        let pearlContrast = abs(pearlEdge[right] - pearlEdge[left])
        XCTAssertGreaterThan(pearlContrast, whiteContrast)
        XCTAssertLessThan(abs(pearlContrast - offContrast), abs(whiteContrast - offContrast) + 0.02)

        let grades: [Float] = [0.18, 0.35, 0.62, 1.00]
        for kind in [OpticalDiffusionKind.blackMist, .whiteMist, .pearlescent] {
            var previous: Float = -1
            for strength in grades {
                var pixels = pointPixels
                let graded = try renderKind(kind, strength: strength, pixels: &pixels)
                XCTAssertTrue(graded.allSatisfy(\.isFinite))
                let delta = meanAbsDelta(graded, pointOff)
                XCTAssertGreaterThan(delta, previous)
                previous = delta
            }
        }

        var redPoint = [SIMD4<Float16>](
            repeating: SIMD4(Float16(0.03), Float16(0.03), Float16(0.03), Float16(1)),
            count: width * height)
        redPoint[cy * width + cx] = SIMD4(Float16(3.5), Float16(0.08), Float16(0.06), Float16(1))
        var redCopy = redPoint
        let blackRed = try renderKind(.blackMist, strength: 0.35, pixels: &redCopy)
        let haloNeighbor = (cy * width + (cx + 4)) * 3
        XCTAssertGreaterThan(blackRed[haloNeighbor], blackRed[haloNeighbor + 2] + 0.008)

        var midCopyQ = midPixels
        let blackMidQ = try renderKind(.blackMist, strength: 0.35, pixels: &midCopyQ)
        midCopyQ = midPixels
        let whiteMidQ = try renderKind(.whiteMist, strength: 0.35, pixels: &midCopyQ)
        let blackLiftQ = meanLuma(blackMidQ) - meanLuma(midOff)
        let whiteLiftQ = meanLuma(whiteMidQ) - meanLuma(midOff)
        XCTAssertGreaterThan(whiteLiftQ, blackLiftQ + 0.004)
        XCTAssertGreaterThan(meanAbsDelta(whiteMidQ, midOff), meanAbsDelta(blackMidQ, midOff) + 0.003)

        func s9Delta(_ kind: OpticalDiffusionKind) throws -> Float {
            var pixels = midPixels
            return meanAbsDelta(try renderKind(kind, strength: 0.35, pixels: &pixels), midOff)
        }
        func pass1Delta(_ kind: OpticalDiffusionKind) throws -> Float {
            let filters = OpticalModulator.makeOpticalFilterUniforms(
                state: OpticalFilterState(
                    diffusionKind: kind, diffusionStrength: 0.35,
                    gndStops: 0, gndCenterX: 0.5, gndCenterY: 0.33,
                    gndAngleDeg: 0, gndWidth: 0.35, gndFlipped: false))
            let out = try renderPass1(
                gpu: gpu, library: library, queue: queue,
                opticalFilters: filters, width: width, height: height)
            return meanAbsDelta(out, midOff)
        }
        let s9BlackWhiteGap = try s9Delta(.whiteMist) - s9Delta(.blackMist)
        let p1BlackWhiteGap = try pass1Delta(.whiteMist) - pass1Delta(.blackMist)
        XCTAssertGreaterThan(s9BlackWhiteGap, 0.002)
        XCTAssertGreaterThan(p1BlackWhiteGap, 0.002)
        XCTAssertEqual(s9BlackWhiteGap, p1BlackWhiteGap, accuracy: 0.02)
    }

    func testOpticalFiltersRejectNonFiniteOutputs() throws {
        let gpu = try device()
        guard let library = gpu.makeDefaultLibrary() else {
            throw XCTSkip("default metallib unavailable")
        }
        let queue = try XCTUnwrap(gpu.makeCommandQueue())
        let width = 32
        let height = 32
        var pixels = [SIMD4<Float16>](
            repeating: SIMD4(Float16(0.18), Float16(0.18), Float16(0.18), Float16(1)),
            count: width * height)
        pixels[0] = SIMD4(Float16(80), Float16(80), Float16(80), Float16(1))
        for kind in [OpticalDiffusionKind.blackMist, .whiteMist, .pearlescent] {
            var state = OpticalFilterState(
                diffusionKind: kind, diffusionStrength: 1,
                gndStops: 3, gndCenterX: 0.5, gndCenterY: 0.33,
                gndAngleDeg: 0, gndWidth: 0.35, gndFlipped: false)
            let filters = OpticalModulator.makeOpticalFilterUniforms(state: state)
            var copy = pixels
            let graded = try renderS9Pixels(
                gpu: gpu, library: library, queue: queue, pixels: &copy,
                opticalFilters: filters, width: width, height: height)
            XCTAssertTrue(graded.allSatisfy(\.isFinite))
            state.gndFlipped = true
            let flipped = OpticalModulator.makeOpticalFilterUniforms(state: state)
            copy = pixels
            let flippedOut = try renderS9Pixels(
                gpu: gpu, library: library, queue: queue, pixels: &copy,
                opticalFilters: flipped, width: width, height: height)
            XCTAssertTrue(flippedOut.allSatisfy(\.isFinite))
        }
        let pass1 = try renderPass1(
            gpu: gpu, library: library, queue: queue,
            opticalFilters: OpticalModulator.makeOpticalFilterUniforms(state: gndState(stops: 3)),
            width: width, height: height)
        XCTAssertTrue(pass1.allSatisfy(\.isFinite))
    }

    private func gndState(stops: Float) -> OpticalFilterState {
        OpticalFilterState(
            diffusionKind: .off, diffusionStrength: 0,
            gndStops: stops, gndCenterX: 0.5, gndCenterY: 0.33,
            gndAngleDeg: 0, gndWidth: 0.35, gndFlipped: false)
    }

    private func renderS9(
        gpu: MTLDevice,
        library: MTLLibrary,
        queue: MTLCommandQueue,
        fill: SIMD3<Float>,
        opticalFilters: OpticalFilterUniforms,
        lensOptics: LensOpticsUniforms = LensOpticsUniforms(),
        width: Int = 32,
        height: Int = 32
    ) throws -> [Float] {
        var pixels = [SIMD4<Float16>](
            repeating: SIMD4(Float16(fill.x), Float16(fill.y), Float16(fill.z), Float16(1)),
            count: width * height)
        return try renderS9Pixels(
            gpu: gpu, library: library, queue: queue, pixels: &pixels,
            opticalFilters: opticalFilters, lensOptics: lensOptics, width: width, height: height)
    }

    private func renderS9Pixels(
        gpu: MTLDevice,
        library: MTLLibrary,
        queue: MTLCommandQueue,
        pixels: inout [SIMD4<Float16>],
        opticalFilters: OpticalFilterUniforms,
        lensOptics: LensOpticsUniforms = LensOpticsUniforms(),
        width: Int,
        height: Int
    ) throws -> [Float] {
        let pyramid = try S9PyramidBlurPass25Pipeline(device: gpu, library: library)
        let pass3 = try S9BurstMergePass3Pipeline(device: gpu, library: library)
        let lut = try makeIdentityLutTexture(gpu, dim: 33)
        let linear = try uploadLinearTexture(gpu, width: width, height: height, pixels: &pixels)
        let commandBuffer = try XCTUnwrap(queue.makeCommandBuffer())
        let pyramidOut = try pyramid.encode(
            croppedLinearTex: linear, halationThreshold: 0.85, commandBuffer: commandBuffer)
        let graded = try pass3.encode(
            croppedLinearTex: linear,
            pyramidOutputs: pyramidOut,
            nativeLumixCubeLUT: lut,
            microContrastAmount: 0,
            halationStrength: 0,
            mistStrength: 0,
            opticalFilters: opticalFilters,
            lensOptics: lensOptics,
            commandBuffer: commandBuffer)
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        return try readRGB16(gpu, queue: queue, texture: graded)
    }

    private func renderPass1(
        gpu: MTLDevice,
        library: MTLLibrary,
        queue: MTLCommandQueue,
        opticalFilters: OpticalFilterUniforms,
        lensOptics: LensOpticsUniforms = LensOpticsUniforms(),
        width: Int = 32,
        height: Int = 32
    ) throws -> [Float] {
        let optical = try OpticalPipeline(device: gpu, library: library)
        func texture(_ format: MTLPixelFormat, _ w: Int, _ h: Int) throws -> MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format, width: w, height: h, mipmapped: false)
            descriptor.storageMode = .shared
            descriptor.usage = [.shaderRead, .shaderWrite]
            return try XCTUnwrap(gpu.makeTexture(descriptor: descriptor))
        }
        let inputY = try texture(.r16Unorm, width, height)
        let inputUV = try texture(.rg16Unorm, width / 2, height / 2)
        let yWords = [UInt16](repeating: 512 << 6, count: width * height)
        yWords.withUnsafeBytes {
            inputY.replace(
                region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                withBytes: $0.baseAddress!, bytesPerRow: width * 2)
        }
        let uvWords = [UInt16](repeating: 512 << 6, count: (width / 2) * (height / 2) * 2)
        uvWords.withUnsafeBytes {
            inputUV.replace(
                region: MTLRegionMake2D(0, 0, width / 2, height / 2), mipmapLevel: 0,
                withBytes: $0.baseAddress!, bytesPerRow: width * 2)
        }
        let lut = try makeIdentityLutTexture(gpu, dim: 33)
        let pyrB = try texture(.rgba16Float, max(1, width / 4), max(1, height / 4))
        let pyrC = try texture(.rg16Float, max(1, width / 8), max(1, height / 8))
        var pyrBFill = [SIMD4<Float16>](
            repeating: SIMD4(Float16(0.42), Float16(0), Float16(0), Float16(1)),
            count: pyrB.width * pyrB.height)
        pyrB.replace(
            region: MTLRegionMake2D(0, 0, pyrB.width, pyrB.height), mipmapLevel: 0,
            withBytes: &pyrBFill, bytesPerRow: pyrB.width * MemoryLayout<SIMD4<Float16>>.stride)
        var pyrCFill = [SIMD2<Float16>](
            repeating: SIMD2(Float16(0), Float16(0.42)), count: pyrC.width * pyrC.height)
        pyrC.replace(
            region: MTLRegionMake2D(0, 0, pyrC.width, pyrC.height), mipmapLevel: 0,
            withBytes: &pyrCFill, bytesPerRow: pyrC.width * MemoryLayout<SIMD2<Float16>>.stride)
        let noise = try texture(.r16Float, 1, 1)
        var noiseHalf = Float16(0.5)
        noise.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &noiseHalf, bytesPerRow: 2)
        let preview = try texture(.rgba16Float, width, height)
        let outY = try texture(.r16Unorm, width, height)
        let outUV = try texture(.rg16Unorm, width / 2, height / 2)
        var params = OpticalControlParams.defaults(for: .s)
        params.desharpStrength = 0
        params.invLtmStrength = 0
        params.halationStrength = 0
        params.vignetteStrength = 0
        params.grainSigma = 0
        params.mistStrength = 0
        var uniforms = OpticalModulator().makeUniforms(
            tier: .s, topLeftChroma: false, params: params,
            rotationQuadrants: 0, histSlot: 0, frameSeq: 0, debugViewMode: 0,
            sourceWidth: width, sourceHeight: height)
        uniforms.maxEdrHeadroom = 1
        let command = try XCTUnwrap(queue.makeCommandBuffer())
        let textures: [MTLTexture?] = [inputY, inputUV, lut, pyrB, pyrC, noise, preview, outY, outUV]
        try optical.encode(
            command: command, tier: .s, mode: .idle1080p, topLeft: false, serious: false,
            recordingTransfer: false, uniforms: &uniforms, textures: textures,
            opticalFilters: opticalFilters,
            lensOptics: lensOptics)
        command.commit()
        command.waitUntilCompleted()
        return try readRGB16(gpu, queue: queue, texture: preview)
    }

    private func luma(_ rgb: [Float], x: Int, y: Int, width: Int) -> Float {
        let i = (y * width + x) * 3
        return 0.2126 * rgb[i] + 0.7152 * rgb[i + 1] + 0.0722 * rgb[i + 2]
    }

    private func meanLuma(_ rgb: [Float]) -> Float {
        var sum: Float = 0
        var count: Float = 0
        var i = 0
        while i + 2 < rgb.count {
            sum += 0.2126 * rgb[i] + 0.7152 * rgb[i + 1] + 0.0722 * rgb[i + 2]
            count += 1
            i += 3
        }
        return sum / max(count, 1)
    }

    private func meanAbsDelta(_ a: [Float], _ b: [Float]) -> Float {
        let n = min(a.count, b.count)
        guard n > 0 else { return 0 }
        var sum: Float = 0
        for i in 0..<n { sum += abs(a[i] - b[i]) }
        return sum / Float(n)
    }

    private func makeIdentityLutTexture(_ gpu: MTLDevice, dim: Int) throws -> MTLTexture {
        let desc = MTLTextureDescriptor()
        desc.textureType = .type3D
        desc.pixelFormat = .rgba16Float
        desc.width = dim
        desc.height = dim
        desc.depth = dim
        desc.usage = [.shaderRead]
        let tex = try XCTUnwrap(gpu.makeTexture(descriptor: desc))
        let maxIdx = Float(dim - 1)
        var lutData = [SIMD4<Float16>](repeating: SIMD4(0, 0, 0, 1), count: dim * dim * dim)
        for ib in 0 ..< dim {
            for ig in 0 ..< dim {
                for ir in 0 ..< dim {
                    let idx = (ib * dim + ig) * dim + ir
                    lutData[idx] = SIMD4(
                        Float16(Float(ir) / maxIdx),
                        Float16(Float(ig) / maxIdx),
                        Float16(Float(ib) / maxIdx),
                        Float16(1))
                }
            }
        }
        let region = MTLRegion(origin: MTLOrigin(x: 0, y: 0, z: 0), size: MTLSize(width: dim, height: dim, depth: dim))
        tex.replace(region: region, mipmapLevel: 0, slice: 0, withBytes: lutData, bytesPerRow: dim * 8, bytesPerImage: dim * dim * 8)
        return tex
    }

    private func uploadLinearTexture(
        _ gpu: MTLDevice,
        width: Int,
        height: Int,
        pixels: inout [SIMD4<Float16>]
    ) throws -> MTLTexture {
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
        desc.usage = [.shaderRead, .shaderWrite]
        let tex = try XCTUnwrap(gpu.makeTexture(descriptor: desc))
        let region = MTLRegion(origin: MTLOrigin(x: 0, y: 0, z: 0), size: MTLSize(width: width, height: height, depth: 1))
        tex.replace(region: region, mipmapLevel: 0, withBytes: &pixels, bytesPerRow: width * MemoryLayout<SIMD4<Float16>>.stride)
        return tex
    }

    private func readRGB16(_ gpu: MTLDevice, queue: MTLCommandQueue, texture: MTLTexture) throws -> [Float] {
        let stagingDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: texture.pixelFormat, width: texture.width, height: texture.height, mipmapped: false)
        stagingDesc.storageMode = .shared
        stagingDesc.usage = [.shaderRead]
        let staging = try XCTUnwrap(gpu.makeTexture(descriptor: stagingDesc))
        let commandBuffer = try XCTUnwrap(queue.makeCommandBuffer())
        let blit = try XCTUnwrap(commandBuffer.makeBlitCommandEncoder())
        blit.copy(
            from: texture, sourceSlice: 0, sourceLevel: 0,
            sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
            sourceSize: MTLSize(width: texture.width, height: texture.height, depth: 1),
            to: staging, destinationSlice: 0, destinationLevel: 0,
            destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        blit.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        var halfs = [SIMD4<Float16>](repeating: .zero, count: texture.width * texture.height)
        let region = MTLRegion(
            origin: MTLOrigin(x: 0, y: 0, z: 0),
            size: MTLSize(width: texture.width, height: texture.height, depth: 1))
        staging.getBytes(
            &halfs, bytesPerRow: texture.width * MemoryLayout<SIMD4<Float16>>.stride,
            from: region, mipmapLevel: 0)
        return halfs.flatMap { [Float($0.x), Float($0.y), Float($0.z)] }
    }
}
