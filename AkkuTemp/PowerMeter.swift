import Foundation
import UIKit

/// Lade- bzw. Entladeleistung des Akkus in Watt (+ = laden, − = entladen).
///
/// • Laden: echte Messung – Ladestrom in den Akku (Sensor „Charger IQ0B“, A) × Akkuspannung
///   („Charger VQ0l“ bzw. „PMU VP0u“, V). So macht es auch ChargeSpeed.
/// • Entladen: iOS gibt keinen Entladestrom frei (IQ0B zeigt dann 0). Die Leistung wird daher aus
///   dem Rückgang des Akkustands über die Zeit und der Akkukapazität (Wh) geschätzt.
struct PowerReading: Equatable {
    enum Kind: Equatable {
        case measured      // Sensorwert
        case estimated     // aus Akkustand-Verlauf geschätzt
        case paused        // angesteckt, aber es fließt kein Ladestrom (voll / Laden pausiert)
        case pending       // Schätzung läuft noch an
    }
    var watts: Double?
    var kind: Kind
    var detail: String
    /// z. B. „Schnellladen · 9,0 V“ (nur angesteckt und wenn die Eingangsspannung bekannt ist)
    var chargeType: String? = nil
    /// Anteil der Netzteil-Leistung, der im Akku ankommt (0…1)
    var efficiency: Double? = nil
    /// Höchste gemessene Ladeleistung seit dem Anstecken (W)
    var peakWatts: Double? = nil
    /// Leistung, die das Netzteil gerade liefert (W)
    var inputWatts: Double? = nil
    /// Erkannte Netzteil-Klasse (W) – Untergrenze aus der höchsten gemessenen Eingangsleistung
    var adapterWatts: Double? = nil
    var wireless = false
}

/// Merkt sich, wann sich der Akkustand (in %) geändert hat, und berechnet daraus die Leistung.
struct LevelRateEstimator {
    private var lastPct: Int?
    private var lastCharging: Bool?
    private var edges: [(date: Date, pct: Int)] = []
    /// Zeitfenster für die Mittelung
    private let window: TimeInterval = 30 * 60

    mutating func add(level: Float, charging: Bool, date: Date = Date()) {
        guard level >= 0 else { return }
        let pct = Int((level * 100).rounded())
        if charging != lastCharging {
            // Wechsel zwischen Laden und Entladen → neu anfangen
            edges.removeAll()
            lastCharging = charging
            lastPct = pct
            return
        }
        if let last = lastPct, pct != last {
            edges.append((date, pct))
            // Alte Wechsel verwerfen, aber mindestens 3 behalten
            while edges.count > 3, let first = edges.first, date.timeIntervalSince(first.date) > window {
                edges.removeFirst()
            }
        }
        lastPct = pct
    }

    /// Geschätzte Leistung in W (negativ = entladen) und Mittelungsdauer in Minuten.
    func estimate(capacityWh: Double, now: Date = Date()) -> (watts: Double, minutes: Double)? {
        guard edges.count >= 2, let first = edges.first, let last = edges.last else { return nil }
        let span = last.date.timeIntervalSince(first.date)
        guard span >= 60 else { return nil }
        let deltaPct = Double(last.pct - first.pct)
        var watts = deltaPct / 100 * capacityWh / (span / 3600)
        // Seit dem letzten Wechsel länger nichts passiert → Verbrauch ist gesunken; obere Grenze nehmen
        let sinceLast = now.timeIntervalSince(last.date)
        let perStep = span / Double(edges.count - 1)
        if sinceLast > perStep {
            let bound = 1.0 / 100 * capacityWh / (sinceLast / 3600)
            if abs(watts) > bound { watts = watts < 0 ? -bound : bound }
        }
        return (watts, (span + max(0, sinceLast)) / 60)
    }

    var hasStarted: Bool { lastPct != nil }
}

enum PowerMeter {

    /// Akkukapazität in Wh: bevorzugt aus der importierten Analysedatei, sonst Modelltabelle.
    /// Nennspannung eines iPhone-Akkus (V)
    static let nominalVoltage = 3.85

    static func capacityWh(cycles: CycleInfo?) -> Double {
        if let mAh = cycles?.nominalChargeCapacity, mAh > 500, !(cycles?.looksLikeWatch ?? false) {
            return Double(mAh) / 1000 * nominalVoltage
        }
        return Double(designCapacity_mAh) / 1000 * nominalVoltage
    }

