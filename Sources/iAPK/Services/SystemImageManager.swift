import CryptoKit
import Foundation

@MainActor
final class SystemImageManager: NSObject, ObservableObject {
    enum Phase: Equatable {
        case notInstalled
        case downloading(progress: Double, receivedBytes: Int64, totalBytes: Int64)
        case verifying
        case extracting(progress: Double)
        case ready(sizeBytes: Int64)
        case failed(String)
    }

    @Published private(set) var phase: Phase = .notInstalled

    private var downloadTask: URLSessionDownloadTask?
    private var session: URLSession?
    private var activeSHA256URLString: String = ""
    private var activeExpectedSHA256: String = ""

    let imageDirectoryURL: URL

    override init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        self.imageDirectoryURL = appSupport.appendingPathComponent("Android11Image", isDirectory: true)
        super.init()
        refreshStatus()
    }

    var isReady: Bool {
        if case .ready = phase { return true }
        return false
    }

    func refreshStatus() {
        if Self.isValidImageDirectory(imageDirectoryURL) {
            let size = Self.directorySize(at: imageDirectoryURL)
            phase = .ready(sizeBytes: size)
        } else {
            phase = .notInstalled
        }
    }

    nonisolated static func isValidImageDirectory(_ dir: URL) -> Bool {
        let fm = FileManager.default
        let fw = dir.appendingPathComponent("system/framework")
        let td = fw.appendingPathComponent("tinydroid.dex").path
        let cls = fw.appendingPathComponent("classes.dex").path
        return fm.fileExists(atPath: td) && fm.fileExists(atPath: cls)
    }

    func startDownload(from entry: AppDataManifest.SystemImage) {
        guard let url = URL(string: entry.url.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            phase = .failed("URL tải System Image trong data-urls.json không hợp lệ.")
            return
        }
        cancelDownload()
        activeSHA256URLString = entry.sha256URL
        activeExpectedSHA256 = entry.sha256
        phase = .downloading(progress: 0, receivedBytes: 0, totalBytes: entry.sizeBytes)

        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = true
        let sess = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        self.session = sess
        let task = sess.downloadTask(with: url)
        self.downloadTask = task
        task.resume()
    }

    func cancelDownload() {
        downloadTask?.cancel()
        downloadTask = nil
        session?.invalidateAndCancel()
        session = nil
        if case .downloading = phase {
            refreshStatus()
        }
    }

    func importLocalArchive(url: URL) {
        let accessed = url.startAccessingSecurityScopedResource()
        phase = .extracting(progress: 0)
        Task.detached(priority: .userInitiated) { [imageDirectoryURL] in
            defer {
                if accessed { url.stopAccessingSecurityScopedResource() }
            }
            do {
                try Self.installZipArchive(at: url, into: imageDirectoryURL, expectedSHA256: nil) { p in
                    Task { @MainActor [weak self] in
                        self?.phase = .extracting(progress: p)
                    }
                }
                let size = Self.directorySize(at: imageDirectoryURL)
                await MainActor.run { [weak self] in
                    self?.phase = .ready(sizeBytes: size)
                }
            } catch {
                await MainActor.run { [weak self] in
                    self?.phase = .failed(error.localizedDescription)
                }
            }
        }
    }

    func removeImage() {
        cancelDownload()
        try? FileManager.default.removeItem(at: imageDirectoryURL)
        refreshStatus()
    }

    private nonisolated static func installZipArchive(
        at zipURL: URL,
        into targetDir: URL,
        expectedSHA256: String?,
        onProgress: @escaping (Double) -> Void
    ) throws {
        if let expected = expectedSHA256?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           expected.count == 64 {
            let actual = try computeSHA256(of: zipURL)
            guard actual == expected else {
                throw NSError(
                    domain: "iAPK.SystemImage",
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "Mã SHA-256 không khớp. File tải về có thể bị hỏng."]
                )
            }
        }

        let fm = FileManager.default
        let stagingDir = targetDir.deletingLastPathComponent()
            .appendingPathComponent("Android11Image.staging-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: stagingDir) }

        try ZipExtractor.extract(zipURL: zipURL, to: stagingDir, onProgress: onProgress)

        // Support archives that wrap contents inside a single top-level folder (e.g. "image/system/...")
        let resolvedRoot: URL
        if isValidImageDirectory(stagingDir) {
            resolvedRoot = stagingDir
        } else if let nested = try? fm.contentsOfDirectory(at: stagingDir, includingPropertiesForKeys: nil)
            .first(where: { isValidImageDirectory($0) }) {
            resolvedRoot = nested
        } else {
            throw NSError(
                domain: "iAPK.SystemImage",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "File ZIP không chứa gói Android 11 hợp lệ (thiếu system/framework/tinydroid.dex)."]
            )
        }

        if fm.fileExists(atPath: targetDir.path) {
            try fm.removeItem(at: targetDir)
        }
        try fm.createDirectory(at: targetDir.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.moveItem(at: resolvedRoot, to: targetDir)
    }

    private nonisolated static func computeSHA256(of fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 512 * 1024) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Prefer the checksum published next to the archive; fall back to the
    /// SHA-256 pinned in data-urls.json so verification never silently skips.
    private nonisolated static func fetchSHA256(from shaURLString: String, pinned: String) async -> String {
        if let shaURL = URL(string: shaURLString),
           let (data, resp) = try? await URLSession.shared.data(from: shaURL),
           let http = resp as? HTTPURLResponse, http.statusCode == 200,
           let text = String(data: data, encoding: .utf8),
           let fetched = text.split(whereSeparator: { $0.isWhitespace }).first.map(String.init),
           fetched.count == 64 {
            return fetched
        }
        return pinned
    }

    private nonisolated static func directorySize(at url: URL) -> Int64 {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey]),
               let size = values.fileSize {
                total += Int64(size)
            }
        }
        return total
    }
}

