import Foundation

struct M4QuickCheck: Codable {
    let name: String
    let status: String
    let detail: String
    static func measured(_ name: String, _ ok: Bool, _ detail: String) -> Self {
        Self(name: name, status: ok ? "PASS" : "FAIL", detail: detail)
    }
}

enum M4QuickCSVReview {
    // RFC4180 quoted fields, including embedded newlines in user scene labels.
    static func parse(_ csv: String) throws -> [[String: String]] {
        var rows: [[String]] = [], row: [String] = [], field = "", quoted = false
        let chars = Array(csv)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == "\"" {
                if quoted && i + 1 < chars.count && chars[i+1] == "\"" { field.append("\""); i += 1 }
                else { quoted.toggle() }
            } else if c == "," && !quoted { row.append(field); field = "" }
            else if (c == "\n" || c == "\r\n" || c == "\r") && !quoted {
                row.append(field); field = ""
                if row.contains(where: { !$0.isEmpty }) { rows.append(row) }; row = []
            } else { field.append(c) }
            i += 1
        }
        guard !quoted else { throw failure("CSV引号不完整") }
        if !field.isEmpty || !row.isEmpty { row.append(field); rows.append(row) }
        guard let header = rows.first, Set(header).count == header.count,
              ["event", "pts", "iso", "shutter", "focalScale", "recording"].allSatisfy(header.contains) else { throw failure("CSV缺少必要字段") }
        return try rows.dropFirst().map { values in
            guard values.count == header.count else { throw failure("CSV列数不匹配") }
            return Dictionary(uniqueKeysWithValues: zip(header, values))
        }
    }
    static func review(_ csv: String) throws -> [M4QuickCheck] {
        let samples = try parse(csv).filter { $0["event"] == "sample" }
        guard !samples.isEmpty else { throw failure("没有实际相机采样") }
        func number(_ row: [String: String], _ key: String) -> Double? {
            guard let value = Double(row[key] ?? ""), value.isFinite else { return nil }; return value
        }
        var result: [M4QuickCheck] = []
        let timing = samples.allSatisfy { row in
            guard let iso = number(row, "iso"), let shutter = number(row, "shutter"), let pts = number(row, "pts") else { return false }
            return iso > 0 && shutter > 0 && pts >= 0
        }
        result.append(.measured("真实曝光采样", timing, "\(samples.count)条4Hz硬件采样；不等同逐帧分析"))
        let wb = samples.allSatisfy { row in
            guard let maximum = number(row, "maxWhiteBalanceGain") else { return false }
            return ["wbR", "wbG", "wbB"].allSatisfy { key in
                guard let value = number(row, key) else { return false }; return value >= 1 && value <= maximum + 1e-5
            }
        }
        result.append(.measured("白平衡合法范围", wb, "清洗后的RGB增益均为有限数且位于设备范围"))
        let scale = samples.allSatisfy { row in
            guard let value = number(row, "focalScale") else { return false }
            return value >= 0.92 - 1e-5 && value <= 1.10 + 1e-5 && (row["autofocusSupported"] != "false" || abs(value - 1) < 1e-6)
        }
        result.append(.measured("镜头倍率与定焦短路", scale, "AF倍率范围0.92–1.10；遇到定焦镜头时必须为1"))
        result.append(.measured("防抖实际回读", samples.allSatisfy { $0["activeStabilizationMode"] == "1" }, "检查activeVideoStabilizationMode为standard"))
        result.append(.measured("CSV零溢出", samples.allSatisfy { $0["ringDroppedRows"] == "0" }, "环形缓冲丢行计数"))
        let metered = samples.filter { !($0["stepEV"] ?? "").isEmpty }
        result.append(.measured("AE步进保护", !metered.isEmpty && metered.allSatisfy { row in
            guard let value = number(row, "stepEV") else { return false }; return abs(value) <= 0.250001
        }, "只检查实际记录的步进；自然场景收敛仍需曲线复核"))
        let colorRows = samples.filter { !($0["d_eff"] ?? "").isEmpty }
        result.append(.measured("暖光门控范围", !colorRows.isEmpty && colorRows.allSatisfy { row in
            guard let value = number(row, "d_eff") else { return false }; return value >= 0 && value <= 0.300001
        }, "实际发布的d_eff位于0–0.30；自动切换ND设置不是物理ND测量"))
        let recording = samples.filter { $0["recording"] == "true" }
        let settled: [[String: String]]
        if let start = recording.first.flatMap({ number($0, "hostUptime") }) {
            settled = recording.filter { (number($0, "hostUptime") ?? start) - start >= 1 }
        } else { settled = [] }
        if settled.count >= 4 {
            func range(_ key: String, ev: Bool) -> Double {
                let values = settled.compactMap { number($0, key) }
                guard values.count == settled.count, let low = values.min(), let high = values.max(), low > 0 else { return .infinity }
                return ev ? log2(high / low) : (high - low) / low
            }
            let iso = range("iso", ev: true), shutter = range("shutter", ev: true)
            let gains = ["wbR", "wbG", "wbB"].map { range($0, ev: false) }.max() ?? .infinity
            let damp = Set(settled.compactMap { $0["d_eff"] }).count
            result.append(.measured("录中锁参采样", iso <= 0.03 && shutter <= 0.03 && gains <= 0.01 && damp == 1,
                "剔除首秒后的4Hz采样：ISO变化\(iso)EV，快门变化\(shutter)EV，WB相对变化\(gains)；不代替逐帧零漂移结论"))
        } else { result.append(M4QuickCheck(name: "录中锁参采样", status: "NOT_MEASURED", detail: "有效录制采样不足")) }
        return result
    }
    static func failure(_ message: String) -> NSError { NSError(domain: "M4.OneClick", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
}

enum M4QuickFiles {
    private static let queue = DispatchQueue(label: "com.halation65.m4.results", qos: .utility)
    static func write(_ data: Data, to url: URL) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            queue.async {
                do { try data.write(to: url, options: .atomic); c.resume() }
                catch { c.resume(throwing: error) }
            }
        }
    }
    static func reviewCSV(at url: URL) async throws -> [M4QuickCheck] {
        try await withCheckedThrowingContinuation { c in
            queue.async {
                do {
                    let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                    guard size > 0 && size < 4 * 1024 * 1024 else { throw M4QuickCSVReview.failure("本轮CSV大小异常") }
                    c.resume(returning: try M4QuickCSVReview.review(String(contentsOf: url, encoding: .utf8)))
                } catch { c.resume(throwing: error) }
            }
        }
    }
    static func archive(directory: URL, to target: URL, moveSnapshot: Bool = false) async throws -> URL {
        try await withCheckedThrowingContinuation { c in
            queue.async {
                var coordinationError: NSError?
                var copyError: Error?
                var copied = false
                NSFileCoordinator().coordinate(readingItemAt: directory, options: .forUploading, error: &coordinationError) { snapshot in
                    do {
                        if moveSnapshot { try FileManager.default.moveItem(at: snapshot, to: target) }
                        else { try FileManager.default.copyItem(at: snapshot, to: target) }
                        copied = true
                    }
                    catch { copyError = error }
                }
                if let error = coordinationError { c.resume(throwing: error) }
                else if let error = copyError { c.resume(throwing: error) }
                else if copied { c.resume(returning: target) }
                else { c.resume(throwing: M4QuickCSVReview.failure("系统未生成结果包；原始资料仍在本机")) }
            }
        }
    }
}
