import SwiftUI

@main
struct RedmiWatchInstallerApp: App {
    @StateObject private var model = AppModel.launch()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .tint(Theme.accent)
                .preferredColorScheme(.light)
                .onAppear { model.start() }
                .onOpenURL { url in
                    model.add([url])
                    if model.screen == .main { model.tab = .install }
                }
        }
    }
}

extension AppModel {
    static func launch() -> AppModel {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-demo") {
            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString).appendingPathComponent("RPK")
            return AppModel(demo: true, library: RPKLibrary(folder: folder))
        }
        #endif
        return AppModel()
    }
}