extension SystemImageManager: URLSessionDownloadDelegate {
    nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        // Fallback only until the server reports a content length (~41 MB archive).
        let expected = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : 41 * 1024 * 1024
        let pct = min(1.0, max(0.0, Double(totalBytesWritten) / Double(expected)))
        Task { @MainActor [weak self] in
            self?.phase = .downloading(progress: pct, receivedBytes: totalBytesWritten, totalBytes: expected)
        }
    }

    nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        let fm = FileManager.default
        let tempCopy = fm.temporaryDirectory.appendingPathComponent("iapk-sysimg-\(UUID().uuidString).zip")
        do {
            if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                throw NSError(
                    domain: "iAPK.SystemImage",
                    code: http.statusCode,
                    userInfo: [NSLocalizedDescriptionKey: "Máy chủ trả mã lỗi HTTP \(http.statusCode). Hãy chạy workflow Build System Image trước hoặc nhập file .zip thủ công."]
                )
            }
            try fm.moveItem(at: location, to: tempCopy)
        } catch {
            Task { @MainActor [weak self] in
                self?.phase = .failed(error.localizedDescription)
            }
            return
        }

        Task { @MainActor [weak self] in
            guard let self else { return }
            self.phase = .verifying
            let shaURLString = self.activeSHA256URLString
            let pinnedSHA = self.activeExpectedSHA256
            let target = self.imageDirectoryURL

            Task.detached(priority: .userInitiated) {
                defer { try? FileManager.default.removeItem(at: tempCopy) }
                let expectedSHA = await Self.fetchSHA256(from: shaURLString, pinned: pinnedSHA)
                do {
                    try Self.installZipArchive(at: tempCopy, into: target, expectedSHA256: expectedSHA) { p in
                        Task { @MainActor [weak self] in
                            self?.phase = .extracting(progress: p)
                        }
                    }
                    let size = Self.directorySize(at: target)
                    await MainActor.run { [weak self] in
                        self?.phase = .ready(sizeBytes: size)
                    }
                } catch {
                    await MainActor.run { [weak self] in
                        self?.phase = .failed(error.localizedDescription)
                    }
                }
            }
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        if (error as NSError).code == NSURLErrorCancelled { return }
        Task { @MainActor [weak self] in
            self?.phase = .failed(error.localizedDescription)
        }
    }
}
