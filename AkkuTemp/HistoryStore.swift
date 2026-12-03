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

    private init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        url = dir.appendingPathComponent("history.json")
        if let data = try? Data(contentsOf: url),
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

    func points(since: Date) -> [HistoryPoint] {
        points.filter { $0.date >= since }
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(points) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
