import Foundation
import SwiftUI

// MARK: - Messwert

/// Ein ausgewerteter Messzeitpunkt. Wird zwischen App, Widget und Live-Aktivität geteilt.
struct TemperatureSnapshot: Codable, Equatable, Hashable {
    var date: Date
    /// Akkutemperatur (Median der „gas gauge battery“-Sensoren) in °C
    var batteryC: Double?
    /// Temperatur des Ladechips (SMC-Key TQ0j) in °C
    var chargerC: Double?
    /// Heißester plausibler Sensor im Gerät in °C
    var hottestC: Double?
    /// Name des heißesten Sensors
    var hottestName: String?
    /// Wie viele Akku-Sensoren in den Median eingeflossen sind
    var batterySensorCount: Int
    /// Anzahl aller Temperatursensoren
    var temperatureSensorCount: Int

    // Ab Version 1.3 (optional, damit ältere gespeicherte Werte lesbar bleiben)
    /// Niedrigster / höchster Akkusensor (Wert + SMC-Key)
    var batteryMinC: Double? = nil
    var batteryMinKey: String? = nil
    var batteryMaxC: Double? = nil
    var batteryMaxKey: String? = nil
    /// Platine: „PMU tdev“-Fühler (höchster / niedrigster Wert, Anzahl)
    var boardMaxC: Double? = nil
    var boardMinC: Double? = nil
    var boardCount: Int? = nil
    /// Power-Management-Chip: „PMU tdie“-Fühler (höchster / niedrigster Wert, Anzahl)
    var pmuMaxC: Double? = nil
    var pmuMinC: Double? = nil
    var pmuCount: Int? = nil
    /// Speicher: „NAND“-Fühler (höchster Wert)
    var nandC: Double? = nil
}

enum SensorAnalysis {

    /// Wertet die Rohdaten der HID-Sensoren aus.
    static func snapshot(from readings: [HIDSensors.Reading], date: Date = Date()) -> TemperatureSnapshot {
        let temps = readings.filter { $0.isTemperature && (-30...150).contains($0.value) }

        // 1) Bevorzugt: die "gas gauge battery"-Sensoren (Akku-Messchip). iOS 27 veröffentlicht
        //    jeden Key doppelt, daher pro Key nur einen Wert nehmen.
        var batteryValues = dedupe(temps.filter { $0.name.lowercased().contains("gas gauge") })
        // 2) Fallback für andere Modelle: alles, was "batt" im Namen trägt
        if batteryValues.isEmpty {
            batteryValues = dedupe(temps.filter { $0.name.lowercased().contains("batt") })
        }
        batteryValues = batteryValues.filter { (-20...80).contains($0) }

        let charger = temps.first { $0.key == "TQ0j" }?.value

        // "PMU tcal" ist ein konstanter Kalibrierwert, kein echter Messwert
        let real = temps.filter { !$0.name.lowercased().contains("tcal") && $0.value < 130 }
        let hottest = real.max { $0.value < $1.value }

        var snap = TemperatureSnapshot(
            date: date,
            batteryC: median(batteryValues),
            chargerC: charger,
            hottestC: hottest?.value,
            hottestName: hottest.map { $0.key.isEmpty ? $0.name : "\($0.name) (\($0.key))" },
            batterySensorCount: batteryValues.count,
            temperatureSensorCount: temps.count
        )

        // Niedrigster und höchster einzelner Akkusensor (mit SMC-Key)
        var batteryKeyed = keyed(temps.filter { $0.name.lowercased().contains("gas gauge") })
        if batteryKeyed.isEmpty {
            batteryKeyed = keyed(temps.filter { $0.name.lowercased().contains("batt") })
        }
        batteryKeyed = batteryKeyed.filter { (-20...80).contains($0.value) }
        if let lo = batteryKeyed.min(by: { $0.value < $1.value }),
           let hi = batteryKeyed.max(by: { $0.value < $1.value }) {
            snap.batteryMinC = lo.value
            snap.batteryMinKey = lo.key
            snap.batteryMaxC = hi.value
            snap.batteryMaxKey = hi.key
        }

        // Baugruppen
        let board = keyed(real.filter { $0.name.lowercased().contains("tdev") }).map(\.value)
        snap.boardMaxC = board.max()
        snap.boardMinC = board.min()
        snap.boardCount = board.count

        let pmu = keyed(real.filter { $0.name.lowercased().contains("tdie") }).map(\.value)
        snap.pmuMaxC = pmu.max()
        snap.pmuMinC = pmu.min()
        snap.pmuCount = pmu.count

        snap.nandC = keyed(real.filter { $0.name.lowercased().contains("nand") }).map(\.value).max()

        return snap
    }

