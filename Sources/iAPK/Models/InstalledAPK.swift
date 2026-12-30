import Foundation
import UIKit

struct InstalledAPK: Identifiable, Codable, Hashable {
    let id: UUID
    var packageName: String
    var displayName: String
    var versionName: String
    var sizeBytes: Int64
    /// Relative path inside AndroidData/data/app/ (e.g. "<uuid>/base.apk" or "<uuid>" for split bundle)
    var guestPath: String
    /// Filename of extracted PNG icon inside Documents/Icons/
    var iconFileName: String?
    var addedAt: Date
    var lastLaunchedAt: Date?

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
    }

    var badgeLetter: String {
        let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        return String(trimmed.prefix(1)).uppercased()
    }

    var accentHueIndex: Int {
        var hash = 5381
        for byte in packageName.utf8 {
            hash = ((hash << 5) &+ hash) &+ Int(byte)
        }
        return abs(hash) % 6
    }
}
