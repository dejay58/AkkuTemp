import Foundation

/// Speichert den Temperaturverlauf (max. 1 Punkt pro Minute, 7 Tage) als JSON-Datei.
struct HistoryPoint: Codable, Identifiable, Hashable {
    var id: Date { date }
    let date: Date
    let batteryC: Double
    /// Akkustand in % und ob das iPhone angesteckt war (ab 1.22, für die Verbrauchsanzeige)
    var level: Double? = nil
    var plugged: Bool? = nil
}

final class HistoryStore {
    static let shared = HistoryStore()

    private(set) var points: [HistoryPoint] = []
    private let url: URL
    private let minInterval: TimeInterval = 60
    private let maxAge: TimeInterval = 7 * 24 * 3600
    /// Datei vorhanden, aber nicht lesbar (iPhone noch nie entsperrt) → nie überschreiben
    private var blocked = false

    private init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        url = dir.appendingPathComponent("history.json")
        let file = SafeFile.read(url)
        blocked = file.locked
        if let data = file.data,
           let decoded = try? JSONDecoder().decode([HistoryPoint].self, from: data) {
            points = decoded
        }
    }

    /// Fügt einen Punkt hinzu, wenn seit dem letzten mindestens eine Minute vergangen ist.
    @discardableResult
    func add(_ snapshot: TemperatureSnapshot, level: Double? = nil, plugged: Bool? = nil) -> Bool {
        guard let c = snapshot.batteryC else { return false }
        if let last = points.last, snapshot.date.timeIntervalSince(last.date) < minInterval { return false }
        points.append(HistoryPoint(date: snapshot.date, batteryC: c, level: level, plugged: plugged))
        let cutoff = Date().addingTimeInterval(-maxAge)
        if let first = points.first, first.date < cutoff {
            points.removeAll { $0.date < cutoff }
        }
        persist()
        return true
    }

    func clear() {
        points = []
        persist()
    }

    /// Fügt Punkte (z. B. vom Server) ein, wo im Verlauf nichts ist. Gibt die Anzahl zurück.
    @discardableResult
    func merge(_ new: [HistoryPoint]) -> Int {
        guard !blocked else { return 0 }
        let cutoff = Date().addingTimeInterval(-maxAge)
        var minutes = Set(points.map { Int($0.date.timeIntervalSince1970) / 60 })
        var added = 0
        for p in new where p.date >= cutoff && p.date <= Date() {
            let m = Int(p.date.timeIntervalSince1970) / 60
            if minutes.contains(m) || minutes.contains(m - 1) || minutes.contains(m + 1) { continue }
            points.append(p)
            minutes.insert(m)
            added += 1
        }
        if added > 0 {
            points.sort { $0.date < $1.date }
            persist()
        }
        return added
    }

    /// Gibt es im angegebenen Zeitraum eine Lücke, die länger ist als `gap`?
    func hasGap(within window: TimeInterval, longerThan gap: TimeInterval) -> Bool {
        let from = Date().addingTimeInterval(-window)
        var prev = from
        for p in points where p.date >= from {
            if p.date.timeIntervalSince(prev) > gap { return true }
            prev = p.date
        }
        return Date().timeIntervalSince(prev) > gap
    }

    func points(since: Date) -> [HistoryPoint] {
        points.filter { $0.date >= since }
    }

    private func persist() {
        guard !blocked else { return }
        guard let data = try? JSONEncoder().encode(points) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
