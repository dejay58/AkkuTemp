import Foundation
import MetricKit
import UIKit

/// Protokolliert, wann und warum AkkuTemp gestartet oder beendet wurde (Ortswechsel, Push,
/// Kurzbefehl, Speicherdruck …). Die Einträge werden mit dem nächsten Upload an den Server
/// geschickt – so lässt sich herausfinden, woher Aufzeichnungslücken kommen.
final class DiagLog: NSObject, MXMetricManagerSubscriber {
    static let shared = DiagLog()

    struct Event: Codable {
        let t: Int
        let e: String
    }

    private let lock = NSLock()
    private var events: [Event]
    private static let storeKey = "diagEvents"

    private override init() {
        if let d = UserDefaults.standard.data(forKey: Self.storeKey),
           let e = try? JSONDecoder().decode([Event].self, from: d) {
            events = e
        } else {
            events = []
        }
        super.init()
    }

    /// MetricKit liefert (etwa einmal täglich) Gründe für Beendigungen und Abstürze.
    @MainActor
    func start() {
        MXMetricManager.shared.add(self)
        NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { _ in
            DiagLog.shared.log(ProcessInfo.processInfo.isLowPowerModeEnabled ? "Stromsparmodus ein" : "Stromsparmodus aus")
        }
        NotificationCenter.default.addObserver(forName: UIApplication.backgroundRefreshStatusDidChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                DiagLog.shared.log("Hintergrundaktualisierung: \(DiagLog.backgroundRefreshText)")
            }
        }
    }

    @MainActor
    static var backgroundRefreshText: String {
        switch UIApplication.shared.backgroundRefreshStatus {
        case .available: return "ein"
        case .denied: return "aus"
        case .restricted: return "gesperrt"
        @unknown default: return "?"
        }
    }

    func log(_ text: String) {
        lock.lock()
        events.append(Event(t: Int(Date().timeIntervalSince1970), e: String(text.prefix(300))))
        if events.count > 300 { events.removeFirst(events.count - 300) }
        saveLocked()
        lock.unlock()
    }

    /// Noch nicht gesendete Einträge (höchstens 100 auf einmal)
    func pending() -> [Event] {
        lock.lock(); defer { lock.unlock() }
        return Array(events.prefix(100))
    }

    /// Nach erfolgreichem Upload die gesendeten Einträge entfernen
    func markSent(_ count: Int) {
        guard count > 0 else { return }
        lock.lock()
        events.removeFirst(min(count, events.count))
        saveLocked()
        lock.unlock()
    }

    private func saveLocked() {
        if let d = try? JSONEncoder().encode(events) {
            UserDefaults.standard.set(d, forKey: Self.storeKey)
        }
    }

    // MARK: MetricKit

    private static let dayFormat: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "de_AT")
        f.dateFormat = "dd.MM. HH:mm"
        return f
    }()

    func didReceive(_ payloads: [MXMetricPayload]) {
        for p in payloads {
            guard let exits = p.applicationExitMetrics else { continue }
            let bg = exits.backgroundExitData
            let parts: [(String, Int)] = [
                ("Speicherdruck", bg.cumulativeMemoryPressureExitCount),
                ("Speicherlimit", bg.cumulativeMemoryResourceLimitExitCount),
                ("CPU-Limit", bg.cumulativeCPUResourceLimitExitCount),
                ("Watchdog", bg.cumulativeAppWatchdogExitCount),
                ("Datei gesperrt", bg.cumulativeSuspendedWithLockedFileExitCount),
                ("Hintergrundzeit abgelaufen", bg.cumulativeBackgroundTaskAssertionTimeoutExitCount),
                ("Absturz", bg.cumulativeBadAccessExitCount + bg.cumulativeIllegalInstructionExitCount + bg.cumulativeAbnormalExitCount),
                ("normal", bg.cumulativeNormalAppExitCount)
            ]
            let fg = exits.foregroundExitData
            let fgCrash = fg.cumulativeBadAccessExitCount + fg.cumulativeIllegalInstructionExitCount + fg.cumulativeAbnormalExitCount
            let text = parts.filter { $0.1 > 0 }.map { "\($0.0) \($0.1)" }.joined(separator: ", ")
            let range = "\(Self.dayFormat.string(from: p.timeStampBegin))–\(Self.dayFormat.string(from: p.timeStampEnd))"
            log("Beendigungen im Hintergrund \(range): \(text.isEmpty ? "keine" : text)"
                + (fgCrash > 0 ? " · Abstürze im Vordergrund \(fgCrash)" : "")
                + (fg.cumulativeMemoryResourceLimitExitCount > 0 ? " · Speicherlimit im Vordergrund \(fg.cumulativeMemoryResourceLimitExitCount)" : ""))
        }
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for p in payloads {
            for c in p.crashDiagnostics ?? [] {
                var bits: [String] = []
                if let t = c.exceptionType { bits.append("Ausnahme \(t)") }
                if let s = c.signal { bits.append("Signal \(s)") }
                if let r = c.terminationReason { bits.append(r) }
                log("Absturz \(Self.dayFormat.string(from: p.timeStampEnd)): \(bits.joined(separator: ", "))")
            }
            for c in p.cpuExceptionDiagnostics ?? [] {
                log("CPU-Überlastung \(Self.dayFormat.string(from: p.timeStampEnd)): \(c.totalCPUTime.formatted()) in \(c.totalSampledTime.formatted())")
            }
            for h in p.hangDiagnostics ?? [] {
                log("Hänger \(Self.dayFormat.string(from: p.timeStampEnd)): \(h.hangDuration.formatted())")
            }
        }
    }
}
