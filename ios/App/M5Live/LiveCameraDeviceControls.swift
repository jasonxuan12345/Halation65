import AVFoundation

struct LiveHardwareReadout {
    var shutter: Double
    var iso: Double
    var temperature: Double
}

// Extensions are generated into CameraSessionManager.swift (same file as its
// private session state); this value file keeps the UI/engine contract separate.
