import Foundation
import UIKit

/// Lädt einmal pro Minute einen Messwert auf ki.dronepix.at/iPhoneAkku hoch.
/// Ohne Netz werden die Werte gesammelt (max. 3 Tage) und später gebündelt nachgeschickt.
@MainActor
final class CloudUploader: ObservableObject {
    static let shared = CloudUploader()

    static let endpoint = URL(string: "https://ki.dronepix.at/iPhoneAkku/ingest.php")!
    static let dashboard = URL(string: "https://ki.dronepix.at/iPhoneAkku/")!
    private static let sampleInterval: TimeInterval = 60
    private static let maxQueue = 3 * 24 * 60
    private static let batchSize = 500

    struct Record: Codable {
        var t: Int
        var b, c, e, p, m, n: Double?
        var l: Int?
        var s: String?
        var w: Double?
        var k: String?
        var v, a, iw, iv: Double?
        var ct: String?
        var th: Int?
    }

    @Published var enabled: Bool = UserDefaults.standard.object(forKey: "cloudUpload") as? Bool ?? true {
        didSet { UserDefaults.standard.set(enabled, forKey: "cloudUpload") }
    }
    @Published private(set) var lastSuccess: Date? = UserDefaults.standard.object(forKey: "cloudLastSuccess") as? Date
    @Published private(set) var lastError: String?
    @Published private(set) var pending = 0

    private var queue: [Record] = []
    private var lastSample: Date = .distantPast
    private var inFlight = false
    private var bgTask: UIBackgroundTaskIdentifier = .invalid
    private let key: String = (Bundle.main.object(forInfoDictionaryKey: "AkkuTempIngestKey") as? String ?? "")
        .trimmingCharacters(in: .whitespacesAndNewlines)

    private let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 20
        cfg.timeoutIntervalForResource = 40
        cfg.waitsForConnectivity = false
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: cfg)
    }()

    private var queueURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("upload-queue.json")
    }

    var isConfigured: Bool { !key.isEmpty && !key.hasPrefix("$(") }

    private init() {
        if let data = try? Data(contentsOf: queueURL),
           let saved = try? JSONDecoder().decode([Record].self, from: data) {
            queue = saved
        }
        pending = queue.count
    }

    /// Wird bei jeder Messung aufgerufen; speichert höchstens einen Wert pro Minute.
    func record(snapshot s: TemperatureSnapshot, power: PowerReading,
                level: Float, state: UIDevice.BatteryState, thermal: ProcessInfo.ThermalState) {
        guard enabled, isConfigured else { return }
        let now = Date()
        guard now.timeIntervalSince(lastSample) >= Self.sampleInterval - 2 else { return }
        lastSample = now

        func r(_ v: Double?, _ digits: Double = 100) -> Double? {
            guard let v, v.isFinite else { return nil }
            return (v * digits).rounded() / digits
        }
        let stateCode: String? = {
            switch state {
            case .charging: return "c"
            case .full: return "f"
            case .unplugged: return "u"
            default: return nil
            }
        }()
        let kindCode: String? = {
            switch power.kind {
            case .measured: return "m"
            case .estimated: return "e"
            case .paused: return "p"
            case .pending: return nil
            }
        }()
        let inputV = (s.chargerInputV ?? 0) > 0.5 ? s.chargerInputV : ((s.wirelessInputV ?? 0) > 0.5 ? s.wirelessInputV : nil)

        let rec = Record(
            t: Int(now.timeIntervalSince1970),
            b: r(s.batteryC), c: r(s.chargerC), e: r(s.batteryBoardC),
            p: r(s.boardAvgC), m: r(s.pmuAvgC), n: r(s.nandC),
            l: level >= 0 ? Int((level * 100).rounded()) : nil,
            s: stateCode,
            w: r(power.watts),
            k: kindCode,
            v: r(s.batteryVoltageV, 1000), a: r(s.batteryCurrentA, 1000),
            iw: r(s.chargerInputW), iv: r(inputV),
            ct: power.chargeType,
            th: thermal.rawValue
        )
        queue.append(rec)
        if queue.count > Self.maxQueue { queue.removeFirst(queue.count - Self.maxQueue) }
        pending = queue.count
        persist()
        flush()
    }

    /// Schickt die gesammelten Werte (in Paketen) an den Server.
    func flush() {
        guard enabled, isConfigured, !inFlight, !queue.isEmpty else { return }
        inFlight = true
        let batch = Array(queue.prefix(Self.batchSize))
        let lastT = batch.last?.t ?? 0

        struct Body: Encodable { let key: String; let records: [Record] }
        var req = URLRequest(url: Self.endpoint)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONEncoder().encode(Body(key: key, records: batch))

        endBackgroundTask()
        bgTask = UIApplication.shared.beginBackgroundTask(withName: "AkkuTempUpload") { [weak self] in
            MainActor.assumeIsolated { self?.endBackgroundTask() }
        }
        session.dataTask(with: req) { [weak self] data, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let ok = error == nil && status == 200
                && (data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["ok"] as? Bool ?? false)
            let message: String? = ok ? nil : (error?.localizedDescription ?? "Server antwortet mit \(status)")
            Task { @MainActor in
                guard let self else { return }
                self.inFlight = false
                if ok {
                    self.queue.removeAll { $0.t <= lastT }
                    self.pending = self.queue.count
                    self.lastSuccess = Date()
                    self.lastError = nil
                    UserDefaults.standard.set(self.lastSuccess, forKey: "cloudLastSuccess")
                    self.persist()
                    if !self.queue.isEmpty { self.flush() }
                } else {
                    self.lastError = message
                }
                self.endBackgroundTask()
            }
        }.resume()
    }

    private func endBackgroundTask() {
        guard bgTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(bgTask)
        bgTask = .invalid
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(queue) {
            try? data.write(to: queueURL, options: .atomic)
        }
    }
}
