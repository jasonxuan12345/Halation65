import Foundation

struct CameraIconOption: Identifiable, Equatable, Sendable {
    let id: String
    let displayName: String
    let isBuiltInCore: Bool
    var assetName: String { "camera-\(id)" }
}

enum CameraIconColorBucket: String, CaseIterable, Sendable {
    case monochrome, coolCinema, warmVintage, vivid, neutral
}

enum CameraIconCatalog {
    static let all: [CameraIconOption] = [
        CameraIconOption(id: "lumix-standard", displayName: "Lumix", isBuiltInCore: true),
        CameraIconOption(id: "fuji-standard", displayName: "Fuji", isBuiltInCore: true),
        CameraIconOption(id: "arri-classic-709", displayName: "ARRI", isBuiltInCore: true),
        CameraIconOption(id: "hasselblad-standard", displayName: "Hasselblad", isBuiltInCore: true),
        CameraIconOption(id: "leica-classic", displayName: "Leica", isBuiltInCore: true),
        CameraIconOption(id: "olympus-om", displayName: "Olympus OM", isBuiltInCore: true),
        CameraIconOption(id: "bmpcc-6k-pro", displayName: "BMPCC 6K Pro", isBuiltInCore: false),
        CameraIconOption(id: "bolex-h16", displayName: "Bolex H16", isBuiltInCore: false),
        CameraIconOption(id: "canon-c70", displayName: "Canon C70", isBuiltInCore: false),
        CameraIconOption(id: "canon-eos-r5", displayName: "Canon EOS R5", isBuiltInCore: false),
        CameraIconOption(id: "canon-new-f1", displayName: "Canon New F-1", isBuiltInCore: false),
        CameraIconOption(id: "contax-g2", displayName: "Contax G2", isBuiltInCore: false),
        CameraIconOption(id: "contax-t2", displayName: "Contax T2", isBuiltInCore: false),
        CameraIconOption(id: "fujifilm-gw690", displayName: "Fuji GW690", isBuiltInCore: false),
        CameraIconOption(id: "fujifilm-xt5", displayName: "Fuji X-T5", isBuiltInCore: false),
        CameraIconOption(id: "hasselblad-500cm", displayName: "Hasselblad 500CM", isBuiltInCore: false),
        CameraIconOption(id: "hasselblad-xpan", displayName: "Hasselblad XPan", isBuiltInCore: false),
        CameraIconOption(id: "instax-mini90", displayName: "Instax Mini 90", isBuiltInCore: false),
        CameraIconOption(id: "kodak-funsaver", displayName: "Kodak FunSaver", isBuiltInCore: false),
        CameraIconOption(id: "leica-sl2", displayName: "Leica SL2", isBuiltInCore: false),
        CameraIconOption(id: "mamiya-rz67", displayName: "Mamiya RZ67", isBuiltInCore: false),
        CameraIconOption(id: "minolta-xd7", displayName: "Minolta XD7", isBuiltInCore: false),
        CameraIconOption(id: "nikon-f3", displayName: "Nikon F3", isBuiltInCore: false),
        CameraIconOption(id: "nikon-f5", displayName: "Nikon F5", isBuiltInCore: false),
        CameraIconOption(id: "nikon-zf", displayName: "Nikon Zf", isBuiltInCore: false),
        CameraIconOption(id: "nikonos-v", displayName: "Nikonos V", isBuiltInCore: false),
        CameraIconOption(id: "olympus-mju2", displayName: "Olympus mju-II", isBuiltInCore: false),
        CameraIconOption(id: "pentax-67", displayName: "Pentax 67", isBuiltInCore: false),
        CameraIconOption(id: "polaroid-onestep", displayName: "Polaroid OneStep", isBuiltInCore: false),
        CameraIconOption(id: "polaroid-sx70", displayName: "Polaroid SX-70", isBuiltInCore: false),
        CameraIconOption(id: "red-komodo", displayName: "RED Komodo", isBuiltInCore: false),
        CameraIconOption(id: "ricoh-gr3", displayName: "Ricoh GR III", isBuiltInCore: false),
        CameraIconOption(id: "rollei-35", displayName: "Rollei 35", isBuiltInCore: false),
        CameraIconOption(id: "rolleiflex-28f", displayName: "Rolleiflex 2.8F", isBuiltInCore: false),
        CameraIconOption(id: "sony-a7rv", displayName: "Sony A7R V", isBuiltInCore: false),
        CameraIconOption(id: "sony-fx3", displayName: "Sony FX3", isBuiltInCore: false),
    ]

