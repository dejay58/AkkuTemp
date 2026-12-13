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
        var sum: Double? = nil
        var n: Int? = nil
    }

    private struct Store: Codable {
        var records: [String: Range] = [:]
        var buckets: [String: [Bucket]] = [:]
        var since: Date = Date()
        /// Akku: zeitgewichtete Summe je Stunde – Stundenbeginn → [°C·s, s]
        var hours: [Int: [Double]]? = nil
        var lastBatteryDate: Date? = nil
    }

    /// Größter Abstand zwischen zwei Messungen, der noch voll gewichtet wird (längere Lücken zählen nur so lange)
    private static let maxGap: TimeInterval = 300

    @Published private(set) var revision = 0
    private var store: Store
    /// Datei vorhanden, aber nicht lesbar (iPhone noch nie entsperrt) → nie überschreiben
    private var blocked = false
    private var lastSave: Date = .distantPast

    private static var fileURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("temp-stats.json")
    }

    private init() {
        let file = SafeFile.read(Self.fileURL)
        blocked = file.locked
        if let data = file.data,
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
        if store.hours == nil {
            // Durchschnitt: ebenfalls mit dem Verlauf vorbelegen (1 Wert pro Minute)
            store.hours = [:]
            store.lastBatteryDate = nil
            for p in HistoryStore.shared.points { accumulate(p.batteryC, at: p.date) }
        }
    }

    var since: Date { store.since }

    func record(_ s: TemperatureSnapshot) {
        for f in Field.allCases {
            if let v = f.value(s), v.isFinite, (-30...150).contains(v) {
                addValue(v, field: f, at: s.date)
                if f == .battery { accumulate(v, at: s.date) }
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
            list[list.count - 1].sum = (last.sum ?? 0) + v
            list[list.count - 1].n = (last.n ?? 0) + 1
        } else {
            list.append(Bucket(minute: minute, range: Range(v, d), sum: v, n: 1))
        }
        let cutoff = Int(Date().timeIntervalSince1970) / 60 - 24 * 60
        if let first = list.first, first.minute < cutoff {
            list.removeAll { $0.minute < cutoff }
        }
        store.buckets[k] = list
    }

    /// Zeitgewichtet aufsummieren: jeder Wert zählt für die Zeit seit der vorigen Messung (max. 5 Min.)
    private func accumulate(_ v: Double, at d: Date) {
        let dt: TimeInterval
        if let last = store.lastBatteryDate {
            dt = min(max(d.timeIntervalSince(last), 0), Self.maxGap)
        } else {
            dt = 60
        }
        store.lastBatteryDate = d
        guard dt > 0 else { return }
        let hour = Int(d.timeIntervalSince1970) / 3600 * 3600
        var entry = store.hours?[hour] ?? [0, 0]
        entry[0] += v * dt
        entry[1] += dt
        store.hours?[hour] = entry
        // nach 3 Jahren zusammenfassen: älteste Stunden in einen Sammelwert verschieben
        if (store.hours?.count ?? 0) > 3 * 365 * 24 {
            let keys = store.hours!.keys.sorted()
            var merged = store.hours![0] ?? [0, 0]
            for k in keys.prefix(24 * 30) where k != 0 {
                merged[0] += store.hours![k]![0]; merged[1] += store.hours![k]![1]
                store.hours![k] = nil
            }
            store.hours![0] = merged
        }
    }

    /// Zeitgewichtete Summe [°C·s, s] ab einem Zeitpunkt
    private func batteryIntegral(since: Date) -> (sum: Double, secs: Double) {
        let a = since.timeIntervalSince1970
        var sum = 0.0, secs = 0.0
        for (k, e) in store.hours ?? [:] {
            let start = Double(k), end = start + 3600
            let frac: Double = start >= a ? 1 : (end > a && k != 0 ? (end - a) / 3600 : 0)
            sum += e[0] * frac; secs += e[1] * frac
        }
        return (sum, secs)
    }

    /// Durchschnitt der letzten 24 Stunden (Mittel der Minutenwerte – jede gemessene Minute zählt gleich)
    func average24h(_ f: Field) -> Double? {
        let cutoff = Int(Date().timeIntervalSince1970) / 60 - 24 * 60
        var total = 0.0, count = 0
        for b in store.buckets[f.rawValue] ?? [] where b.minute >= cutoff {
            guard let s = b.sum, let n = b.n, n > 0 else { continue }
            total += s / Double(n); count += 1
        }
        return count > 0 ? total / Double(count) : nil
    }

    struct LifetimeAverage {
        let value: Double
        /// true = Analysedatei (Ø über die ganze Akku-Lebensdauer) ist eingerechnet
        let includesFile: Bool
        let measuredSince: Date
    }

    /// Ø Akkutemperatur über die Lebensdauer.
    /// Mit Analysedatei: deren Lebensdauer-Ø (vom Akku-Messchip) bis zum Datei-Stand, gewichtet mit dem
    /// geschätzten Akkualter (Zyklen × Stunden pro Zyklus), plus die eigene Messung seit dem Datei-Stand.
    /// Ohne Datei: eigene zeitgewichtete Messung seit Beginn.
    func lifetimeAverage(cycles: CycleInfo?, hoursPerCycle: Double) -> LifetimeAverage? {
        let measured = batteryIntegral(since: .distantPast)
        let since = store.since
        if let c = cycles, !c.looksLikeWatch, let fileAvg = c.averageTemperatureC,
           (-10...80).contains(fileAvg), let n = c.cycleCount, n > 0 {
            let anchor = CycleEstimator.fileDate(c) ?? c.importedAt
            let after = batteryIntegral(since: anchor)
            let fileSecs = Double(n) * hoursPerCycle * 3600
            let value = (fileAvg * fileSecs + after.sum) / (fileSecs + after.secs)
            return LifetimeAverage(value: value, includesFile: true, measuredSince: since)
        }
        guard measured.secs >= 600 else { return nil }
        return LifetimeAverage(value: measured.sum / measured.secs, includesFile: false, measuredSince: since)
    }

    /// Daten vom Server ergänzen: Werte von VOR dem eigenen Beginn (nach Datenverlust) einrechnen
    /// und die All-Time-Werte des Servers übernehmen, wo sie extremer sind.
    func restore(rows: [(Date, [Field: Double])],
                 records: [String: (min: Double, minDate: Date, max: Double, maxDate: Date)]) {
        guard !blocked else { return }
        let since = store.since
        let older = rows.filter { $0.0 < since.addingTimeInterval(-60) }.sorted { $0.0 < $1.0 }
        for (d, vals) in older {
            for (f, v) in vals where v.isFinite && (-30...150).contains(v) { addValue(v, field: f, at: d) }
        }
        for k in store.buckets.keys { store.buckets[k]?.sort { $0.minute < $1.minute } }
        // Ø: zeitgewichtet nur die älteren Werte nachtragen
        var hours = store.hours ?? [:]
        var prev: Date?
        for (d, vals) in older {
            guard let v = vals[.battery] else { continue }
            if let p = prev {
                let dt = min(max(d.timeIntervalSince(p), 0), Self.maxGap)
                let h = Int(d.timeIntervalSince1970) / 3600 * 3600
                var e = hours[h] ?? [0, 0]
                e[0] += v * dt; e[1] += dt
                hours[h] = e
            }
            prev = d
        }
        store.hours = hours
        for (k, r) in records {
            if store.records[k] == nil { store.records[k] = Range(r.min, r.minDate) }
            store.records[k]!.add(r.min, r.minDate)
            store.records[k]!.add(r.max, r.maxDate)
        }
        if let first = older.first?.0, first < store.since { store.since = first }
        revision &+= 1
        save()
    }

    func save() {
        guard !blocked else { return }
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

    /// Für die Webseite: genau die Werte, die die App anzeigt
    struct Export: Encodable {
        let h24: [String: [Double]]                 // [min, max, minT, maxT]
        let rec: [String: [String: Double]]         // min, minT, max, maxT
        let avg24: Double?
        let t: Int
    }

    func export() -> Export {
        func r(_ v: Double) -> Double { (v * 100).rounded() / 100 }
        var h24: [String: [Double]] = [:]
        var rec: [String: [String: Double]] = [:]
        for f in Field.allCases {
            if let x = last24h(f) {
                h24[f.rawValue] = [r(x.min), r(x.max), x.minDate.timeIntervalSince1970.rounded(), x.maxDate.timeIntervalSince1970.rounded()]
            }
            if let x = allTime(f) {
                rec[f.rawValue] = ["min": r(x.min), "minT": x.minDate.timeIntervalSince1970.rounded(),
                                   "max": r(x.max), "maxT": x.maxDate.timeIntervalSince1970.rounded()]
            }
        }
        return Export(h24: h24, rec: rec, avg24: average24h(.battery).map(r), t: Int(Date().timeIntervalSince1970))
    }
}
