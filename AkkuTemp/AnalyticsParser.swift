import Foundation

/// Liest Ladezyklen & Akkuzustand aus den täglichen iOS-Analysedateien
/// (Einstellungen › Datenschutz & Sicherheit › Analyse & Verbesserungen › Analysedaten ›
/// „Analytics-JJJJ-MM-TT-….ips.ca.synced“).
///
/// Aufbau: Zeile 1 ist ein JSON-Header (os_version, timestamp), danach folgt pro Zeile ein
/// JSON-Objekt. Die Akkuwerte stehen in einem `message`-Objekt mit Schlüsseln wie
/// `last_value_CycleCount`, `last_value_MaximumCapacityPercent` usw.
enum AnalyticsParser {

    enum ParseError: LocalizedError {
        case noBatteryData
        var errorDescription: String? {
            "In dieser Datei wurden keine Akkudaten gefunden. Nimm die neueste Datei, die mit „Analytics-“ beginnt (nicht „log-…“ oder Dateien der Apple Watch)."
        }
    }

    static func parse(data: Data, fileName: String) throws -> CycleInfo {
        let text = String(decoding: data, as: UTF8.self)
        return try parse(text: text, fileName: fileName)
    }

    static func parse(text: String, fileName: String) throws -> CycleInfo {
        var osVersion: String?
        var timestamp: String?
        var bestMessage: [String: Any]?

        let lines = text.split(whereSeparator: \.isNewline)
        for (idx, line) in lines.enumerated() {
            guard line.first == "{" else { continue }
            let isBatteryLine = line.contains("last_value_CycleCount")
            guard idx == 0 || isBatteryLine else { continue }
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
            if idx == 0 {
                osVersion = obj["os_version"] as? String
                timestamp = obj["timestamp"] as? String
            }
            if isBatteryLine {
                let message = (obj["message"] as? [String: Any]) ?? obj
                if message["last_value_CycleCount"] != nil { bestMessage = message }
            }
        }

        var info = CycleInfo(fileName: fileName, importedAt: Date())
        info.osVersion = osVersion
        info.fileTimestamp = timestamp

        if let m = bestMessage {
            info.cycleCount = int(m["last_value_CycleCount"])
            info.maximumCapacityPercent = int(m["last_value_MaximumCapacityPercent"])
            info.nominalChargeCapacity = int(m["last_value_NominalChargeCapacity"])
            info.rawMaxCapacity = int(m["last_value_AppleRawMaxCapacity"])
            info.averageTemperatureC = double(m["last_value_AverageTemperature"])
            // Min/Max werden in Zehntel-Grad gespeichert (448 = 44,8 °C)
            info.maximumTemperatureC = double(m["last_value_MaximumTemperature"]).map { $0 / 10 }
            info.minimumTemperatureC = double(m["last_value_MinimumTemperature"]).map { $0 / 10 }
            info.dailyMinSoc = int(m["last_value_DailyMinSoc"])
            info.dailyMaxSoc = int(m["last_value_DailyMaxSoc"])
        } else {
            // Fallback: Text ohne gültiges JSON (z. B. kopierter Ausschnitt) – per Regex suchen
            info.cycleCount = regexInt("last_value_CycleCount", in: text)
            info.maximumCapacityPercent = regexInt("last_value_MaximumCapacityPercent", in: text)
            info.nominalChargeCapacity = regexInt("last_value_NominalChargeCapacity", in: text)
            info.rawMaxCapacity = regexInt("last_value_AppleRawMaxCapacity", in: text)
            info.averageTemperatureC = regexInt("last_value_AverageTemperature", in: text).map(Double.init)
            info.maximumTemperatureC = regexInt("last_value_MaximumTemperature", in: text).map { Double($0) / 10 }
            info.minimumTemperatureC = regexInt("last_value_MinimumTemperature", in: text).map { Double($0) / 10 }
        }

        guard info.cycleCount != nil || info.maximumCapacityPercent != nil else {
            throw ParseError.noBatteryData
        }
        return info
    }

    private static func int(_ v: Any?) -> Int? {
        if let n = v as? NSNumber { return n.intValue }
        if let s = v as? String { return Int(s) }
        return nil
    }

    private static func double(_ v: Any?) -> Double? {
        if let n = v as? NSNumber { return n.doubleValue }
        if let s = v as? String { return Double(s) }
        return nil
    }

    /// Letztes Vorkommen von "key":123 bzw. key=123
    private static func regexInt(_ key: String, in text: String) -> Int? {
        let pattern = "\"?\(key)\"?\\s*[:=]\\s*(-?\\d+)"
        guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = re.matches(in: text, range: range).last,
              let r = Range(match.range(at: 1), in: text) else { return nil }
        return Int(text[r])
    }
}