    private static let keywordRules: [(keyword: String, iconID: String)] = [
        ("blackmagic", "bmpcc-6k-pro"),
        ("bmpcc", "bmpcc-6k-pro"),
        ("6k pro", "bmpcc-6k-pro"),
        ("bolex", "bolex-h16"),
        ("h16", "bolex-h16"),
        ("canon c70", "canon-c70"),
        ("eos r5", "canon-eos-r5"),
        ("canon r5", "canon-eos-r5"),
        ("new f-1", "canon-new-f1"),
        ("new f1", "canon-new-f1"),
        ("contax g2", "contax-g2"),
        ("contax t2", "contax-t2"),
        ("gw690", "fujifilm-gw690"),
        ("x-t5", "fujifilm-xt5"),
        ("xt5", "fujifilm-xt5"),
        ("500cm", "hasselblad-500cm"),
        ("xpan", "hasselblad-xpan"),
        ("instax", "instax-mini90"),
        ("mini 90", "instax-mini90"),
        ("funsaver", "kodak-funsaver"),
        ("disposable", "kodak-funsaver"),
        ("leica sl2", "leica-sl2"),
        ("sl2", "leica-sl2"),
        ("mamiya", "mamiya-rz67"),
        ("rz67", "mamiya-rz67"),
        ("minolta xd", "minolta-xd7"),
        ("xd7", "minolta-xd7"),
        ("nikon f5", "nikon-f5"),
        ("nikon f3", "nikon-f3"),
        ("nikon zf", "nikon-zf"),
        ("nikonos", "nikonos-v"),
        ("stylus epic", "olympus-mju2"),
        ("mju-ii", "olympus-mju2"),
        ("mju2", "olympus-mju2"),
        ("pentax 67", "pentax-67"),
        ("polaroid onestep", "polaroid-onestep"),
        ("onestep", "polaroid-onestep"),
        ("sx-70", "polaroid-sx70"),
        ("sx70", "polaroid-sx70"),
        ("red komodo", "red-komodo"),
        ("komodo", "red-komodo"),
        ("gr iii", "ricoh-gr3"),
        ("gr3", "ricoh-gr3"),
        ("rolleiflex", "rolleiflex-28f"),
        ("rollei 35", "rollei-35"),
        ("a7r v", "sony-a7rv"),
        ("a7rv", "sony-a7rv"),
        ("sony fx3", "sony-fx3"),
        ("fx3", "sony-fx3"),
        ("apple log", "arri-classic-709"),
        ("apple-log", "arri-classic-709"),
        ("applelog", "arri-classic-709"),
        ("logc4", "arri-classic-709"),
        ("logc3", "arri-classic-709"),
        ("logc", "arri-classic-709"),
        ("arri", "arri-classic-709"),
        ("v-log", "lumix-standard"),
        ("v_log", "lumix-standard"),
        ("panasonic", "lumix-standard"),
        ("lumix", "lumix-standard"),
        ("s-log3", "sony-a7rv"),
        ("slog3", "sony-a7rv"),
        ("s-log2", "sony-fx3"),
        ("slog2", "sony-fx3"),
        ("sony", "sony-a7rv"),
        ("f-log2", "fuji-standard"),
        ("flog2", "fuji-standard"),
        ("f-log", "fuji-standard"),
        ("flog", "fuji-standard"),
        ("fujifilm", "fuji-standard"),
        ("fuji", "fuji-standard"),
        ("hasselblad", "hasselblad-standard"),
        ("leica", "leica-classic"),
        ("olympus", "olympus-om"),
        ("canon", "canon-eos-r5"),
        ("nikon", "nikon-zf"),
        ("red", "red-komodo"),
        ("kodak", "kodak-funsaver"),
        ("polaroid", "polaroid-sx70"),
    ]

    private static let bucketPools: [CameraIconColorBucket: [String]] = [
        .monochrome: ["rollei-35", "contax-t2", "nikon-f3", "minolta-xd7", "ricoh-gr3", "leica-sl2"],
        .coolCinema: ["bmpcc-6k-pro", "sony-fx3", "red-komodo", "canon-c70", "nikon-f5", "sony-a7rv"],
        .warmVintage: ["kodak-funsaver", "polaroid-sx70", "polaroid-onestep", "bolex-h16", "mamiya-rz67", "rolleiflex-28f"],
        .vivid: ["instax-mini90", "fujifilm-xt5", "nikon-zf", "canon-eos-r5", "hasselblad-xpan", "canon-new-f1"],
        .neutral: ["contax-g2", "hasselblad-500cm", "fujifilm-gw690", "olympus-mju2", "nikonos-v", "pentax-67"],
    ]

    static func isValid(id: String) -> Bool {
        all.contains { $0.id == id }
    }

    static func assetName(for id: String) -> String {
        "camera-\(id)"
    }

    static func matchByKeywords(fileName: String, title: String?) -> String? {
        let haystack = normalizeTokens([fileName, title ?? ""].joined(separator: " ").lowercased())
        let rules = keywordRules.sorted {
            normalizeTokens($0.keyword).count > normalizeTokens($1.keyword).count
        }
        for rule in rules {
            let keyword = normalizeTokens(rule.keyword)
            if containsBoundedKeyword(haystack, keyword: keyword) {
                return rule.iconID
            }
        }
        return nil
    }

