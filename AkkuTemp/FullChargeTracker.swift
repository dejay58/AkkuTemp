import Foundation
import UIKit

/// Dauerhafte Statistik zu Volladungen:
///  • wie oft der Akku auf 100 % geladen wurde
///  • wie lange (Minuten) der Akku insgesamt bei 100 % war
/// Die Werte zählen fortlaufend weiter und werden nie zurückgesetzt.
/// Gezählt wird, solange AkkuTemp läuft (im Hintergrund mit Hintergrund-Modus).
@MainActor
final class FullChargeTracker: ObservableObject {
    static let shared = FullChargeTracker()

    private enum Key {
        static let count = "fullCharge.count"
        static let seconds = "fullCharge.seconds"
        static let since = "fullCharge.since"
        static let wasFull = "fullCharge.wasFull"
        static let fullSince = "fullCharge.currentSince"
    }

    /// Größte Messlücke, die noch als „durchgehend bei 100 %“ gilt.
    /// Längere Lücken (App war beendet) werden nicht mitgezählt – lieber zu wenig als erfunden.
    static let maxGap: TimeInterval = 10 * 60

    @Published private(set) var count: Int
    @Published private(set) var secondsAtFull: Double
    @Published private(set) var since: Date
    /// Seit wann der Akku gerade bei 100 % ist (nil = nicht voll)
    @Published private(set) var currentFullSince: Date?

    private let defaults = UserDefaults.standard
    private var wasFull: Bool
    private var lastFullSample: Date?
    private var lastSave: Date = .distantPast

    private init() {
        let d = UserDefaults.standard
        let storedSince = d.object(forKey: Key.since) as? Date
        let start = storedSince ?? Date()
        if storedSince == nil { d.set(start, forKey: Key.since) }
        let full = d.bool(forKey: Key.wasFull)
        self.count = d.integer(forKey: Key.count)
        self.secondsAtFull = d.double(forKey: Key.seconds)
        self.since = start
        self.wasFull = full
        self.currentFullSince = full ? d.object(forKey: Key.fullSince) as? Date : nil
    }

    var minutesAtFull: Int { Int(secondsAtFull / 60) }

    /// Bei jeder Messung aufrufen.
    func update(level: Float, state: UIDevice.BatteryState, now: Date = Date()) {
        guard level >= 0 else { return }
        let full = Int((level * 100).rounded()) >= 100

        if full {
            if !wasFull {
                // Neue Volladung
                count += 1
                wasFull = true
                currentFullSince = now
                defaults.set(count, forKey: Key.count)
                defaults.set(true, forKey: Key.wasFull)
                defaults.set(now, forKey: Key.fullSince)
            } else if let last = lastFullSample {
                let gap = now.timeIntervalSince(last)
                if gap > 0, gap <= Self.maxGap { secondsAtFull += gap }
            }
            lastFullSample = now
            if now.timeIntervalSince(lastSave) >= 30 { save(now) }
        } else {
            if wasFull {
                // 100 % verlassen – letzte Zeit sichern
                wasFull = false
                currentFullSince = nil
                defaults.set(false, forKey: Key.wasFull)
                defaults.removeObject(forKey: Key.fullSince)
                save(now)
            }
            lastFullSample = nil
        }
    }

    func save(_ now: Date = Date()) {
        defaults.set(secondsAtFull, forKey: Key.seconds)
        lastSave = now
    }

    /// z. B. „3 Std. 25 Min.“ oder „2 Tg. 4 Std. 10 Min.“
    static func durationText(minutes: Int) -> String {
        let d = minutes / 1440
        let h = (minutes % 1440) / 60
        let m = minutes % 60
        if d > 0 { return "\(d) Tg. \(h) Std. \(m) Min." }
        if h > 0 { return "\(h) Std. \(m) Min." }
        return "\(m) Min."
    }
}
