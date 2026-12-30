import SwiftUI

struct RootView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var imageManager: SystemImageManager

    var body: some View {
        ZStack {
            if !imageManager.isReady {
                SystemImageSetupView(allowDismiss: false)
            } else {
                TabView(selection: $appState.selectedTab) {
                    APKLibraryView()
                        .tabItem {
                            Label("Thư viện", systemImage: "square.grid.2x2")
                        }
                        .tag(AppState.Tab.library)

                    LogConsoleView()
                        .tabItem {
                            Label("Nhật ký", systemImage: "terminal")
                        }
                        .tag(AppState.Tab.logs)

                    SettingsView()
                        .tabItem {
                            Label("Cài đặt", systemImage: "gearshape")
                        }
                        .tag(AppState.Tab.settings)
                }
            }
        }
        .fullScreenCover(item: $appState.activeApp) { app in
            AndroidViewportView(app: app)
                .environmentObject(appState)
                .environmentObject(appState.imageManager)
                .environmentObject(appState.libraryStore)
                .environmentObject(appState.runtime)
        }
        .overlay(alignment: .top) {
            if let toast = appState.toastMessage {
                Text(toast)
                    .font(.footnote.weight(.medium))
                    .foregroundColor(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Color.accentColor, in: Capsule())
                    .shadow(color: .black.opacity(0.22), radius: 10, y: 4)
                    .padding(.top, 12)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
    }
}
