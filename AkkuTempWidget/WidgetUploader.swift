import Foundation
import UIKit

/// Ersatz-Upload aus dem Widget: Hat die App 10 Min. länger als geplant nichts gesendet
/// (von iOS beendet oder eingefroren), schickt das Widget beim Neuladen selbst einen Messwert.
enum WidgetUploader {
    private static let endpoint = URL(string: "https://ki.dronepix.at/iPhoneAkku/ingest.php")!

    private struct Record: Encodable {
        let t: Int
        let b, c, e, p, m, n: Double?
        let l: Int?
        let s: String?
        let src: String
    }
    private struct Device: Encodable { let id, name, model, app: String }
    private struct Body: Encodable { let key: String; let device: Device; let records: [Record] }

    static func uploadIfAppIsSilent(_ snap: TemperatureSnapshot, done: @escaping () -> Void) {
        guard var cfg = SharedStore.loadUploadConfig(), !cfg.key.isEmpty,
              Date().timeIntervalSince(cfg.lastUpload) > (cfg.uploadInterval ?? 240) + 600 else { done(); return }
        func r(_ v: Double?) -> Double? { v.map { ($0 * 100).rounded() / 100 } }
        UIDevice.current.isBatteryMonitoringEnabled = true
        let level = UIDevice.current.batteryLevel
        let state: String? = {
            switch UIDevice.current.batteryState {
            case .charging: return "c"
            case .full: return "f"
            case .unplugged: return "u"
            default: return nil
            }
        }()
        let rec = Record(t: Int(Date().timeIntervalSince1970),
                         b: r(snap.batteryC), c: r(snap.chargerC), e: r(snap.batteryBoardC),
                         p: r(snap.boardAvgC), m: r(snap.pmuAvgC), n: r(snap.nandC),
                         l: level >= 0 ? Int((level * 100).rounded()) : nil, s: state, src: "w")
        var req = URLRequest(url: endpoint, timeoutInterval: 12)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONEncoder().encode(Body(key: cfg.key,
                                                      device: Device(id: cfg.id, name: cfg.name, model: cfg.model, app: cfg.app),
                                                      records: [rec]))
        URLSession.shared.dataTask(with: req) { _, response, error in
            if error == nil, (response as? HTTPURLResponse)?.statusCode == 200 {
                cfg.lastUpload = Date()
                SharedStore.saveUploadConfig(cfg)
            }
            done()
        }.resume()
    }
}
