import SwiftUI

@main @MainActor
struct Halation65UIApp: App {
    @State private var model: CameraUIModel

    init() {
        var directory: URL?
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--ui-testing") {
            directory = FileManager.default.temporaryDirectory.appendingPathComponent("H65-tests-" + UUID().uuidString)
        }
        #endif
        _model = State(initialValue: CameraUIModel(transport: MockCameraTransport(), storageDirectory: directory))
    }

    var body: some Scene {
        WindowGroup {
            CameraRootView(model: model, preview: AnyView(MockViewfinderScene()))
        }
    }
}
