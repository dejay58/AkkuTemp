import Foundation

/// Holt nach einem Datenverlust (oder bei Lücken im Verlauf) die Werte vom Server zurück:
/// Verlauf der letzten 7 Tage, All-Time-Werte und die Zyklenzählung.
@MainActor
enum ServerRestore {
    private static let lastKey = "serverRestoreLast"

    private struct Response: Decodable {
        let ok: Bool
        let rows: [[Double?]]
        let rec: [String: Rec]?
        let cy: Double?
        let cyT: Double?
        let first: Double?
    }
    struct Rec: Decodable { let min: Double; let minT: Double; let max: Double; let maxT: Double }

    /// Beim Öffnen der App aufrufen – lädt höchstens alle 6 Std. und nur, wenn etwas fehlt.
    static func runIfNeeded(force: Bool = false) {
        guard CloudUploader.shared.isConfigured else { return }
        var force = force
        // 1.42: einmalig sofort nachladen (Daten nach Neuinstallation am Server zusammengeführt)
        if !UserDefaults.standard.bool(forKey: "serverRestoreOnce142") {
            UserDefaults.standard.set(true, forKey: "serverRestoreOnce142")
            force = true
        }
        let last = UserDefaults.standard.object(forKey: lastKey) as? Date ?? .distantPast
        guard force || Date().timeIntervalSince(last) > 6 * 3600 else { return }
        let statsYoung = TempStats.shared.since > Date().addingTimeInterval(-6 * 86400)
        let gaps = HistoryStore.shared.hasGap(within: 24 * 3600, longerThan: 50 * 60)
        guard force || statsYoung || gaps else { return }
        UserDefaults.standard.set(Date(), forKey: lastKey)
        Task { await run() }
    }

    private static func run() async {
        var c = URLComponents(url: CloudUploader.dashboard.appendingPathComponent("api.php"), resolvingAgainstBaseURL: false)!
        c.queryItems = [URLQueryItem(name: "device", value: CloudUploader.shared.deviceID),
                        URLQueryItem(name: "restore", value: "1")]
        guard let url = c.url,
              let result = try? await URLSession.shared.data(from: url) else { return }
        let (data, resp) = result
        guard (resp as? HTTPURLResponse)?.statusCode == 200,
              let r = try? JSONDecoder().decode(Response.self, from: data), r.ok else { return }

        // Verlauf: Lücken mit Serverwerten füllen
        var hist: [HistoryPoint] = []
        var statRows: [(Date, [TempStats.Field: Double])] = []
        let fields: [TempStats.Field] = [.battery, .charger, .batteryBoard, .board, .pmu, .nand]
        for row in r.rows where row.count >= 9 {
            guard let t = row[0] else { continue }
            let d = Date(timeIntervalSince1970: t)
            if let b = row[1] {
                hist.append(HistoryPoint(date: d, batteryC: b, level: row[7],
                                         plugged: row[8].map { $0 > 0.5 }))
            }
            var vals: [TempStats.Field: Double] = [:]
            for (i, f) in fields.enumerated() { if let v = row[i + 1] { vals[f] = v } }
            statRows.append((d, vals))
        }
        let added = HistoryStore.shared.merge(hist)

        // All-Time + Durchschnitte
        let rec = (r.rec ?? [:]).mapValues { (min: $0.min, minDate: Date(timeIntervalSince1970: $0.minT),
                                              max: $0.max, maxDate: Date(timeIntervalSince1970: $0.maxT)) }
        TempStats.shared.restore(rows: statRows, records: rec)

        // Zyklen: nur ergänzen, wenn die Zählung frisch (verloren) ist
        if let cy = r.cy, let cyT = r.cyT {
            CycleEstimator.shared.restore(serverValue: cy, at: Date(timeIntervalSince1970: cyT),
                                          cycles: TemperatureMonitor.shared.cycles,
                                          firstSeen: r.first.map { Date(timeIntervalSince1970: $0) })
        }
        TemperatureMonitor.shared.reloadHistory()
        DiagLog.shared.log("Vom Server ergänzt: \(added) Verlaufspunkte")
    }
}
