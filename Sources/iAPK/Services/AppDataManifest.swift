import Foundation

/// Download locations for data the app itself manages (currently the
/// Android 11 system image). The single source of truth is the bundled
/// `data-urls.json` — never hard-code a data URL in Swift code.
struct AppDataManifest: Decodable {
    struct SystemImage: Decodable {
        let version: String
        let url: String
        let sha256URL: String
        let sha256: String
        let sizeBytes: Int64
    }

    let systemImage: SystemImage

    static let shared: AppDataManifest? = {
        guard let fileURL = Bundle.main.url(forResource: "data-urls", withExtension: "json"),
              let data = try? Data(contentsOf: fileURL) else {
            return nil
        }
        return try? JSONDecoder().decode(AppDataManifest.self, from: data)
    }()
}
