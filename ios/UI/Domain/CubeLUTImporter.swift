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
            "cst", "conversion", "rec709", "rec.709", "rec_709", "base", "还原"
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
        let parsed = try validate(text)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let id = UUID().uuidString
        let fileName = id + ".cube"
        try data.write(to: directory.appendingPathComponent(fileName), options: .atomic)
        let fileStem = url.deletingPathExtension().lastPathComponent
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = String((fileStem.isEmpty ? (parsed.title ?? "未命名 LUT") : fileStem).prefix(80))
        let resolvedSlot = slot ?? suggestedSlot(fileName: fileStem, title: parsed.title)
        return LUTEntry(id: id, name: displayName, slot: resolvedSlot, fileName: fileName, cubeSize: parsed.size)
    }

    static func validate(_ text: String) throws -> (size: Int, title: String?) {
        var size: Int?
        var title: String?
        var samples = 0
        var minimum = [0.0, 0.0, 0.0]
        var maximum = [1.0, 1.0, 1.0]
        var seenHeaders = Set<String>()
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)[0]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            let tokens = line.split(whereSeparator: \.isWhitespace)
            guard let first = tokens.first else { continue }
            let keyword = String(first)
            if ["TITLE", "LUT_3D_SIZE", "DOMAIN_MIN", "DOMAIN_MAX"].contains(keyword) {
                guard samples == 0, seenHeaders.insert(keyword).inserted else {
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
            case "DOMAIN_MIN", "DOMAIN_MAX":
                guard tokens.count == 4 else { throw UIDataError.invalid("LUT 输入范围格式无效。") }
                let numbers = tokens.dropFirst().compactMap { Double($0) }
                guard numbers.count == 3, numbers.allSatisfy(\.isFinite) else {
                    throw UIDataError.invalid("LUT 输入范围包含无效数值。")
                }
                if keyword == "DOMAIN_MIN" { minimum = numbers } else { maximum = numbers }
            default:
                guard let dimension = size, tokens.count == 3 else {
                    throw UIDataError.invalid("LUT 缺少尺寸声明或包含不支持的行。")
                }
                let numbers = tokens.compactMap { Double($0) }
                guard numbers.count == 3, numbers.allSatisfy(\.isFinite) else {
                    throw UIDataError.invalid("LUT 采样包含无效数值。")
                }
                samples += 1
                guard samples <= dimension * dimension * dimension else {
                    throw UIDataError.invalid("LUT 采样数量超过声明尺寸。")
                }
            }
        }
        guard let size, samples == size * size * size else {
            throw UIDataError.invalid("LUT 采样数量与声明尺寸不一致。")
        }
        guard zip(minimum, maximum).allSatisfy({ $0 < $1 }) else {
            throw UIDataError.invalid("LUT 输入范围的最大值必须大于最小值。")
        }
        return (size, title)
    }
}
