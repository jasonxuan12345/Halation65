import Foundation

enum UIDataError: LocalizedError {
    case invalid(String)
    var errorDescription: String? {
        switch self { case .invalid(let message): return message }
    }
}

enum CubeLUTImporter {
    static let maximumBytes = 32 * 1024 * 1024

    static func suggestedSlot(fileName: String, title: String?) -> LUTSlot {
        let combined = (fileName + " " + (title ?? "")).lowercased()
        if combined.contains("709 to ") || combined.contains("709_to_") || combined.contains("709-to-") {
            return .look
        }
        let baseKeywords = [
            "applelog", "apple log", "apple_log", "apple-log",
            "slog", "s-log", "s_log", "vlog", "v-log", "v_log",
            "flog", "f-log", "f_log", "clog", "c-log", "c_log",
            "nlog", "n-log", "n_log", "logc", "dlog", "d-log",
            "cst", "conversion", "还原"
        ]
        return baseKeywords.contains(where: { combined.contains($0) }) ? .base : .look
    }

    /// Parses the entire file before copying it. No URL or display name from a
    /// document becomes a destination path; imported files receive generated IDs.
    static func importFile(_ url: URL, slot: LUTSlot? = nil, directory: URL) throws -> LUTEntry {
        guard url.pathExtension.lowercased() == "cube" else {
            throw UIDataError.invalid("请选择 .cube 格式的 3D LUT。")
        }
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard let bytes = attributes[.size] as? NSNumber, bytes.intValue <= maximumBytes else {
            throw UIDataError.invalid("LUT 文件不能大于 32 MB。")
        }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count <= maximumBytes else {
            throw UIDataError.invalid("LUT 文件不能大于 32 MB。")
        }
        guard var text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) else {
            throw UIDataError.invalid("LUT 文件需使用 UTF-8 文本编码。")
        }
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        let parsed = try parse(text)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let id = UUID().uuidString
        let fileName = id + ".cube"
        try data.write(to: directory.appendingPathComponent(fileName), options: .atomic)
        let fileStem = url.deletingPathExtension().lastPathComponent
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = String((fileStem.isEmpty ? (parsed.title ?? "未命名 LUT") : fileStem).prefix(80))
        let isTechnicalBase = suggestedSlot(fileName: fileStem, title: parsed.title) == .base || parsed.isTechnicalLogBase
        let resolvedSlot: LUTSlot = isTechnicalBase ? .base : (slot ?? .look)
        return LUTEntry(
            id: id,
            name: displayName,
            slot: resolvedSlot,
            fileName: fileName,
            cubeSize: parsed.size,
            isTechnicalLogBase: isTechnicalBase
        )
    }

    static func validate(_ text: String) throws -> (size: Int, title: String?) {
        let parsed = try parse(text)
        return (parsed.size, parsed.title)
    }

    static func parse(_ text: String) throws -> (size: Int, title: String?, isTechnicalLogBase: Bool) {
        let cube = try parseCube(text)
        return (cube.size, cube.title, cube.isTechnicalLogBase)
    }

    struct ParsedCube {
        let size: Int
        let title: String?
        let grid: [SIMD3<Double>]
        let minimum: SIMD3<Double>, maximum: SIMD3<Double>
        let vlogPhotoStyleMarker: Bool

        var isTechnicalLogBase: Bool {
            vlogPhotoStyleMarker
                || CubeLUTImporter.curveLooksTechnicalBase(grid: grid, size: size, minimum: minimum, maximum: maximum)
        }

        func sample(_ point: SIMD3<Double>) -> SIMD3<Double> {
            CubeLUTImporter.sample(grid, size: size, minimum: minimum, maximum: maximum, at: point)
        }
    }

    // Shared validation and interpolation for import and the recipe-time AE
    // headroom estimate. This is never called from the histogram hot path.
    static func parseCube(_ text: String) throws -> ParsedCube {
        var size: Int?
        var title: String?
        var grid: [SIMD3<Double>] = []
        var minimum = SIMD3<Double>(0, 0, 0)
        var maximum = SIMD3<Double>(1, 1, 1)
        var seenHeaders = Set<String>()
        let vlogMarker = text.range(of: "#LUMIXPHOTOSTYLE VLOG", options: .caseInsensitive) != nil
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)[0]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            let tokens = line.split(whereSeparator: \.isWhitespace)
            guard let first = tokens.first else { continue }
            let keyword = String(first)
            if ["TITLE", "LUT_3D_SIZE", "DOMAIN_MIN", "DOMAIN_MAX"].contains(keyword) {
                guard grid.isEmpty, seenHeaders.insert(keyword).inserted else {
                    throw UIDataError.invalid("LUT 头信息重复或出现在采样数据之后。")
                }
            }
            switch keyword {
            case "TITLE":
                let value = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                if !value.isEmpty { title = String(value.prefix(80)) }
            case "LUT_1D_SIZE":
                throw UIDataError.invalid("当前仅支持独立的 3D LUT，不支持 1D 或混合 LUT。")
            case "LUT_3D_SIZE":
                guard tokens.count == 2, let value = Int(tokens[1]), [17, 33, 65].contains(value) else {
                    throw UIDataError.invalid("支持的 3D LUT 尺寸为 17³、33³、65³。")
                }
                size = value
                grid.reserveCapacity(value * value * value)
            case "DOMAIN_MIN", "DOMAIN_MAX":
                guard tokens.count == 4 else { throw UIDataError.invalid("LUT 输入范围格式无效。") }
                let numbers = tokens.dropFirst().compactMap { Double($0) }
                guard numbers.count == 3, numbers.allSatisfy(\.isFinite) else {
                    throw UIDataError.invalid("LUT 输入范围包含无效数值。")
                }
                let parsed = SIMD3(numbers[0], numbers[1], numbers[2])
                if keyword == "DOMAIN_MIN" { minimum = parsed } else { maximum = parsed }
            default:
                guard let dimension = size, tokens.count == 3 else {
                    throw UIDataError.invalid("LUT 缺少尺寸声明或包含不支持的行。")
                }
                let numbers = tokens.compactMap { Double($0) }
                guard numbers.count == 3, numbers.allSatisfy(\.isFinite) else {
                    throw UIDataError.invalid("LUT 采样包含无效数值。")
                }
                grid.append(SIMD3(numbers[0], numbers[1], numbers[2]))
                guard grid.count <= dimension * dimension * dimension else {
                    throw UIDataError.invalid("LUT 采样数量超过声明尺寸。")
                }
            }
        }
        guard let size, grid.count == size * size * size else {
            throw UIDataError.invalid("LUT 采样数量与声明尺寸不一致。")
        }
        guard minimum.x < maximum.x, minimum.y < maximum.y, minimum.z < maximum.z else {
            throw UIDataError.invalid("LUT 输入范围的最大值必须大于最小值。")
        }
        return ParsedCube(size: size, title: title, grid: grid, minimum: minimum, maximum: maximum,
                          vlogPhotoStyleMarker: vlogMarker)
    }

    private static func curveLooksTechnicalBase(
        grid: [SIMD3<Double>],
        size: Int,
        minimum: SIMD3<Double>,
        maximum: SIMD3<Double>
    ) -> Bool {
        func taken(_ point: SIMD3<Double>) -> SIMD3<Double> {
            sample(grid, size: size, minimum: minimum, maximum: maximum, at: point)
        }
        let gainMid = (luma(taken(SIMD3(repeating: 0.55))) - luma(taken(SIMD3(repeating: 0.30)))) / 0.25
        let gainHighlight = (luma(taken(SIMD3(repeating: 0.95))) - luma(taken(SIMD3(repeating: 0.75)))) / 0.20
        let queries = [
            SIMD3<Double>(0.55, 0.35, 0.35),
            SIMD3<Double>(0.35, 0.55, 0.35),
            SIMD3<Double>(0.35, 0.35, 0.55)
        ]
        var ratioSum = 0.0
        var validCount = 0
        for query in queries {
            let yIn = luma(query)
            let chromaIn = chromaDist(query, yIn)
            if chromaIn < 1e-6 { continue }
            let out = taken(query)
            ratioSum += chromaDist(out, luma(out)) / chromaIn
            validCount += 1
        }
        let chromaExpansion = validCount > 0 ? ratioSum / Double(validCount) : 1.0
        return gainMid > 1.45 && gainHighlight < 0.65 && chromaExpansion > 1.25
    }

    private static func luma(_ v: SIMD3<Double>) -> Double {
        0.2126 * v.x + 0.7152 * v.y + 0.0722 * v.z
    }

    private static func chromaDist(_ v: SIMD3<Double>, _ y: Double) -> Double {
        let dr = v.x - y
        let dg = v.y - y
        let db = v.z - y
        return (dr * dr + dg * dg + db * db).squareRoot()
    }

    private static func sample(
        _ grid: [SIMD3<Double>],
        size: Int,
        minimum: SIMD3<Double>,
        maximum: SIMD3<Double>,
        at point: SIMD3<Double>
    ) -> SIMD3<Double> {
        func unit(_ value: Double, _ lo: Double, _ hi: Double) -> Double {
            let t = (value - lo) / (hi - lo)
            if t < 0 { return 0 }
            if t > 1 { return 1 }
            return t
        }
        let extent = Double(size - 1)
        let pr = unit(point.x, minimum.x, maximum.x) * extent
        let pg = unit(point.y, minimum.y, maximum.y) * extent
        let pb = unit(point.z, minimum.z, maximum.z) * extent
        let i0r = min(Int(pr), size - 1)
        let i0g = min(Int(pg), size - 1)
        let i0b = min(Int(pb), size - 1)
        let i1r = min(i0r + 1, size - 1)
        let i1g = min(i0g + 1, size - 1)
        let i1b = min(i0b + 1, size - 1)
        let fr = pr - Double(i0r)
        let fg = pg - Double(i0g)
        let fb = pb - Double(i0b)
        func texel(_ r: Int, _ g: Int, _ b: Int) -> SIMD3<Double> {
            grid[(b * size + g) * size + r]
        }
        func lerp(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ t: Double) -> SIMD3<Double> {
            a + (b - a) * t
        }
        let c00 = lerp(texel(i0r, i0g, i0b), texel(i1r, i0g, i0b), fr)
        let c01 = lerp(texel(i0r, i0g, i1b), texel(i1r, i0g, i1b), fr)
        let c10 = lerp(texel(i0r, i1g, i0b), texel(i1r, i1g, i0b), fr)
        let c11 = lerp(texel(i0r, i1g, i1b), texel(i1r, i1g, i1b), fr)
        return lerp(lerp(c00, c10, fg), lerp(c01, c11, fg), fb)
    }
}