    /// Nennkapazität nach Modell (mAh). Unbekannte Modelle: 3600 mAh.
    static let designCapacity_mAh: Int = {
        let table: [String: Int] = [
            "iPhone14,4": 2406, "iPhone14,5": 3227, "iPhone14,2": 3095, "iPhone14,3": 4352, "iPhone14,6": 2018,
            "iPhone14,7": 3279, "iPhone14,8": 4325, "iPhone15,2": 3200, "iPhone15,3": 4323,
            "iPhone15,4": 3349, "iPhone15,5": 4383, "iPhone16,1": 3274, "iPhone16,2": 4422,
            "iPhone17,3": 3561, "iPhone17,4": 4674, "iPhone17,1": 3582, "iPhone17,2": 4685,
            "iPhone17,5": 3961
        ]
        return table[modelIdentifier] ?? 3600
    }()

    static let modelIdentifier: String = {
        var size = 0
        sysctlbyname("hw.machine", nil, &size, nil, 0)
        var buffer = [CChar](repeating: 0, count: max(size, 1))
        sysctlbyname("hw.machine", &buffer, &size, nil, 0)
        return String(cString: buffer)
    }()

    /// Ladeart aus der Eingangsspannung: 5 V = normales USB-Laden, ab ca. 7 V = Schnellladen (USB Power Delivery)
    static func chargeType(_ s: TemperatureSnapshot?) -> String? {
        if let v = s?.chargerInputV {
            let volts = v.formatted(.number.precision(.fractionLength(1))) + " V"
            return v >= 6.5 ? "Schnellladen · \(volts)" : "Normal laden · \(volts)"
        }
        if let v = s?.wirelessInputV {
            return "Kabellos (MagSafe/Qi) · " + v.formatted(.number.precision(.fractionLength(1))) + " V"
        }
        return nil
    }

    /// Übliche Netzteil-Größen in Watt
    private static let adapterClasses: [Double] = [5, 10, 12, 15, 18, 20, 25, 30, 35, 45, 60, 65, 70, 96, 100, 140]

    /// Netzteil-Klasse aus der höchsten gemessenen Eingangsleistung (und der ausgehandelten Spannung).
    /// Ein Netzteil kann mindestens so viel, wie das iPhone schon gezogen hat – das iPhone nimmt aber
    /// bei vollem/warmem Akku weniger, daher ist der Wert eine Untergrenze.
    static func adapterClass(peakInputW: Double?, inputV: Double?) -> Double? {
        var floor: Double = 0
        if let p = peakInputW, p > 1 { floor = p / 1.04 }        // ~4 % Messtoleranz
        if let v = inputV, v >= 8.5 { floor = max(floor, 18) }   // USB-PD mit 9 V ⇒ mind. 18 W
        guard floor > 0 else { return nil }
        return adapterClasses.first { $0 >= floor } ?? (floor.rounded())
    }

    static func reading(snapshot s: TemperatureSnapshot?,
                        state: UIDevice.BatteryState,
                        estimator: LevelRateEstimator,
                        cycles: CycleInfo?) -> PowerReading {
        let pluggedIn = (state == .charging || state == .full)
        let capacity = capacityWh(cycles: cycles)

        if pluggedIn {
            let type = chargeType(s)
            if let i = s?.batteryCurrentA, let v = s?.batteryVoltageV, v > 2 {
                let w = i * v
                let input = ""
                if abs(i) < 0.03 {
                    return PowerReading(watts: 0, kind: .paused,
                                        detail: (state == .full ? "Akku voll" : "Laden pausiert") + input,
                                        chargeType: type)
                }
                var efficiency: Double? = nil
                if let inW = s?.chargerInputW, inW > 1, w > 0 {
                    efficiency = min(1, w / inW)
                }
                return PowerReading(watts: w, kind: .measured,
                                    detail: String(format: "Messung · %.2f A × %.2f V", locale: Locale(identifier: "de_DE"), i, v) + input,
                                    chargeType: type,
                                    efficiency: efficiency)
            }
            if let e = estimator.estimate(capacityWh: capacity) {
                return PowerReading(watts: e.watts, kind: .estimated,
                                    detail: "geschätzt · Ø \(Int(e.minutes.rounded())) Min.",
                                    chargeType: type)
            }
            return PowerReading(watts: nil, kind: .pending, detail: "wird ermittelt …", chargeType: type)
        }

        // Entladen: falls ein Gerät doch einen negativen Strom meldet, diesen nehmen
        if let i = s?.batteryCurrentA, i < -0.03, let v = s?.batteryVoltageV, v > 2 {
            return PowerReading(watts: i * v, kind: .measured,
                                detail: String(format: "Messung · %.2f A × %.2f V", locale: Locale(identifier: "de_DE"), i, v))
        }
        if let e = estimator.estimate(capacityWh: capacity) {
            return PowerReading(watts: e.watts, kind: .estimated,
                                detail: "geschätzt aus Akkustand · Ø \(Int(e.minutes.rounded())) Min.")
        }
        return PowerReading(watts: nil, kind: .pending,
                            detail: "wird ermittelt (braucht 2 % Akku-Rückgang) …")
    }
}
