import Foundation

enum RecordingOrientation: String, Codable, CaseIterable {
    case portrait, portraitUpsideDown, landscapeLeft, landscapeRight
    // Native sensor buffers remain 3840x2160. Lock these six tkhd coefficients
    // at start; later device movement changes neither pixels nor this snapshot.
    func matrix(width: Double = 3840, height: Double = 2160) -> [Double] {
        switch self {
        case .landscapeLeft: return [1,0,0,1,0,0]
        case .landscapeRight: return [-1,0,0,-1,width,height]
        case .portrait: return [0,1,-1,0,height,0]
        case .portraitUpsideDown: return [0,-1,1,0,0,width]
        }
    }
}
