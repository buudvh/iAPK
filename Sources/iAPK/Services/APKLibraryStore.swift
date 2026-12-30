import Foundation
import UIKit

@MainActor
final class APKLibraryStore: ObservableObject {
    @Published private(set) var apps: [InstalledAPK] = []
    @Published var lastErrorMessage: String?

    let documentsURL: URL
    let androidDataURL: URL
    let iconsURL: URL
    private let metadataURL: URL

    init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        self.documentsURL = docs
        self.androidDataURL = docs.appendingPathComponent("AndroidData", isDirectory: true)
        self.iconsURL = docs.appendingPathComponent("Icons", isDirectory: true)
        self.metadataURL = docs.appendingPathComponent("library.json")
        try? FileManager.default.createDirectory(at: androidDataURL.appendingPathComponent("data/app"), withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: iconsURL, withIntermediateDirectories: true)
        load()
    }

    func iconImage(for app: InstalledAPK) -> UIImage? {
        guard let name = app.iconFileName else { return nil }
        let url = iconsURL.appendingPathComponent(name)
        return UIImage(contentsOfFile: url.path)
    }

    func importAPK(from sourceURL: URL) async -> InstalledAPK? {
        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if accessed { sourceURL.stopAccessingSecurityScopedResource() }
        }

        let id = UUID()
        let fm = FileManager.default
        let ext = sourceURL.pathExtension.lowercased()
        let appDir = androidDataURL.appendingPathComponent("data/app/\(id.uuidString)", isDirectory: true)

        do {
            try fm.createDirectory(at: appDir, withIntermediateDirectories: true)
            let inspectHostURL: URL
            let guestPath: String

            if ext == "xapk" || ext == "apks" || ext == "apkm" {
                try ZipExtractor.extract(zipURL: sourceURL, to: appDir)
                let apks = (try? fm.contentsOfDirectory(at: appDir, includingPropertiesForKeys: nil))?
                    .filter { $0.pathExtension.lowercased() == "apk" } ?? []
                guard let primary = apks.first(where: { $0.lastPathComponent == "base.apk" }) ?? apks.first else {
                    throw NSError(
                        domain: "iAPK.Library",
                        code: 1,
                        userInfo: [NSLocalizedDescriptionKey: "Gói .\(ext) không chứa file .apk hợp lệ."]
                    )
                }
                inspectHostURL = primary
                guestPath = apks.count > 1
                    ? "/data/app/\(id.uuidString)"
                    : "/data/app/\(id.uuidString)/\(primary.lastPathComponent)"
            } else {
                let destAPK = appDir.appendingPathComponent("base.apk")
                if fm.fileExists(atPath: destAPK.path) {
                    try fm.removeItem(at: destAPK)
                }
                try fm.copyItem(at: sourceURL, to: destAPK)
                inspectHostURL = destAPK
                guestPath = "/data/app/\(id.uuidString)/base.apk"
            }

            let rawInfo = inspectHostURL.path.withCString { cPath in
                iapk_inspect_apk(cPath)
            }
            defer { iapk_free_apk_info(rawInfo) }

            let fallbackName = sourceURL.deletingPathExtension().lastPathComponent
            let pkgName = rawInfo.package_name.map { String(cString: $0) } ?? "local.\(fallbackName.lowercased())"
            let label = rawInfo.app_label.map { String(cString: $0) } ?? fallbackName
            let version = rawInfo.version_name.map { String(cString: $0) } ?? "1.0"

            var iconFileName: String?
            if rawInfo.valid, let iconPtr = rawInfo.icon_png_data, rawInfo.icon_png_len > 0 {
                let iconData = Data(bytes: iconPtr, count: rawInfo.icon_png_len)
                if UIImage(data: iconData) != nil {
                    let name = "\(id.uuidString).png"
                    try? iconData.write(to: iconsURL.appendingPathComponent(name), options: .atomic)
                    iconFileName = name
                }
            }

            let size = Self.folderSize(at: appDir)
            let entry = InstalledAPK(
                id: id,
                packageName: pkgName,
                displayName: label.isEmpty ? fallbackName : label,
                versionName: version,
                sizeBytes: size,
                guestPath: guestPath,
                iconFileName: iconFileName,
                addedAt: Date(),
                lastLaunchedAt: nil
            )

            // Replace existing entry with same packageName if user imports an update
            if let existingIdx = apps.firstIndex(where: { $0.packageName == entry.packageName }) {
                let old = apps[existingIdx]
                removeFiles(for: old, keepUserData: true)
                apps[existingIdx] = entry
            } else {
                apps.insert(entry, at: 0)
            }
            save()
            return entry
        } catch {
            try? fm.removeItem(at: appDir)
            lastErrorMessage = error.localizedDescription
            return nil
        }
    }

    func markLaunched(_ app: InstalledAPK) {
        if let idx = apps.firstIndex(where: { $0.id == app.id }) {
            apps[idx].lastLaunchedAt = Date()
            save()
        }
    }

    func clearUserData(for app: InstalledAPK) {
        let userDir = androidDataURL.appendingPathComponent("data/user/0/\(app.packageName)", isDirectory: true)
        let extDir = androidDataURL.appendingPathComponent("storage/emulated/0/Android/data/\(app.packageName)", isDirectory: true)
        try? FileManager.default.removeItem(at: userDir)
        try? FileManager.default.removeItem(at: extDir)
    }

    func uninstall(_ app: InstalledAPK) {
        removeFiles(for: app, keepUserData: false)
        apps.removeAll { $0.id == app.id }
        save()
    }

    func userDataSize(for app: InstalledAPK) -> Int64 {
        let userDir = androidDataURL.appendingPathComponent("data/user/0/\(app.packageName)", isDirectory: true)
        return Self.folderSize(at: userDir)
    }

    private func removeFiles(for app: InstalledAPK, keepUserData: Bool) {
        let fm = FileManager.default
        let appFolder = androidDataURL.appendingPathComponent("data/app/\(app.id.uuidString)", isDirectory: true)
        try? fm.removeItem(at: appFolder)
        if let iconName = app.iconFileName {
            try? fm.removeItem(at: iconsURL.appendingPathComponent(iconName))
        }
        if !keepUserData {
            clearUserData(for: app)
        }
    }

    private func load() {
        guard let data = try? Data(contentsOf: metadataURL),
              let decoded = try? JSONDecoder().decode([InstalledAPK].self, from: data) else {
            apps = []
            return
        }
        apps = decoded
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(apps) else { return }
        try? data.write(to: metadataURL, options: .atomic)
    }

    private static func folderSize(at url: URL) -> Int64 {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) else {
            return 0
        }
        var total: Int64 = 0
        for case let file as URL in enumerator {
            if let s = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                total += Int64(s)
            }
        }
        return total
    }
}
