import AVFoundation
import Metal
import QuartzCore
import UIKit

// Mutable rendering state is queue-confined. attach configures UIKit's layer on
// main before publishing it to queue. LUT ownership crosses queues via atomic leases.
final class M0ProbeRenderer: @unchecked Sendable {
    let device: MTLDevice
    let ring: LutTextureRing
    private let commandQueue: MTLCommandQueue
    private let mapper: MetalPipelineBridge
    private let checksumPipeline: MTLComputePipelineState
    private var pipelines: [Int: MTLRenderPipelineState] = [:]
    private let queue = DispatchQueue(label: "com.halation65.m0.render", qos: .userInteractive)
    private var layer: CAMetalLayer?
    private var tier: CaptureTier = .b
    private var stripes = false
    private var telemetry = RenderTelemetry()
    private let checksums: [MTLBuffer]
    private var freeBuffers = [0, 1, 2]
    private var drainWaiters: [CheckedContinuation<Void, Never>] = []
    private var screenshot: ((Result<URL, Error>) -> Void)?

    init() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let commands = device.makeCommandQueue(),
              let mapper = MetalPipelineBridge(device: device), let library = device.makeDefaultLibrary(),
              let vertex = library.makeFunction(name: "m0Vertex"),
              let checksum = library.makeFunction(name: "m0LutChecksum") else {
            throw NSError(domain: "Halation65.Metal", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Metal 初始化失败"])
        }
        self.device = device
        commandQueue = commands
        self.mapper = mapper
        ring = try LutTextureRing(device: device)
        checksumPipeline = try device.makeComputePipelineState(function: checksum)
        checksums = try (0..<3).map { _ in
            guard let buffer = device.makeBuffer(length: 256 * 4, options: .storageModeShared) else {
                throw NSError(domain: "Halation65.Metal", code: 2)
            }
            return buffer
        }
        for tier in CaptureTier.allCases {
            for stripes in [false, true] {
                for topLeft in [false, true] {
                    let values = MTLFunctionConstantValues()
                    var flags = [tier != .b, stripes, tier != .b, topLeft]
                    for i in flags.indices {
                        values.setConstantValue(&flags[i], type: .bool, index: i)
                    }
                    let fragment = try library.makeFunction(name: "m0Fragment", constantValues: values)
                    let descriptor = MTLRenderPipelineDescriptor()
                    descriptor.vertexFunction = vertex
                    descriptor.fragmentFunction = fragment
                    descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
                    pipelines[Self.key(tier, stripes, topLeft)] = try device.makeRenderPipelineState(descriptor: descriptor)
                }
            }
        }
    }

    private static func key(_ tier: CaptureTier, _ stripes: Bool, _ topLeft: Bool) -> Int {
        tier.idtMode * 4 + (stripes ? 2 : 0) + (topLeft ? 1 : 0)
    }

    func attach(_ layer: CAMetalLayer) {
        layer.device = device
        layer.pixelFormat = .bgra8Unorm
        layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        layer.wantsExtendedDynamicRangeContent = false
        layer.framebufferOnly = false
        layer.drawableSize = CGSize(width: 1080, height: 1920)
        layer.maximumDrawableCount = 3
        layer.allowsNextDrawableTimeout = true
        queue.async { self.layer = layer }
    }

    func configure(tier: CaptureTier, stripes: Bool) async {
        await withCheckedContinuation { continuation in
            queue.async {
                self.tier = tier
                self.stripes = stripes
                continuation.resume()
            }
        }
    }

    func setStripes(_ value: Bool) { queue.async { self.stripes = value } }

    func receive(_ sample: CMSampleBuffer) {
        guard ring.inFlight.wait(timeout: .now()) == .success else {
            queue.async { self.telemetry.received += 1; self.telemetry.inFlightDrops += 1 }
            return
        }
        queue.async { self.render(sample) }
    }

