import Foundation

enum FPSMode: String, CaseIterable, Codable, Identifiable {
    case dynamic = "Dynamic"
    case fps30 = "30"
    case fps60 = "60"
    case fps120 = "120"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .dynamic: return "Dynamic"
        case .fps30: return "30"
        case .fps60: return "60"
        case .fps120: return "120"
        }
    }

    var numericFPS: UInt32 {
        switch self {
        case .dynamic: return 0
        case .fps30: return 30
        case .fps60: return 60
        case .fps120: return 120
        }
    }
}

enum RAMBudgetOption: UInt32, CaseIterable, Codable, Identifiable {
    case mb50 = 50
    case mb128 = 128
    case mb256 = 256
    case mb512 = 512

    var id: UInt32 { rawValue }

    var label: String { "\(rawValue) MB" }
}

enum FloatingControlStyle: String, CaseIterable, Codable, Identifiable {
    case hud2x3 = "hud"
    case bottomDock = "dock"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .hud2x3: return "Lưới 2×3"
        case .bottomDock: return "Dock ngang"
        }
    }

    var subtitle: String {
        switch self {
        case .hud2x3: return "Nút kính mờ bám cạnh, mở bảng 6 ô cân đối"
        case .bottomDock: return "Viên thuốc sát đáy, mở thanh 5 nút một tay"
        }
    }
}

struct AppSettings: Codable, Equatable {
    var fpsMode: FPSMode = .dynamic
    var ramBudget: RAMBudgetOption = .mb256
    var floatingControlStyle: FloatingControlStyle = .hud2x3
    var networkEnabled: Bool = true
    var audioEnabled: Bool = true
    var clipboardSyncEnabled: Bool = true
    var libraryGridMode: Bool = true
    // The system image download URL lives in Resources/data-urls.json
    // (see AppDataManifest), not in settings or code.
}
