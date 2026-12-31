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

    /// Guest shared storage (/sdcard/Download). APKs cannot see iOS folders
    /// outside the sandbox, so files/folders picked in iAPK are copied here
    /// and become visible to every guest app under Download.
    var sharedDownloadURL: URL {
        androidDataURL.appendingPathComponent("storage/emulated/0/Download", isDirectory: true)
    }

    @discardableResult
    func importSharedFiles(from urls: [URL]) -> Int {
        let fm = FileManager.default
        let dest = sharedDownloadURL
        try? fm.createDirectory(at: dest, withIntermediateDirectories: true)
        var copied = 0
        for url in urls {
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            var target = dest.appendingPathComponent(url.lastPathComponent)
            if fm.fileExists(atPath: target.path) {
                let base = url.deletingPathExtension().lastPathComponent
                let ext = url.pathExtension
                var i = 2
                repeat {
                    target = dest.appendingPathComponent(ext.isEmpty ? "\(base) (\(i))" : "\(base) (\(i)).\(ext)")
                    i += 1
                } while fm.fileExists(atPath: target.path)
            }
            if (try? fm.copyItem(at: url, to: target)) != nil { copied += 1 }
        }
        return copied
    }


    /// Adaptive icons ship a transparent foreground over a background
    /// color; composite them so the library shows the real icon.
    static func compositedIcon(_ data: Data, bgARGB: UInt32) -> Data {
        guard bgARGB != 0, let fg = UIImage(data: data) else { return data }
        let a = CGFloat((bgARGB >> 24) & 0xff) / 255
        let bg = UIColor(
            red: CGFloat((bgARGB >> 16) & 0xff) / 255,
            green: CGFloat((bgARGB >> 8) & 0xff) / 255,
            blue: CGFloat(bgARGB & 0xff) / 255,
            alpha: a == 0 ? 1 : a)
        let size = fg.size
        let renderer = UIGraphicsImageRenderer(size: size)
        let img = renderer.image { ctx in
            bg.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            // foreground is designed for the centre 72/108 of the canvas
            let inset = size.width * 18 / 108
            fg.draw(in: CGRect(x: -inset, y: -inset,
                               width: size.width + inset * 2,
                               height: size.height + inset * 2))
        }
        return img.pngData() ?? data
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
                // Flatten: some bundles nest the APKs in a subfolder, and the
                // core only looks at /data/app/<id>/*.apk with base.apk first.
                let nested = (fm.enumerator(at: appDir, includingPropertiesForKeys: nil)?
                    .compactMap { $0 as? URL } ?? [])
                    .filter { $0.pathExtension.lowercased() == "apk" }
                for apk in nested where apk.deletingLastPathComponent() != appDir {
                    let dest = appDir.appendingPathComponent(apk.lastPathComponent)
                    if !fm.fileExists(atPath: dest.path) {
                        try? fm.moveItem(at: apk, to: dest)
                    }
                }
                let apks = (try? fm.contentsOfDirectory(at: appDir, includingPropertiesForKeys: [.fileSizeKey]))?
                    .filter { $0.pathExtension.lowercased() == "apk" } ?? []
                guard !apks.isEmpty else {
                    throw NSError(
                        domain: "iAPK.Library",
                        code: 1,
                        userInfo: [NSLocalizedDescriptionKey: "Gói .\(ext) không chứa file .apk hợp lệ."]
                    )
                }
                // APKPure XAPKs name the main APK after the package
                // (com.thien.novelreader.apk), not base.apk — the core then
                // reports "<id> is no longer in the storage folder". Rename
                // the main APK (largest non-config/split) to base.apk.
                let baseAPK = appDir.appendingPathComponent("base.apk")
                if !fm.fileExists(atPath: baseAPK.path) {
                    let mains = apks.filter {
                        let name = $0.lastPathComponent.lowercased()
                        return !name.hasPrefix("config.") && !name.hasPrefix("split_")
                    }
                    let primary = (mains.isEmpty ? apks : mains).max {
                        Self.fileSize(at: $0) < Self.fileSize(at: $1)
                    }
                    if let primary {
                        try fm.moveItem(at: primary, to: baseAPK)
                    }
                }
                inspectHostURL = baseAPK
                guestPath = apks.count > 1
                    ? "/data/app/\(id.uuidString)"
                    : "/data/app/\(id.uuidString)/base.apk"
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
                let iconData = Self.compositedIcon(Data(bytes: iconPtr, count: rawInfo.icon_png_len), bgARGB: rawInfo.icon_bg_argb)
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
        repairMissingBaseAPK()
        // The guest deletes bundles it refuses (e.g. native code only for
        // 32-bit ARM, no arm64-v8a) — drop the stale library entries so the
        // user re-imports instead of hitting "no longer in the storage".
        let fm = FileManager.default
        let alive = apps.filter { app in
            let dir = androidDataURL.appendingPathComponent("data/app/\(app.id.uuidString)", isDirectory: true)
            return fm.fileExists(atPath: dir.appendingPathComponent("base.apk").path)
        }
        if alive.count != apps.count {
            apps = alive
            save()
        }
        refreshMetadata()
    }

    /// Re-inspect installed base.apk files so entries imported before the
    /// resources.arsc label/icon resolution get their real name and icon.
    private func refreshMetadata() {
        var changed = false
        for i in apps.indices {
            let baseAPK = androidDataURL.appendingPathComponent(
                "data/app/\(apps[i].id.uuidString)/base.apk")
            guard FileManager.default.fileExists(atPath: baseAPK.path) else { continue }
            let raw = baseAPK.path.withCString { iapk_inspect_apk($0) }
            guard raw.valid else { continue }
            defer { iapk_free_apk_info(raw) }
            if let labelPtr = raw.app_label {
                let label = String(cString: labelPtr)
                if !label.isEmpty, label != apps[i].displayName {
                    apps[i].displayName = label
                    changed = true
                }
            }
            if let iconPtr = raw.icon_png_data, raw.icon_png_len > 0 {
                let data = Self.compositedIcon(Data(bytes: iconPtr, count: raw.icon_png_len), bgARGB: raw.icon_bg_argb)
                if UIImage(data: data) != nil {
                    let name = "\(apps[i].id.uuidString).png"
                    let url = iconsURL.appendingPathComponent(name)
                    if (try? Data(contentsOf: url)) != data {
                        try? data.write(to: url, options: .atomic)
                        changed = true
                    }
                    if apps[i].iconFileName != name {
                        apps[i].iconFileName = name
                        changed = true
                    }
                }
            }
        }
        if changed { save() }
    }

    /// Bundles imported before the base.apk rename (e.g. APKPure XAPK whose
    /// main APK is named after the package) fail to open in the core with
    /// "is no longer in the storage folder" — rename in place, no reinstall.
    private func repairMissingBaseAPK() {
        let fm = FileManager.default
        for app in apps where !app.guestPath.hasSuffix(".apk") {
            let dir = androidDataURL.appendingPathComponent("data/app/\(app.id.uuidString)", isDirectory: true)
            let baseAPK = dir.appendingPathComponent("base.apk")
            guard !fm.fileExists(atPath: baseAPK.path),
                  let apks = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey])
                    .filter({ $0.pathExtension.lowercased() == "apk" }),
                  !apks.isEmpty else { continue }
            let mains = apks.filter {
                let name = $0.lastPathComponent.lowercased()
                return !name.hasPrefix("config.") && !name.hasPrefix("split_")
            }
            if let primary = (mains.isEmpty ? apks : mains).max(by: {
                Self.fileSize(at: $0) < Self.fileSize(at: $1)
            }) {
                try? fm.moveItem(at: primary, to: baseAPK)
            }
        }
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(apps) else { return }
        try? data.write(to: metadataURL, options: .atomic)
    }

    private static func fileSize(at url: URL) -> Int {
        (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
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
