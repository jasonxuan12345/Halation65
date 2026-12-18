import Foundation
#if canImport(UIKit)
import UIKit
import CoreImage
#endif

enum LUTPreviewRenderer {
#if canImport(UIKit)
    private static let cache = NSCache<NSString, UIImage>()
    private static let ciContext = CIContext(options: [.cacheIntermediates: true])
#endif

    static func sampleImage() -> UIImage? {
#if canImport(UIKit)
        let subdirectories: [String?] = [nil, "Resources"]
        for subdirectory in subdirectories {
            if let url = Bundle.main.url(
                forResource: "lut_preview_sample",
                withExtension: "jpg",
                subdirectory: subdirectory
            ) {
                return UIImage(contentsOfFile: url.path)
            }
        }
#endif
        return nil
    }

    static func renderedImage(for entry: LUTEntry, lutDirectory: URL) async -> UIImage? {
#if canImport(UIKit)
        let key = entry.id as NSString
        if let cached = cache.object(forKey: key) { return cached }
        guard let sample = sampleImage() else { return nil }
        guard let text = try? loadCubeText(for: entry, lutDirectory: lutDirectory),
              let parsed = try? CubeLUTImporter.parseCube(text),
              let rendered = applyLUT(parsed, to: sample) else {
            return sample
        }
        cache.setObject(rendered, forKey: key)
        return rendered
#else
        return nil
#endif
    }

#if canImport(UIKit)
    private static func loadCubeText(for entry: LUTEntry, lutDirectory: URL) throws -> String {
        let data: Data
        if entry.isImported, let fileName = entry.fileName {
            data = try Data(contentsOf: lutDirectory.appendingPathComponent(fileName))
        } else {
            let stem = entry.fileName?.replacingOccurrences(of: ".cube", with: "") ?? entry.id
            let directories = ["Resources/LUTs", "LUTs", nil] as [String?]
            var resolved: URL?
            for directory in directories {
                if let url = Bundle.main.url(forResource: stem, withExtension: "cube", subdirectory: directory) {
                    resolved = url
                    break
                }
            }
            guard let url = resolved else {
                throw UIDataError.invalid("找不到内置 LUT 文件。")
            }
            data = try Data(contentsOf: url)
        }
        guard var text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) else {
            throw UIDataError.invalid("LUT 文件需使用 UTF-8 文本编码。")
        }
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        return text
    }

    private static func applyLUT(_ parsed: CubeLUTImporter.ParsedCube, to image: UIImage) -> UIImage? {
        guard let cgImage = image.cgImage else { return nil }
        let size = parsed.size
        var floats = [Float]()
        floats.reserveCapacity(size * size * size * 4)
        for b in 0..<size {
            for g in 0..<size {
                for r in 0..<size {
                    let v = parsed.grid[(b * size + g) * size + r]
                    floats.append(Float(v.x))
                    floats.append(Float(v.y))
                    floats.append(Float(v.z))
                    floats.append(1)
                }
            }
        }
        let cubeData = floats.withUnsafeBufferPointer { Data(buffer: $0) }
        let input = CIImage(cgImage: cgImage)
        guard let filter = CIFilter(name: "CIColorCubeWithColorSpace") else { return nil }
        filter.setValue(input, forKey: kCIInputImageKey)
        filter.setValue(size, forKey: "inputCubeDimension")
        filter.setValue(cubeData, forKey: "inputCubeData")
        filter.setValue(CGColorSpaceCreateDeviceRGB(), forKey: "inputColorSpace")
        guard let output = filter.outputImage else { return nil }
        let extent = input.extent
        guard let outCG = ciContext.createCGImage(output, from: extent) else { return nil }
        return UIImage(cgImage: outCG, scale: image.scale, orientation: image.imageOrientation)
    }
#endif
}