import Foundation
import UIKit
import Network

/// Speichert einen Messwert pro Minute und schickt die gesammelten Werte gebündelt
/// auf ki.dronepix.at/iPhoneAkku: über WLAN alle 5 Min., über Mobilfunk alle 30 Min.,
/// im Stromsparmodus alle 60 Min. Ohne Netz werden die Werte gesammelt (max. 3 Tage).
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
        var ac: Double?
        var cy: Double?
        var la: Double?
        var th: Int?
        var lp: Int? = nil
        var cw: Double? = nil
        var soh: Int? = nil
    }

    /// Name, unter dem das Gerät auf der Webseite erscheint
    @Published var deviceName: String = UserDefaults.standard.string(forKey: "deviceName") ?? "" {
        didSet { UserDefaults.standard.set(deviceName, forKey: "deviceName") }
    }
    var effectiveName: String {
        let n = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        return n.isEmpty ? Self.modelName : String(n.prefix(40))
    }
    /// Feste Kennung dieses iPhones für die Webseite
    /// Liegt zusätzlich im Schlüsselbund – bleibt so auch nach Löschen und Neuinstallieren der App gleich.
    let deviceID: String = {
        if let id = DeviceIDKeychain.read() {
            if UserDefaults.standard.string(forKey: "deviceID") != id { UserDefaults.standard.set(id, forKey: "deviceID") }
            return id
        }
        let id = UserDefaults.standard.string(forKey: "deviceID")
            ?? (UIDevice.current.identifierForVendor ?? UUID()).uuidString
        UserDefaults.standard.set(id, forKey: "deviceID")
        DeviceIDKeychain.save(id)
        return id
    }()

    static let modelName: String = {
        let names = [
            "iPhone11,2": "iPhone XS", "iPhone11,4": "iPhone XS Max", "iPhone11,6": "iPhone XS Max", "iPhone11,8": "iPhone XR",
            "iPhone12,1": "iPhone 11", "iPhone12,3": "iPhone 11 Pro", "iPhone12,5": "iPhone 11 Pro Max", "iPhone12,8": "iPhone SE (2. Gen.)",
            "iPhone13,1": "iPhone 12 mini", "iPhone13,2": "iPhone 12", "iPhone13,3": "iPhone 12 Pro", "iPhone13,4": "iPhone 12 Pro Max",
            "iPhone14,4": "iPhone 13 mini", "iPhone14,5": "iPhone 13", "iPhone14,2": "iPhone 13 Pro", "iPhone14,3": "iPhone 13 Pro Max",
            "iPhone14,6": "iPhone SE (3. Gen.)", "iPhone14,7": "iPhone 14", "iPhone14,8": "iPhone 14 Plus",
            "iPhone15,2": "iPhone 14 Pro", "iPhone15,3": "iPhone 14 Pro Max", "iPhone15,4": "iPhone 15", "iPhone15,5": "iPhone 15 Plus",
            "iPhone16,1": "iPhone 15 Pro", "iPhone16,2": "iPhone 15 Pro Max",
            "iPhone17,3": "iPhone 16", "iPhone17,4": "iPhone 16 Plus", "iPhone17,1": "iPhone 16 Pro", "iPhone17,2": "iPhone 16 Pro Max",
            "iPhone17,5": "iPhone 16e",
            "iPhone18,3": "iPhone 17", "iPhone18,1": "iPhone 17 Pro", "iPhone18,2": "iPhone 17 Pro Max", "iPhone18,4": "iPhone Air"
        ]
        return names[PowerMeter.modelIdentifier] ?? PowerMeter.modelIdentifier
    }()

    /// APNs-Gerätetoken (für stille Push-Mitteilungen vom Server)
    @Published var pushToken: String? = UserDefaults.standard.string(forKey: "pushToken") {
        didSet { UserDefaults.standard.set(pushToken, forKey: "pushToken") }
    }
    @Published var pushError: String?

    @Published private(set) var lastSuccess: Date? = UserDefaults.standard.object(forKey: "cloudLastSuccess") as? Date
    @Published private(set) var lastError: String?
    @Published private(set) var pending = 0

    /// Aktuelles Netz (WLAN/LAN = nicht „teuer“)
    @Published private(set) var onWiFi = false
    private let pathMonitor = NWPathMonitor()
    private var lastAttempt: Date = .distantPast
    private var lastPlanned: TimeInterval = 300

    /// Aktueller Messtakt der App – gesendet wird höchstens bei einer Messung
    var measureInterval: TimeInterval = 60 {
        didSet { if measureInterval != oldValue { planChanged() } }
    }
    /// Abstand, den der Server-Wächter erwarten soll (Upload-Takt, mindestens Messtakt + Toleranz)
    private var serverInterval: TimeInterval { max(uploadInterval, measureInterval * 1.25) }

    /// Geplanter Abstand zwischen zwei Uploads
    var uploadInterval: TimeInterval {
        if ProcessInfo.processInfo.isLowPowerModeEnabled { return 3600 }
        return onWiFi ? 300 : 1800
    }
    var uploadIntervalText: String {
        let why = ProcessInfo.processInfo.isLowPowerModeEnabled ? "Stromsparmodus" : (onWiFi ? "WLAN" : "Mobilfunk")
        return "alle \(Int(uploadInterval / 60)) Min. · \(why)"
    }

    private var queue: [Record] = []
    private var queueBlocked = false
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
        let file = SafeFile.read(queueURL)
        queueBlocked = file.locked
        if let data = file.data,
           let saved = try? JSONDecoder().decode([Record].self, from: data) {
            queue = saved
        }
        pending = queue.count
        lastAttempt = lastSuccess ?? .distantPast
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let wifi = path.status == .satisfied && !path.isExpensive
            Task { @MainActor in self?.networkChanged(wifi: wifi) }
        }
        pathMonitor.start(queue: DispatchQueue(label: "akkutemp.path"))
        NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.planChanged() }
        }
    }

    private func networkChanged(wifi: Bool) {
        guard wifi != onWiFi else { return }
        onWiFi = wifi
        planChanged()
    }

    /// Wird der Abstand länger (z. B. WLAN → Mobilfunk), einmal sofort senden,
    /// damit der Server-Wächter den neuen Takt kennt und keine Fehlalarme schickt.
    private func planChanged() {
        let planned = serverInterval
        if planned > lastPlanned, !queue.isEmpty { flush() }
        lastPlanned = planned
    }

    private func flushIfDue() {
        if Date().timeIntervalSince(lastAttempt) >= uploadInterval - 20 { flush() }
    }

    /// Wird bei jeder Messung aufgerufen; speichert höchstens einen Wert pro Minute.
    func record(snapshot s: TemperatureSnapshot, power: PowerReading,
                level: Float, state: UIDevice.BatteryState, thermal: ProcessInfo.ThermalState,
                capacityWh: Double? = nil, soh: Int? = nil, cycles: Double?, lifetimeAvg: Double?) {
        guard isConfigured else { return }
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
            ac: power.adapterWatts,
            cy: r(cycles, 10),
            la: r(lifetimeAvg),
            th: thermal.rawValue,
            lp: ProcessInfo.processInfo.isLowPowerModeEnabled ? 1 : nil,
            cw: r(capacityWh),
            soh: soh
        )
        queue.append(rec)
        if queue.count > Self.maxQueue { queue.removeFirst(queue.count - Self.maxQueue) }
        pending = queue.count
        persist()
        flushIfDue()
    }

    /// Schickt die gesammelten Werte (in Paketen) an den Server.
    func flush() {
        guard isConfigured, !inFlight, !queue.isEmpty else { return }
        inFlight = true
        lastAttempt = Date()
        lastPlanned = serverInterval
        let planned = Int(serverInterval)
        let batch = Array(queue.prefix(Self.batchSize))
        let lastT = batch.last?.t ?? 0

        struct Device: Encodable { let id: String; let name: String; let model: String; let app: String; let push: String?; let br: String; let ui: Int; let lim: Int }
        struct Body: Encodable { let key: String; let device: Device; let records: [Record]; let ev: [DiagLog.Event]; let stats: TempStats.Export }
        let events = DiagLog.shared.pending()
        let app = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
        var req = URLRequest(url: Self.endpoint)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONEncoder().encode(Body(key: key,
                                                         device: Device(id: deviceID, name: effectiveName,
                                                                        model: PowerMeter.modelIdentifier, app: app,
                                                                        push: pushToken,
                                                                        br: DiagLog.backgroundRefreshText,
                                                                        ui: planned,
                                                                        lim: OpenReminder.limited ? 1 : 0),
                                                         records: batch, ev: events, stats: TempStats.shared.export()))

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
                    DiagLog.shared.markSent(events.count)
                    SharedStore.saveUploadConfig(.init(id: self.deviceID, name: self.effectiveName,
                                                       model: PowerMeter.modelIdentifier, app: app,
                                                       key: self.key, lastUpload: Date(),
                                                       uploadInterval: Double(planned)))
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
        guard !queueBlocked else { return }
        if let data = try? JSONEncoder().encode(queue) {
            try? data.write(to: queueURL, options: .atomic)
        }
    }
}
