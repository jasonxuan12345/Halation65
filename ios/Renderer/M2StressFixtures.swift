import Foundation

// Synthetic cube pair, not a camera/Resolve reference. Allocated only before stress.
enum M2StressFixtures {
    static let baseCube = Data(("TITLE \"VLog V-Gamut to Rec709 synthetic M2\"\nLUT_3D_SIZE 2\n" +
        "0 0 0\n1 0 0\n0 1 0\n1 1 0\n0 0 1\n1 0 1\n0 1 1\n1 1 1\n").utf8)
    static let lookCube = Data(("TITLE \"Rec709 creative synthetic M2\"\nLUT_3D_SIZE 2\n" +
        "0.01 0.02 0.03\n0.98 0.02 0.03\n0.01 0.94 0.03\n0.98 0.94 0.03\n0.01 0.02 0.90\n0.98 0.02 0.90\n0.01 0.94 0.90\n0.98 0.94 0.90\n").utf8)
}
