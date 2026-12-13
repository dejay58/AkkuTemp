import Foundation
import UIKit

/// Schätzt die aktuellen Ladezyklen: letzter Wert aus der Analysedatei + seitdem verbrauchte Akkuprozente / 100.
/// (Ein Zyklus = 100 % der Kapazität entladen, egal in wie vielen Etappen – so zählt auch iOS.)
/// Gezählt wird jede Abnahme des Akkustands, stundenweise gespeichert, damit beim nächsten Import
/// genau ab dem Zeitpunkt der Datei weitergezählt werden kann.
@MainActor
final class CycleEstimator: ObservableObject {
    static let shared = CycleEstimator()

    struct Estimate: Equatable {
        /// Geschätzter aktueller Wert
        let value: Double
        /// Wert aus der Analysedatei (nil = noch nie importiert)
        let base: Int?
        /// Seit der Datei gezählt
        let added: Double
        /// Stand der Datei bzw. Beginn der Zählung
        let anchor: Date
    }

    private struct Store: Codable {
        /// Stundenbeginn (Unix-Zeit) → entladene Prozentpunkte in dieser Stunde
        var hours: [Int: Double] = [:]
        var lastLevel: Int?
        var countingSince: Date = Date()
    }

    @Published private(set) var revision = 0
    private var store: Store
    private var lastSave: Date = .distantPast
    private var dirty = false
    /// Datei vorhanden, aber nicht lesbar (iPhone noch nie entsperrt) → nie überschreiben
    private var blocked = false

    private static var fileURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("cycle-estimate.json")
    }

    private init() {
        let file = SafeFile.read(Self.fileURL)
        blocked = file.locked
        if let data = file.data,
           let s = try? JSONDecoder().decode(Store.self, from: data) {
            store = s
        } else {
            store = Store()
            dirty = true
        }
    }

    var countingSince: Date { store.countingSince }

    /// Bei jeder Messung aufrufen.
    func update(level: Float, now: Date = Date()) {
        guard level >= 0 else { return }
        let pct = Int((level * 100).rounded())
        if let last = store.lastLevel, pct < last {
            let hour = Int(now.timeIntervalSince1970) / 3600 * 3600
            store.hours[hour, default: 0] += Double(last - pct)
            dirty = true
            revision += 1
        }
        if store.lastLevel != pct { store.lastLevel = pct; dirty = true }
        if dirty, now.timeIntervalSince(lastSave) >= 60 { save(now) }
    }

    func save(_ now: Date = Date()) {
        guard !blocked else { return }
        // Nur die letzten 2 Jahre behalten
        let cutoff = Int(now.timeIntervalSince1970) - 730 * 86400
        store.hours = store.hours.filter { $0.key >= cutoff }
        if let data = try? JSONEncoder().encode(store) {
            try? data.write(to: Self.fileURL, options: .atomic)
        }
        lastSave = now
        dirty = false
    }

    /// Nach Datenverlust: Zählung so ergänzen, dass sie wieder an den letzten vom Server bekannten
    /// Wert anschließt. Nur, wenn die eigene Zählung erst nach dem Serverbeginn angefangen hat.
    func restore(serverValue: Double, at t: Date, cycles: CycleInfo?, firstSeen: Date?) {
        guard !blocked, let first = firstSeen, store.countingSince > first.addingTimeInterval(86400),
              store.countingSince > t.addingTimeInterval(-3600),
              let est = estimate(cycles: cycles) else { return }
        let target = serverValue + dischargedPct(since: t) / 100
        let missing = target - est.value
        if missing > 0.05 {
            let hour = (Int(t.timeIntervalSince1970) / 3600 - 1) * 3600
            store.hours[hour, default: 0] += missing * 100
        }
        // Zählbeginn zurück auf den Stand der Analysedatei (bzw. ersten Serverwert) setzen
        let anchor = cycles.flatMap { c in c.cycleCount == nil ? nil : (Self.fileDate(c) ?? c.importedAt) } ?? first
        store.countingSince = min(store.countingSince, anchor, first)
        revision += 1
        save()
    }

    /// Entladene Prozentpunkte ab einem Zeitpunkt (die angebrochene Stunde wird anteilig gerechnet).
    private func dischargedPct(since anchor: Date) -> Double {
        let a = anchor.timeIntervalSince1970
        return store.hours.reduce(0) { sum, entry in
            let start = Double(entry.key), end = start + 3600
            if start >= a { return sum + entry.value }
            if end > a { return sum + entry.value * (end - a) / 3600 }
            return sum
        }
    }

    /// Wie viele Stunden ein Zyklus bei dir im Schnitt dauert (gemessen, sobald ≥ 2 Zyklen gezählt; sonst 24 h)
    var hoursPerCycle: Double {
        let counted = dischargedPct(since: .distantPast) / 100
        let hours = Date().timeIntervalSince(store.countingSince) / 3600
        guard counted >= 2, hours > 24 else { return 24 }
        return min(max(hours / counted, 8), 96)
    }

    func estimate(cycles: CycleInfo?) -> Estimate? {
        if let c = cycles, let base = c.cycleCount, !c.looksLikeWatch {
            let anchor = Self.fileDate(c) ?? c.importedAt
            let added = dischargedPct(since: anchor) / 100
            return Estimate(value: Double(base) + added, base: base, added: added, anchor: anchor)
        }
        let added = dischargedPct(since: .distantPast) / 100
        return Estimate(value: added, base: nil, added: added, anchor: store.countingSince)
    }

    /// Zeitpunkt aus dem Header der Analysedatei, z. B. „2026-11-27 23:59:12.00 +0100“.
    static func fileDate(_ c: CycleInfo) -> Date? {
        guard let ts = c.fileTimestamp?.trimmingCharacters(in: .whitespaces), ts.count >= 19 else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        for format in ["yyyy-MM-dd HH:mm:ss.SS Z", "yyyy-MM-dd HH:mm:ss Z", "yyyy-MM-dd HH:mm:ss.SSZ"] {
            f.dateFormat = format
            if let d = f.date(from: ts) { return d }
        }
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        f.timeZone = .current
        return f.date(from: String(ts.prefix(19)))
    }
}
