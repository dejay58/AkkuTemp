import Foundation

/// Erklärungen zu den Sensoren im Sensor-Explorer.
/// Apple dokumentiert die privaten Sensoren nicht – die Beschreibungen beruhen auf
/// SMC-Namenskonventionen und Beobachtungen. „vermutlich“ = nicht sicher belegt.
enum SensorCatalog {

    /// Bekannte SMC-Schlüssel
    private static let keys: [String: String] = [
        "TG0B": "Akku-Elektronik (Schutzplatine/Messchip am Akku) – wird beim Laden deutlich wärmer als die Zellen",
        "TG0C": "Akkuzelle – Temperaturfühler des Akku-Messchips",
        "TG0H": "Akkuzelle – Temperaturfühler des Akku-Messchips",
        "TG0V": "Akkuzelle – Temperaturfühler des Akku-Messchips",
        "TQ0j": "Ladechip – Temperatur des Lade-ICs",
        "IQ0B": "Ladestrom in den Akku (A) – beim Entladen 0",
        "VQ0l": "Akkuspannung, gemessen vom Ladechip (V)",
        "VP0u": "Akkuspannung, gemessen vom Power-Management-Chip (V)",
        "VQ0u": "Eingangsspannung am USB-C-Anschluss (V) – 5 V normal, 9 V+ Schnellladen",
        "IQ0u": "Eingangsstrom am USB-C-Anschluss (A)",
        "VQ1u": "Eingangsspannung kabellos (MagSafe/Qi) (V)",
        "IQ1u": "Eingangsstrom kabellos (MagSafe/Qi) (A)"
    ]

    static func describe(name: String, key: String, page: Int, usage: Int) -> String {
        if let known = keys[key] { return known }
        let n = name.lowercased()

        // Nach Produktname
        if n.contains("tcal") { return "Kalibrierwert des Power-Management-Chips – kein echter Messwert" }
        if n.contains("gas gauge") { return "Akku-Messchip (Gas Gauge) – Fühler am Akku" }
        if n.contains("tdie") { return "Power-Management-Chip (PMU) – Temperatur im Chip selbst" }
        if n.contains("tdev") { return "Platine – Temperaturfühler (Thermistor) am Power-Management-Chip" }
        if n.contains("nand") { return "Flash-Speicher (NAND) – Temperatur des Speicherchips" }
        if n.contains("soc") || n.contains("pmgr") { return "Hauptprozessor (SoC) – Temperatur im Prozessor" }
        if n.contains("gpu") { return "Grafikeinheit (GPU) im Prozessor" }
        if n.contains("ane") { return "Neural Engine (KI-Einheit) im Prozessor" }
        if n.contains("isp") { return "Bildsignalprozessor (Kamera-Verarbeitung)" }
        if n.contains("charger") { return "Ladechip (Lade-IC)" }
        if n.contains("batt") { return "Akku" }
        if n.contains("als") || n.contains("ambient") || n.contains("light") { return "Umgebungslichtsensor (Helligkeit) – vermutlich" }
        if n.contains("prox") { return "Näherungssensor (erkennt, ob etwas vor dem Display ist)" }
        if n.contains("accel") { return "Beschleunigungssensor" }
        if n.contains("gyro") { return "Gyroskop (Drehrate)" }
        if n.contains("compass") || n.contains("mag") { return "Magnetometer (Kompass)" }
        if n.contains("pressure") || n.contains("baro") { return "Barometer (Luftdruck)" }
        if n.contains("camera") || n.contains("cam") { return "Kamera-Modul" }
        if n.contains("display") || n.contains("panel") || n.contains("lcd") || n.contains("oled") { return "Display" }
        if n.contains("touch") || n.contains("multitouch") { return "Touchscreen" }
        if n.contains("button") || n.contains("key") { return "Tasten (z. B. Lautstärke, Seitentaste, Aktionstaste)" }
        if n.contains("speaker") || n.contains("amp") || n.contains("audio") { return "Lautsprecher-Verstärker / Audio" }
        if n.contains("wifi") || n.contains("wlan") || n.contains("bt") || n.contains("bluetooth") { return "WLAN-/Bluetooth-Chip" }
        if n.contains("baseband") || n.contains("modem") || n.contains("cell") { return "Mobilfunk-Modem" }
        if n.contains("pmu") { return "Power-Management-Chip (PMU)" }

        // Nach SMC-Schlüssel (1. Buchstabe = Messgröße, 2. = Baugruppe) – Konvention, nicht belegt
        if key.count == 4 {
            let chars = Array(key)
            let quantity: String
            switch chars[0] {
            case "T": quantity = "Temperatur"
            case "V": quantity = "Spannung"
            case "I": quantity = "Strom"
            case "P": quantity = "Leistung"
            default: quantity = "Messwert"
            }
            let part: String
            switch chars[1] {
            case "G": part = "Akku-Messchip"
            case "Q": part = "Ladechip"
            case "P": part = "Power-Management-Chip"
            case "B": part = "Akku"
            case "C": part = "Prozessor"
            case "H": part = "Speicher"
            default: part = "unbekannte Baugruppe"
            }
            return "\(quantity) · \(part) – vermutlich (aus dem Schlüssel abgeleitet)"
        }

        return "Unbekannt – \(pageName(page))"
    }

    /// Name der HID-Usage-Page
    static func pageName(_ page: Int) -> String {
        switch page {
        case 0x01: return "Allgemeine Eingabe"
        case 0x07: return "Tastatur"
        case 0x0B: return "Telefonie"
        case 0x0C: return "Tasten/Medien"
        case 0x0D: return "Touch/Stift"
        case 0x0F: return "Vibration/Haptik"
        case 0x20: return "Sensoren (Standard)"
        case 0x84, 0x85: return "Stromversorgung"
        case 0xff00: return "Apple-Sensoren"
        case 0xff08: return "Apple Strom/Spannung"
        case 0xff00...0xffff: return "Apple (privat)"
        default: return "sonstige"
        }
    }

    /// Wert mit passender Einheit
    static func format(value: Double?, eventType: Int64?, page: Int, usage: Int) -> String {
        guard let v = value else { return "–" }
        switch eventType {
        case 15: return Fmt.temp(v)
        case 25:
            if usage == 2 { return String(format: "%.3f A", v) }
            if usage == 3 { return String(format: "%.3f V", v) }
            if usage == 1 { return String(format: "%.3f W", v) }
            return String(format: "%.3f", v)
        case 12: return String(format: "%.0f (Licht)", v)
        case 14: return String(format: "%.0f (Nähe)", v)
        default: return String(format: "%.3f", v)
        }
    }

    static func eventTypeName(_ type: Int64?) -> String {
        switch type {
        case 15: return "Temperatur"
        case 25: return "Strom/Spannung"
        case 12: return "Umgebungslicht"
        case 14: return "Näherung"
        case 13: return "Beschleunigung"
        case 20: return "Drehrate"
        case 21: return "Kompass"
        case nil: return "kein Wert"
        default: return "Typ \(type ?? 0)"
        }
    }
}
