import SwiftUI

@main
struct iAPKApp: App {
    @StateObject private var appState = AppState()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(appState)
                .environmentObject(appState.imageManager)
                .environmentObject(appState.libraryStore)
                .environmentObject(appState.runtime)
                .onOpenURL { url in
                    appState.importIncomingURL(url)
                }
                .onChange(of: scenePhase) { phase in
                    if phase == .background && appState.activeApp != nil {
                        appState.runtime.syncStorage()
                    }
                }
        }
    }
}
