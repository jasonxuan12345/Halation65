import SwiftUI

@main @MainActor
struct Halation65UIApp: App {
    @State private var languageManager = AppLanguageManager.shared
    @State private var model: CameraUIModel
    #if H65_LIVE_UI
    private let live: LiveCameraTransport?
    #endif
    init() {
        #if DEBUG
        let testing = (ProcessInfo.processInfo.arguments.contains("--ui-testing") || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil)
        let directory: URL? = testing ? FileManager.default.temporaryDirectory.appendingPathComponent("H65-tests-" + UUID().uuidString) : nil
        #else
        let directory: URL? = nil
        #endif
        #if H65_LIVE_UI
        #if DEBUG
        if testing {
            live = nil
            _model = State(initialValue: CameraUIModel(transport: MockCameraTransport(), storageDirectory: directory))
            return
        }
        #endif
        let transport = LiveCameraTransport()
        let ui = CameraUIModel(transport: transport, storageDirectory: directory)
        transport.requestShutter = { [weak ui] in ui?.triggerShutter() }
        transport.lutResolver = { [weak ui] in
            guard let ui else { return ([], FileManager.default.temporaryDirectory) }
            return (ui.allLUTs, ui.lutDirectory)
        }
        live = transport
        _model = State(initialValue: ui)
        #else
        _model = State(initialValue: CameraUIModel(transport: MockCameraTransport(), storageDirectory: directory))
        #endif
    }
    var body: some Scene {
        WindowGroup {
            Group {
                #if H65_LIVE_UI
                if let live {
                    CameraRootView(model: model, preview: AnyView(LiveMetalPreview(transport: live)))
                        .task { await live.initialize() }
                } else {
                    CameraRootView(model: model, preview: AnyView(MockViewfinderScene()))
                }
                #else
                CameraRootView(model: model, preview: AnyView(MockViewfinderScene()))
                #endif
            }
            .environment(languageManager)
            .environment(\.locale, languageManager.effectiveLocale)
        }
    }
}
