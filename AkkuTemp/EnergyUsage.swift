import Foundation

/// Verbrauch des iPhones im Akkubetrieb (Wh) für mehrere Zeitfenster, berechnet aus dem
/// Akkustand. iOS liefert den Akkustand nur in 5-%-Stufen – daher werden Stützpunkte am Anfang
/// und Ende jeder Akkubetriebs-Phase und in der Mitte jedes Stufenwechsels gesetzt und
/// dazwischen linear verbunden. Laden oder ein steigender Akkustand beginnt eine neue Phase.
enum EnergyUsage {
    static let windows: [Int] = [1, 3, 6, 12, 24, 100]

    struct Window: Identifiable {
        let hours: Int
        let wh: Double
        let percent: Double
        /// Stunden im Akkubetrieb innerhalb des Fensters
        let batteryHours: Double
        /// Daten reichen nicht über das ganze Fenster zurück
        let partial: Bool
        var id: Int { hours }
        var averageW: Double? { batteryHours >= 1.0 / 6 ? wh / batteryHours : nil }
    }

    private struct Anchor { let t: TimeInterval; let l: Double }

    static func compute(_ points: [HistoryPoint], capacityWh: Double, now: Date = Date()) -> [Window] {
        let pts = points.compactMap { p -> (TimeInterval, Double, Bool)? in
            guard let l = p.level, let plugged = p.plugged else { return nil }
            return (p.date.timeIntervalSince1970, l, plugged)
        }.sorted { $0.0 < $1.0 }

        var runs: [[Anchor]] = []
        var run: [Anchor] = []
        var last: (TimeInterval, Double)?
        func close() {
            if let last, let end = run.last {
                if last.0 > end.t { run.append(Anchor(t: last.0, l: min(last.1, end.l))) }
            }
            if run.count >= 2 { runs.append(run) }
            run = []
        }
        for (t, l, plugged) in pts {
            if plugged { close(); last = nil; continue }
            if let prev = last, l > prev.1 + 0.01 { close(); last = nil }
            if let prev = last {
                if l < prev.1 - 0.01 { run.append(Anchor(t: t, l: (prev.1 + l) / 2)) }
            } else {
                run = [Anchor(t: t, l: l)]
            }
            last = (t, l)
        }
        close()

        func level(_ a: [Anchor], at t: TimeInterval) -> Double {
            guard let first = a.first, let lastA = a.last else { return 0 }
            if t <= first.t { return first.l }
            if t >= lastA.t { return lastA.l }
            for i in 1..<a.count where t <= a[i].t {
                let f = (t - a[i - 1].t) / max(1, a[i].t - a[i - 1].t)
                return a[i - 1].l + f * (a[i].l - a[i - 1].l)
            }
            return lastA.l
        }

        let nowT = now.timeIntervalSince1970
        let firstT = pts.first?.0 ?? nowT
        return windows.map { h in
            let ws = nowT - Double(h) * 3600
            var pct = 0.0, sec = 0.0
            for a in runs {
                guard let s = a.first?.t, let e = a.last?.t else { continue }
                let s0 = max(ws, s), s1 = min(nowT, e)
                guard s1 > s0 else { continue }
                pct += max(0, level(a, at: s0) - level(a, at: s1))
                sec += s1 - s0
            }
            return Window(hours: h, wh: pct / 100 * capacityWh, percent: pct,
                          batteryHours: sec / 3600, partial: firstT > ws + 300)
        }
    }
}
