import SwiftUI

@main
struct DirectorApp: App {
    @State private var model: AppModel

    init() {
        #if DIRECTOR_DEMO
        // Demo/presentation mode is only compiled into Debug builds and only activated by launch argument.
        let mode: AppMode = ProcessInfo.processInfo.arguments.contains("-DirectorDemo") ? .demo : .live
        #else
        let mode = AppMode.live
        #endif
        DirectorFonts.register()
        _model = State(initialValue: AppModel(mode: mode))
    }

    var body: some Scene {
        WindowGroup {
            RootView(model: model)
                .preferredColorScheme(.dark)
                .tint(DirectorColor.amber)
        }
    }
}
