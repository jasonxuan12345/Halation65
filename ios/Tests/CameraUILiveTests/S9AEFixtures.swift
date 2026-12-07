// Shared by XCTest and the standalone production-policy tests.
enum S9AEFixtures {
    static var technicalLogBaseCube: String {
        // Steep middle (slope 2.8), compressed highlights (slope 0.3).
        // Independent channel curves also expand chroma in the middle.
        func curve(_ index: Int) -> Double {
            let x = Double(index) / 16
            if x <= 0.30 { return x / 3 }
            if x <= 0.55 { return 0.10 + (x - 0.30) * 2.8 }
            return 0.80 + (x - 0.55) * 0.3
        }
        var text = "LUT_3D_SIZE 17\n"
        for b in 0..<17 { for g in 0..<17 { for r in 0..<17 {
            text += "\(curve(r)) \(curve(g)) \(curve(b))\n"
        } } }
        return text
    }
}
