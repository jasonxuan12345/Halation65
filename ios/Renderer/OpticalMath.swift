import Foundation

// Q0.32 state stays integer; conversion drops eight bits so Float never rounds to 1.
struct GrainPhaseSequence {
    private var x: UInt32 = 0
    private var y: UInt32 = 0
    static func unit(_ value: UInt32) -> Float { Float(value >> 8) / 16_777_216 }
    mutating func next() -> SIMD2<Float> {
        x &+= 3_242_174_889; y &+= 2_447_445_414
        return SIMD2(Self.unit(x), Self.unit(y))
    }
}

struct FocalBreathingScale {
    private var reference: Float?
    mutating func update(focalPixels: Float?) -> Float {
        guard let focalPixels, focalPixels.isFinite, focalPixels > 0 else { return 1 }
        if reference == nil { reference = focalPixels }
        return min(1.15, max(0.85, focalPixels / reference!))
    }
    mutating func reset() { reference = nil }
}
