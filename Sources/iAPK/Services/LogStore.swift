import Foundation

/// Persistent, thread-safe log file.
///
/// Logcat used to live only in memory and arrive via the main queue, so a
/// native crash (SIGSEGV/SIGABRT in the Rust core) killed the process and
/// took every log line with it — relaunching showed an empty console.
/// Now each entry is written to disk synchronously on the emitting thread,
/// a session marker detects an unclean previous exit, and a signal handler
/// leaves a final line in the file before the process dies.
final class LogStore {
    let fileURL: URL
    private let markerURL: URL
    private let lock = NSLock()
    private var handle: FileHandle?

    /// True when the previous session ended without a clean stop
    /// (native crash, jetsam kill, force-quit while an APK was running).
    let previousSessionCrashed: Bool

    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = support.appendingPathComponent("iAPK/Logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.fileURL = dir.appendingPathComponent("logcat.txt")
        self.markerURL = dir.appendingPathComponent("session-running.marker")
        self.previousSessionCrashed = FileManager.default.fileExists(atPath: markerURL.path)
        if !FileManager.default.fileExists(atPath: fileURL.path) {
            FileManager.default.createFile(atPath: fileURL.path, contents: nil)
        }
        self.handle = try? FileHandle(forWritingTo: fileURL)
        _ = try? handle?.seekToEnd()
        installCrashSignalHandler()
    }

    /// Synchronous append; safe to call from the VM thread.
    func append(_ entry: LogEntry) {
        let line = entry.formattedLine + "\n"
        lock.lock()
        defer { lock.unlock() }
        if let data = line.data(using: .utf8) {
            try? handle?.write(contentsOf: data)
        }
    }

    /// Last lines of the file, for showing the previous session after a crash.
    func tailLines(maxLines: Int = 400) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        guard let text = try? String(contentsOf: fileURL, encoding: .utf8) else { return [] }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        return Array(lines.suffix(maxLines))
    }

    /// Trim the file when it grows past ~4 MB, keeping the newest half.
    func rotateIfNeeded() {
        lock.lock()
        defer { lock.unlock() }
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
              let size = attrs[.size] as? Int64, size > 4 * 1024 * 1024,
              let text = try? String(contentsOf: fileURL, encoding: .utf8) else { return }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true)
        let kept = lines.suffix(2000).joined(separator: "\n") + "\n"
        try? handle?.close()
        try? kept.write(to: fileURL, atomically: true, encoding: .utf8)
        handle = try? FileHandle(forWritingTo: fileURL)
        _ = try? handle?.seekToEnd()
    }

    func clear() {
        lock.lock()
        defer { lock.unlock() }
        try? handle?.truncate(atOffset: 0)
        _ = try? handle?.seek(toOffset: 0)
    }

    // MARK: - Session marker

    func markSessionRunning(_ label: String) {
        try? label.write(to: markerURL, atomically: true, encoding: .utf8)
    }

    func markSessionClean() {
        try? FileManager.default.removeItem(at: markerURL)
    }

    // MARK: - Signal handler

    private func installCrashSignalHandler() {
        let fd = open(fileURL.path, O_WRONLY | O_APPEND)
        guard fd >= 0 else { return }
        iapkCrashLogFD = fd
        for sig in [SIGSEGV, SIGABRT, SIGBUS, SIGILL, SIGFPE] {
            signal(sig) { received in
                // Async-signal-safe only: prebuilt literals + write(2).
                switch received {
                case SIGSEGV: "FATAL/iAPK: native crash SIGSEGV — process died here\n".withCString { _ = write(iapkCrashLogFD, $0, strlen($0)) }
                case SIGABRT: "FATAL/iAPK: native crash SIGABRT — process died here\n".withCString { _ = write(iapkCrashLogFD, $0, strlen($0)) }
                case SIGBUS: "FATAL/iAPK: native crash SIGBUS — process died here\n".withCString { _ = write(iapkCrashLogFD, $0, strlen($0)) }
                case SIGILL: "FATAL/iAPK: native crash SIGILL — process died here\n".withCString { _ = write(iapkCrashLogFD, $0, strlen($0)) }
                default: "FATAL/iAPK: native crash (signal) — process died here\n".withCString { _ = write(iapkCrashLogFD, $0, strlen($0)) }
                }
                signal(received, SIG_DFL)
                raise(received)
            }
        }
    }
}

/// File descriptor used only by the async-signal-safe crash handler.
private var iapkCrashLogFD: Int32 = -1
