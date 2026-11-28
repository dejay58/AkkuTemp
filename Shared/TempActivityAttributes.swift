import Foundation
import ActivityKit

/// Datenmodell der Live-Aktivität (Dynamic Island + Sperrbildschirm).
/// Muss in App UND Widget-Extension kompiliert werden.
struct TempActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        var batteryC: Double?
        var hottestC: Double?
        var isCharging: Bool
        var updated: Date
        /// -1 = zu kalt, 0 = normal, 1 = zu heiß (optional, damit ältere Zustände dekodierbar bleiben)
        var alarm: Int?
        var highThreshold: Double?
        var lowThreshold: Double?

        var isAlarm: Bool { (alarm ?? 0) != 0 }
    }

    var startedAt: Date
}
