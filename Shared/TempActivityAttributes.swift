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
    }

    var startedAt: Date
}
