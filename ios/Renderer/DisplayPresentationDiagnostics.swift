import Foundation

struct DisplayPresentationEvent: Codable, Sendable {
    let frameSequence: UInt32
    let requestHostTime: Double
    let sourcePTS: Double
    let callbackHostTime: Double
    let presentedHostTime: Double
    let renderQueueHostTime: Double
    let deferredPresentedHostTime: Double
}

struct DisplayVisibilitySample: Codable, Sendable {
    let hostTime: Double
    let appState: Int
    let sceneState: Int
    let hasWindow: Bool
    let visibleFraction: Double
    let hidden: Bool
    let brightness: Double
    let extendedRange: Bool
    let pixelFormat: UInt
}
