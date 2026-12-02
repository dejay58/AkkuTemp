import Foundation

/// Min/Max je Temperaturfeld: gleitend über die letzten 24 Stunden und als Rekordwerte seit Beginn.
@MainActor
final class TempStats: ObservableObject {
    static let shared = TempStats()

    enum Field: String, CaseIterable, Codable {
        case battery = "b", charger = "c", batteryBoard = "e", board = "p", pmu = "m", nand = "n"

        func value(_ s: TemperatureSnapshot) -> Double? {
            switch self {
            case .battery: return s.batteryC
            case .charger: return s.chargerC
            case .batteryBoard: return s.batteryBoardC
            case .board: return s.boardAvgC ?? s.boardMaxC
            case .pmu: return s.pmuAvgC ?? s.pmuMaxC
            case .nand: return s.nandC
            }
        }
    }

    struct Range: Codable, Equatable {
        var min: Double
        var max: Double
        var minDate: Date
        var maxDate: Date

        init(_ v: Double, _ d: Date) { min = v; max = v; minDate = d; maxDate = d }

        mutating func add(_ v: Double, _ d: Date) {
            if v < min { min = v; minDate = d }
            if v > max { max = v; maxDate = d }
        }
    }

    private struct Bucket: Codable {
        let minute: Int   // Minutenbeginn (Unix-Zeit / 60)
        var range: Range
    }

    private struct Store: Codable {
        var records: [String: Range] = [:]
        var buckets: [String: [Bucket]] = [:]
        var since: Date = Date()
    }

    @Published private(set) var revision = 0
    private var store: Store
    private var lastSave: Date = .distantPast

    private static var fileURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("temp-stats.json")
    }

    private init() {
        if let data = try? Data(contentsOf: Self.fileURL),
           let s = try? JSONDecoder().decode(Store.self, from: data) {
            store = s
        } else {
            store = Store()
            // Akku: mit dem vorhandenen Verlauf (7 Tage) vorbelegen
            for p in HistoryStore.shared.points {
                addValue(p.batteryC, field: .battery, at: p.date)
            }
            if let first = HistoryStore.shared.points.first?.date { store.since = first }
        }
    }

    var since: Date { store.since }

    func record(_ s: TemperatureSnapshot) {
        for f in Field.allCases {
            if let v = f.value(s), v.isFinite, (-30...150).contains(v) {
                addValue(v, field: f, at: s.date)
            }
        }
        revision &+= 1
        if s.date.timeIntervalSince(lastSave) >= 60 { save() }
    }

    private func addValue(_ v: Double, field f: Field, at d: Date) {
        let k = f.rawValue
        if store.records[k] == nil { store.records[k] = Range(v, d) } else { store.records[k]!.add(v, d) }

        let minute = Int(d.timeIntervalSince1970) / 60
        var list = store.buckets[k] ?? []
        if let last = list.last, last.minute == minute {
            list[list.count - 1].range.add(v, d)
        } else {
            list.append(Bucket(minute: minute, range: Range(v, d)))
        }
        let cutoff = Int(Date().timeIntervalSince1970) / 60 - 24 * 60
        if let first = list.first, first.minute < cutoff {
            list.removeAll { $0.minute < cutoff }
        }
        store.buckets[k] = list
    }

    func save() {
        if let data = try? JSONEncoder().encode(store) {
            try? data.write(to: Self.fileURL, options: .atomic)
        }
        lastSave = Date()
    }

    /// Min/Max der letzten 24 Stunden
    func last24h(_ f: Field) -> Range? {
        let cutoff = Int(Date().timeIntervalSince1970) / 60 - 24 * 60
        var result: Range?
        for b in store.buckets[f.rawValue] ?? [] where b.minute >= cutoff {
            if result == nil { result = b.range } else {
                result!.add(b.range.min, b.range.minDate)
                result!.add(b.range.max, b.range.maxDate)
            }
        }
        return result
    }

    /// Rekordwerte seit Beginn
    func allTime(_ f: Field) -> Range? { store.records[f.rawValue] }
}