    static func classifyColorBucket(cube: CubeLUTImporter.ParsedCube) -> CameraIconColorBucket {
        let mid = cube.sample(SIMD3(repeating: 0.423))
        let high = cube.sample(SIMD3(repeating: 0.62))
        let chromaMid = chroma(of: mid)
        let chromaOffsets = [
            cube.sample(SIMD3(0.423, 0.39, 0.36)),
            cube.sample(SIMD3(0.39, 0.423, 0.36)),
            cube.sample(SIMD3(0.36, 0.39, 0.423)),
        ]
        let chromaMean = chromaOffsets.map(chroma(of:)).reduce(0, +) / Double(chromaOffsets.count)
        let warmBias = (mid.x - mid.z) + (high.x - high.z) * 0.35
        let coolBias = (mid.z - mid.x) + (high.z - high.x) * 0.35

        if chromaMid < 0.002, chromaMean < 0.0025 {
            return .monochrome
        }
        if warmBias > 0.05 {
            return .warmVintage
        }
        if coolBias > 0.04 {
            return .coolCinema
        }
        if chromaMean > 0.012 || chromaMid > 0.015 {
            return .vivid
        }
        return .neutral
    }

    static func selectIconID(
        fileName: String,
        title: String?,
        cube: CubeLUTImporter.ParsedCube?,
        existingCounts: [String: Int]
    ) -> String {
        if let matched = matchByKeywords(fileName: fileName, title: title) {
            return matched
        }
        let bucket = cube.map(classifyColorBucket(cube:)) ?? .neutral
        let pool = bucketPools[bucket] ?? bucketPools[.neutral]!
        return pickLeastUsed(from: pool, fileName: fileName, existingCounts: existingCounts)
    }

    static func suggestIconID(for entry: LUTEntry, lutDirectory: URL, existingEntries: [LUTEntry]) -> String {
        var counts: [String: Int] = [:]
        for other in existingEntries where other.id != entry.id {
            if let iconID = other.cameraIconID {
                counts[iconID, default: 0] += 1
            }
        }
        let cube = loadCube(for: entry, lutDirectory: lutDirectory)
        let fileName = entry.fileName ?? entry.name
        return selectIconID(fileName: fileName, title: entry.name, cube: cube, existingCounts: counts)
    }

    private static func loadCube(for entry: LUTEntry, lutDirectory: URL) -> CubeLUTImporter.ParsedCube? {
        guard let fileName = entry.fileName else { return nil }
        let fileURL = lutDirectory.appendingPathComponent(fileName)
        guard let data = try? Data(contentsOf: fileURL),
              let text = String(data: data, encoding: .utf8) else { return nil }
        return try? CubeLUTImporter.parseCube(text)
    }

    private static func pickLeastUsed(from pool: [String], fileName: String, existingCounts: [String: Int]) -> String {
        let minCount = pool.map { existingCounts[$0, default: 0] }.min() ?? 0
        let tied = pool.filter { existingCounts[$0, default: 0] == minCount }.sorted()
        guard tied.count > 1 else { return tied[0] }
        let index = Int(fnv1a(fileName.lowercased()) % UInt32(tied.count))
        return tied[index]
    }

    static func fnv1a(_ text: String) -> UInt32 {
        var hash: UInt32 = 2_166_136_261
        for byte in text.utf8 {
            hash ^= UInt32(byte)
            hash = hash &* 1_677_7619
        }
        return hash
    }

    private static func luma(_ rgb: SIMD3<Double>) -> Double {
        0.2126 * rgb.x + 0.7152 * rgb.y + 0.0722 * rgb.z
    }

    private static func chroma(of rgb: SIMD3<Double>) -> Double {
        let y = luma(rgb)
        return (rgb.x - y) * (rgb.x - y) + (rgb.y - y) * (rgb.y - y) + (rgb.z - y) * (rgb.z - y)
    }

    private static func containsBoundedKeyword(_ text: String, keyword: String) -> Bool {
        guard !keyword.isEmpty else { return false }
        var searchStart = text.startIndex
        while searchStart < text.endIndex {
            guard let range = text.range(of: keyword, range: searchStart..<text.endIndex) else { return false }
            let beforeOK = range.lowerBound == text.startIndex
                || isSeparator(text[text.index(before: range.lowerBound)])
            let afterOK = range.upperBound == text.endIndex || isSeparator(text[range.upperBound])
            if beforeOK, afterOK { return true }
            searchStart = range.upperBound
        }
        return false
    }

    private static func isSeparator(_ character: Character) -> Bool {
        character == "_" || character == "-" || character == " " || character == "."
    }

    private static func normalizeTokens(_ text: String) -> String {
        text
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: ".", with: " ")
            .replacingOccurrences(of: "/", with: " ")
    }
}