    func dropped(_ sample: CMSampleBuffer) {
        let attachments = CMCopyDictionaryOfAttachments(allocator: kCFAllocatorDefault,
            target: sample, attachmentMode: kCMAttachmentMode_ShouldPropagate) as? [String: Any]
        let reason = attachments?[kCMSampleBufferAttachmentKey_DroppedFrameReason as String]
            .map { String(describing: $0) } ?? "unknown"
        queue.async {
            self.telemetry.captureDrops += 1
            self.telemetry.dropReasons[reason, default: 0] += 1
        }
    }

    func snapshot() async -> RenderTelemetry {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: self.telemetry) }
        }
    }

    // Stop camera first when changing tier. Wait for callbacks AND lease recycling,
    // rather than relying on ordering of different command-buffer completion blocks.
    func drain() async {
        await withCheckedContinuation { continuation in
            queue.async {
                if self.freeBuffers.count == 3 { continuation.resume() }
                else { self.drainWaiters.append(continuation) }
            }
        }
    }

    func saveStripes() async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                guard self.screenshot == nil else {
                    continuation.resume(throwing: NSError(domain: "Halation65.Screenshot", code: 1))
                    return
                }
                self.stripes = true
                self.screenshot = { continuation.resume(with: $0) }
                // No indefinite UI wait when capture has stopped or the app is backgrounded.
                self.queue.asyncAfter(deadline: .now() + 5) {
                    if let pending = self.screenshot {
                        self.screenshot = nil
                        pending(.failure(NSError(domain: "Halation65.Screenshot", code: 2,
                            userInfo: [NSLocalizedDescriptionKey: "5 秒内未收到可截图的相机帧"])))
                    }
                }
            }
        }
    }

    private func render(_ sample: CMSampleBuffer) {
        telemetry.received += 1
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sample) else {
            telemetry.formatErrors += 1; ring.inFlight.signal(); return
        }
        guard CVPixelBufferGetPixelFormatType(pixelBuffer) == tier.pixelFormat else {
            telemetry.formatErrors += 1; ring.inFlight.signal(); return
        }
        let mapped: MappedCameraFrame
        do { mapped = try mapper.mapPixelBuffer(pixelBuffer) }
        catch {
            telemetry.mappingErrors += 1
            if telemetry.errors.count < 20 { telemetry.errors.append(error.localizedDescription) }
            ring.inFlight.signal(); return
        }
        guard let lease = ring.acquire() else { ring.inFlight.signal(); return }
        guard lease.tier == tier else {
            telemetry.formatErrors += 1; ring.release(lease); ring.inFlight.signal(); return
        }
        guard let drawable = layer?.nextDrawable(), let command = commandQueue.makeCommandBuffer() else {
            telemetry.noDrawableDrops += 1; ring.release(lease); ring.inFlight.signal(); return
        }
        let bufferIndex = freeBuffers.removeLast()
        let audit = mapped.audit
        telemetry.lastAudit = audit.mapValues { String(describing: $0) }
        let attachments = (CVBufferCopyAttachments(pixelBuffer, .shouldPropagate) as? [String: Any]) ?? [:]
        telemetry.attachmentValues = attachments.mapValues { String(describing: $0) }
        let topLeft = (attachments[kCVImageBufferChromaLocationTopFieldKey as String] as? String)
            == (kCVImageBufferChromaLocation_TopLeft as String)
        let pendingScreenshot = screenshot
        screenshot = nil
        var captureTexture: MTLTexture?
        if pendingScreenshot != nil {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm,
                width: drawable.texture.width, height: drawable.texture.height, mipmapped: false)
            descriptor.storageMode = .shared
            descriptor.usage = [.renderTarget, .shaderRead]
            captureTexture = device.makeTexture(descriptor: descriptor)
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = captureTexture ?? drawable.texture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass),
              let pipeline = pipelines[Self.key(tier, stripes, topLeft)] else {
            freeBuffers.append(bufferIndex); ring.release(lease); ring.inFlight.signal()
            telemetry.gpuErrors += 1
            pendingScreenshot?(.failure(NSError(domain: "Halation65.Render", code: 3)))
            return
        }
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(mapped.luma, index: 0)
        encoder.setFragmentTexture(mapped.chroma, index: 1)
        encoder.setFragmentTexture(lease.texture, index: 2)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        guard let compute = command.makeComputeCommandEncoder() else {
            freeBuffers.append(bufferIndex); ring.release(lease); ring.inFlight.signal()
            telemetry.gpuErrors += 1
            pendingScreenshot?(.failure(NSError(domain: "Halation65.Render", code: 4)))
            return
        }
        compute.setComputePipelineState(checksumPipeline)
        compute.setTexture(lease.texture, index: 0)
        compute.setBuffer(checksums[bufferIndex], offset: 0, index: 0)
        compute.dispatchThreads(MTLSize(width: 256, height: 1, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: 64, height: 1, depth: 1))
        compute.endEncoding()
        if let captureTexture, let blit = command.makeBlitCommandEncoder() {
            blit.copy(from: captureTexture, to: drawable.texture)
            blit.endEncoding()
        }
        command.present(drawable)
        let capturedTexture = captureTexture
        command.addCompletedHandler { completed in
            // Keep the buffer, IOSurface, CVMetalTexture wrappers and LUT lease alive here.
            withExtendedLifetime(mapped) {
                let partial = self.checksums[bufferIndex].contents().bindMemory(to: UInt32.self, capacity: 256)
                let sum = (0..<256).reduce(UInt32(0)) { $0 &+ partial[$1] }
                self.queue.async {
                    if completed.status == .completed {
                        self.telemetry.rendered += 1
                        self.telemetry.checksumFrames += 1
                        if sum != lease.checksum { self.telemetry.tearingErrors += 1 }
                        self.telemetry.lastGeneration = lease.generation
                    } else {
                        self.telemetry.gpuErrors += 1
                        if self.telemetry.errors.count < 20 {
                            self.telemetry.errors.append(completed.error?.localizedDescription ?? "GPU command failed")
                        }
                    }
                    self.ring.release(lease)
                    self.freeBuffers.append(bufferIndex)
                    self.ring.inFlight.signal()
                    if self.freeBuffers.count == 3 {
                        self.drainWaiters.forEach { $0.resume() }
                        self.drainWaiters.removeAll()
                    }
                }
            }
            if let pendingScreenshot {
                do {
                    guard completed.status == .completed, let capturedTexture else {
                        throw NSError(domain: "Halation65.Screenshot", code: 3)
                    }
                    pendingScreenshot(.success(try Self.writePNG(capturedTexture)))
                } catch { pendingScreenshot(.failure(error)) }
            }
        }
        command.commit()
    }

    private static func writePNG(_ texture: MTLTexture) throws -> URL {
        let row = texture.width * 4
        var bytes = [UInt8](repeating: 0, count: row * texture.height)
        texture.getBytes(&bytes, bytesPerRow: row,
                         from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
        let data = Data(bytes) as CFData
        guard let provider = CGDataProvider(data: data), let space = CGColorSpace(name: CGColorSpace.sRGB),
              let image = CGImage(width: texture.width, height: texture.height, bitsPerComponent: 8,
                bitsPerPixel: 32, bytesPerRow: row, space: space,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue)
                    .union(.byteOrder32Little), provider: provider, decode: nil,
                shouldInterpolate: false, intent: .defaultIntent),
              let png = UIImage(cgImage: image).pngData() else {
            throw NSError(domain: "Halation65.Screenshot", code: 4)
        }
        let directory = try M0ReportStore.directory()
        let url = directory.appendingPathComponent("m0_batch1_stripes_\(Int(Date().timeIntervalSince1970)).png")
        try png.write(to: url, options: .atomic)
        return url
    }
}
