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

    let logStore = LogStore()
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
        // 50 MB was the old default and starves real apps (home screen alone
        // sits at ~160 MB); lift saved settings still on it to 256 MB.
        if settings.ramBudget == .mb50 {
            settings.ramBudget = .mb256
        }

        // Show the previous session's log first — after a native crash this
        // is the only place the last lines survive.
        let crashed = logStore.previousSessionCrashed
        for line in logStore.tailLines() {
            logs.append(LogEntry(timestamp: Date(), priority: Self.priority(ofRawLine: line), tag: "log", message: line))
        }
        if crashed {
            selectedTab = .logs
        }
        logStore.rotateIfNeeded()
        logStore.markSessionClean()
        appendLog(LogEntry(
            timestamp: Date(),
            priority: crashed ? 7 : 4,
            tag: "iAPK",
            message: crashed
                ? "=== Mở lại sau khi phiên trước bị crash/kết thúc bất thường — log phía trên là của phiên đó ==="
                : "=== iAPK khởi động ==="
        ))

        runtime.onLog = { [weak self] entry in
            // Persist synchronously on the emitting (VM) thread first, so a
            // native crash right after this line cannot lose it.
            self?.logStore.append(entry)
            Task { @MainActor [weak self] in
                self?.appendLog(entry, persist: false)
            }
        }
        runtime.onSessionEnded = { [weak self] in
            self?.logStore.markSessionClean()
        }
    }

    private static func priority(ofRawLine line: String) -> Int32 {
        if line.contains("FATAL/") { return 7 }
        if line.contains(" E/") { return 6 }
        if line.contains(" W/") { return 5 }
        if line.contains(" D/") { return 3 }
        return 4
    }

    func appendLog(_ entry: LogEntry, persist: Bool = true) {
        if persist {
            logStore.append(entry)
        }
        logs.append(entry)
        if logs.count > maxLogEntries {
            logs.removeFirst(logs.count - maxLogEntries)
        }
    }

    func clearLogs() {
        logs.removeAll()
        logStore.clear()
    }

    func exportLogFileURL() -> URL? {
        // The persistent file already holds every session, crash included.
        logStore.fileURL
    }

    func launch(_ app: InstalledAPK) {
        guard imageManager.isReady else {
            showToast("Hãy tải Android 11 System Image trước khi chạy APK.")
            return
        }
        libraryStore.markLaunched(app)
        logStore.markSessionRunning("\(app.displayName) (\(app.packageName))")
        appendLog(LogEntry(timestamp: Date(), priority: 4, tag: "iAPK",
                           message: "Chạy APK: \(app.displayName) (\(app.packageName)) guestPath=\(app.guestPath)"))
        activeApp = app
    }

    func closeActiveApp() {
        runtime.stop()
        logStore.markSessionClean()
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
