import Foundation
import SwiftUI

@MainActor
final class AppState: ObservableObject {
    @Published var settings: AppSettings {
        didSet { saveSettings() }
    }
    @Published var logs: [LogEntry] = []
    @Published var activeApp: InstalledAPK?
    @Published var selectedTab: Tab = .library
    @Published var toastMessage: String?

    let imageManager = SystemImageManager()
    let libraryStore = APKLibraryStore()
    let runtime = AndroidRuntimeEngine()

    enum Tab: Int {
        case library = 0
        case logs = 1
        case settings = 2
    }

    private let settingsKey = "com.buudvh.iapk.settings.v1"
    private let maxLogEntries = 1500

    init() {
        if let data = UserDefaults.standard.data(forKey: settingsKey),
           let decoded = try? JSONDecoder().decode(AppSettings.self, from: data) {
            self.settings = decoded
        } else {
            self.settings = AppSettings()
        }

        runtime.onLog = { [weak self] entry in
            Task { @MainActor [weak self] in
                self?.appendLog(entry)
            }
        }
    }

    func appendLog(_ entry: LogEntry) {
        logs.append(entry)
        if logs.count > maxLogEntries {
            logs.removeFirst(logs.count - maxLogEntries)
        }
    }

    func clearLogs() {
        logs.removeAll()
    }

    func exportLogFileURL() -> URL? {
        let text = logs.map(\.formattedLine).joined(separator: "\n")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("iAPK-logcat.txt")
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            return nil
        }
    }

    func launch(_ app: InstalledAPK) {
        guard imageManager.isReady else {
            showToast("Hãy tải Android 11 System Image trước khi chạy APK.")
            return
        }
        libraryStore.markLaunched(app)
        activeApp = app
    }

    func closeActiveApp() {
        runtime.stop()
        activeApp = nil
    }

    func importIncomingURL(_ url: URL) {
        let ext = url.pathExtension.lowercased()
        if ext == "zip" && !imageManager.isReady {
            imageManager.importLocalArchive(url: url)
            showToast("Đang nhập Android 11 System Image…")
            return
        }
        Task {
            if let imported = await libraryStore.importAPK(from: url) {
                showToast("Đã nhập \(imported.displayName)")
            } else if let err = libraryStore.lastErrorMessage {
                showToast(err)
            }
        }
    }

    func showToast(_ msg: String) {
        withAnimation(.easeInOut(duration: 0.2)) {
            toastMessage = msg
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) { [weak self] in
            guard self?.toastMessage == msg else { return }
            withAnimation(.easeInOut(duration: 0.2)) {
                self?.toastMessage = nil
            }
        }
    }

    private func saveSettings() {
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: settingsKey)
        }
    }
}
