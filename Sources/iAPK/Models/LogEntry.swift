import Foundation
import SwiftUI

struct LogEntry: Identifiable, Hashable {
    let id = UUID()
    let timestamp: Date
    let priority: Int32
    let tag: String
    let message: String

    var levelLetter: String {
        switch priority {
        case 2: return "V"
        case 3: return "D"
        case 4: return "I"
        case 5: return "W"
        case 6: return "E"
        case 7: return "F"
        default: return "I"
        }
    }

    var levelColor: Color {
        switch priority {
        case 2, 3: return .secondary
        case 4: return .green
        case 5: return .orange
        case 6, 7: return .red
        default: return .blue
        }
    }

    var formattedLine: String {
        let f = Self.timeFormatter.string(from: timestamp)
        return "\(f) \(levelLetter)/\(tag): \(message)"
    }

    private static let timeFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss.SSS"
        return df
    }()
}