    /// Ein Wert pro SMC-Key (iOS 27 veröffentlicht Keys doppelt), sortiert nach Key.
    private static func keyed(_ readings: [HIDSensors.Reading]) -> [(key: String, value: Double)] {
        var seen = Set<String>()
        var result: [(key: String, value: Double)] = []
        for r in readings {
            let k = r.key.isEmpty ? "\(r.name)#\(r.index)" : r.key
            if seen.insert(k).inserted { result.append((key: r.key.isEmpty ? r.name : r.key, value: r.value)) }
        }
        return result.sorted { $0.key < $1.key }
    }

    /// Liest die Sensoren jetzt aus. `nil`, wenn keine Sensoren verfügbar sind.
    static func readNow() -> (snapshot: TemperatureSnapshot, readings: [HIDSensors.Reading])? {
        guard let hid = HIDSensors.shared else { return nil }
        let readings = hid.read()
        guard readings.contains(where: { $0.isTemperature }) else { return nil }
        return (snapshot(from: readings), readings)
    }

    private static func dedupe(_ readings: [HIDSensors.Reading]) -> [Double] {
        var byKey: [String: Double] = [:]
        var unkeyed: [Double] = []
        for r in readings {
            if r.key.isEmpty { unkeyed.append(r.value) }
            else if byKey[r.key] == nil { byKey[r.key] = r.value }
        }
        return Array(byKey.values) + unkeyed
    }

    static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let s = values.sorted()
        let mid = s.count / 2
        return s.count.isMultiple(of: 2) ? (s[mid - 1] + s[mid]) / 2 : s[mid]
    }
}

// MARK: - Ladezyklen / Akkuzustand (aus Analytics-Datei)

struct CycleInfo: Codable, Equatable {
    var cycleCount: Int?
    var maximumCapacityPercent: Int?
    var nominalChargeCapacity: Int?
    var rawMaxCapacity: Int?
    var averageTemperatureC: Double?
    var maximumTemperatureC: Double?
    var minimumTemperatureC: Double?
    var dailyMinSoc: Int?
    var dailyMaxSoc: Int?
    var osVersion: String?
    var fileTimestamp: String?
    var fileName: String
    var importedAt: Date

    var looksLikeWatch: Bool {
        (osVersion ?? "").lowercased().contains("watch")
    }
}

// MARK: - Auswahl-Optionen für Picker

struct LabeledOption<V: Hashable>: Hashable, Identifiable {
    let label: String
    let value: V
    var id: V { value }
}

// MARK: - Formatierung & Farben

enum Fmt {
    static func temp(_ c: Double?, decimals: Int = 1) -> String {
        guard let c else { return "–" }
        return c.formatted(.number.precision(.fractionLength(decimals))) + " °C"
    }

    /// Kurzform für Dynamic Island / Sperrbildschirm, z. B. "31,4°"
    static func short(_ c: Double?, decimals: Int = 1) -> String {
        guard let c else { return "–" }
        return c.formatted(.number.precision(.fractionLength(decimals))) + "°"
    }

    static func color(_ c: Double?) -> Color {
        guard let c else { return .secondary }
        switch c {
        case ..<15: return .cyan
        case ..<35: return .green
        case ..<38: return .yellow
        case ..<42: return .orange
        default: return .red
        }
    }

    static func verdict(_ c: Double?) -> String {
        guard let c else { return "Kein Messwert" }
        switch c {
        case ..<0: return "Sehr kalt – Laden vermeiden"
        case ..<15: return "Kühl"
        case ..<35: return "Optimal"
        case ..<38: return "Warm"
        case ..<42: return "Heiß – Akku wird belastet"
        default: return "Sehr heiß – abkühlen lassen!"
        }
    }
}

// MARK: - Gemeinsamer Speicher (Keychain-Gruppe von App + Widget)

/// App und Widget teilen sich die Daten über eine gemeinsame Keychain-Zugriffsgruppe.
/// Das funktioniert ohne App Group im Developer-Portal, weil jedes Provisioning-Profil
/// automatisch `TEAMID.*` als Keychain-Gruppe erlaubt.
enum SharedStore {
    private static let service = "akkutemp.shared"

    private static var group: String? {
        guard let g = Bundle.main.object(forInfoDictionaryKey: "AKKeychainGroup") as? String,
              !g.isEmpty, !g.contains("$(") else { return nil }
        return g
    }

    static func saveSnapshot(_ s: TemperatureSnapshot) { save(s, account: "snapshot") }
    static func loadSnapshot() -> TemperatureSnapshot? { load(account: "snapshot") }
    static func saveCycles(_ c: CycleInfo) { save(c, account: "cycles") }
    static func loadCycles() -> CycleInfo? { load(account: "cycles") }

    private static func baseQuery(account: String) -> [String: Any] {
        var q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        if let group { q[kSecAttrAccessGroup as String] = group }
        return q
    }

    private static func save<T: Encodable>(_ value: T, account: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        let query = baseQuery(account: account)
        let update: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        let status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            add.merge(update) { $1 }
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    private static func load<T: Decodable>(account: String) -> T? {
        var query = baseQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
}
