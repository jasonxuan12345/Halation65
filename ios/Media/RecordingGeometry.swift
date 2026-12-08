import Foundation

enum RecordingOrientation: String, Codable, CaseIterable {
    case portrait, portraitUpsideDown, landscapeLeft, landscapeRight
    // Lock these six tkhd coefficients at start using the encoded buffer size.
    // Later device movement changes neither pixels nor this snapshot.
    func matrix(width: Double = 3840, height: Double = 2160, mirrored: Bool = false) -> [Double] {
        if mirrored {
            switch self {
            case .landscapeLeft: return [-1, 0, 0, 1, width, 0]
            case .landscapeRight: return [1, 0, 0, -1, 0, height]
            case .portrait: return [0, 1, 1, 0, 0, 0]
            case .portraitUpsideDown: return [0, -1, -1, 0, height, width]
            }
        }
        switch self {
        case .landscapeLeft: return [1,0,0,1,0,0]
        case .landscapeRight: return [-1,0,0,-1,width,height]
        case .portrait: return [0,1,-1,0,height,0]
        case .portraitUpsideDown: return [0,-1,1,0,0,width]
        }
    }
}
