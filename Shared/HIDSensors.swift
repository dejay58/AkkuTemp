// Adaptiert aus ChargeSpeed / ios-charging-monitor von Greg Wilson (MIT-Lizenz),
// https://github.com/gregsramblings/ios-charging-monitor – siehe THIRD_PARTY_NOTICES.md
//
// Liest Apples Temperatur- (und Strom-)Sensoren über die private API `IOHIDEventSystemClient`.
// Eine App in der Sandbox darf genau EINEN Client pro Prozess erzeugen; ein zweiter liefert NaN.
// Deshalb gibt es pro Prozess (App bzw. Widget) genau eine Instanz: `HIDSensors.shared`.

import Foundation

final class HIDSensors {

    struct Reading: Identifiable, Hashable, Codable {
        var id: String { "\(key)-\(name)-\(index)" }
        let index: Int
        /// Produktname des Sensors, z. B. "gas gauge battery"
        let name: String
        /// SMC-Schlüssel aus der LocationID, z. B. "TG0B". Leer, wenn nicht vorhanden.
        let key: String
        /// HID-Usage: 2 = Strom (A), 3 = Spannung (V), 5 = Temperatur (°C)
        let usage: Int
        let value: Double

        var isTemperature: Bool { usage == 5 }
    }

    /// Eine Instanz pro Prozess. `nil`, wenn IOKit / die Sensoren nicht verfügbar sind.
    static let shared: HIDSensors? = HIDSensors()

    private typealias CreateFn = @convention(c) (CFAllocator?) -> Unmanaged<CFTypeRef>?
    private typealias SetMatchingFn = @convention(c) (CFTypeRef, CFDictionary) -> Void
    private typealias CopyServicesFn = @convention(c) (CFTypeRef) -> Unmanaged<CFArray>?
    private typealias CopyPropertyFn = @convention(c) (CFTypeRef, CFString) -> Unmanaged<CFTypeRef>?
    private typealias CopyEventFn = @convention(c) (CFTypeRef, Int64, Int32, Int64) -> Unmanaged<CFTypeRef>?
    private typealias GetFloatFn = @convention(c) (CFTypeRef, Int32) -> Double

    private static let powerEventType: Int64 = 25        // kIOHIDEventTypePower
    private static let temperatureEventType: Int64 = 15  // kIOHIDEventTypeTemperature

    private struct Service {
        let ref: CFTypeRef
        let name: String
        let key: String
        let usage: Int
        let eventType: Int64
    }

    private let lock = NSLock()
    private let client: CFTypeRef
    private let setMatching: SetMatchingFn
    private let copyServices: CopyServicesFn
    private let copyProperty: CopyPropertyFn
    private let copyEvent: CopyEventFn
    private let getFloat: GetFloatFn
    private var services: [Service] = []

    private init?() {
        guard let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW) else { return nil }
        func sym<T>(_ name: String, _ type: T.Type) -> T? {
            guard let p = dlsym(handle, name) else { return nil }
            return unsafeBitCast(p, to: type)
        }
        guard let create = sym("IOHIDEventSystemClientCreate", CreateFn.self),
              let setMatching = sym("IOHIDEventSystemClientSetMatching", SetMatchingFn.self),
              let copyServices = sym("IOHIDEventSystemClientCopyServices", CopyServicesFn.self),
              let copyProperty = sym("IOHIDServiceClientCopyProperty", CopyPropertyFn.self),
              let copyEvent = sym("IOHIDServiceClientCopyEvent", CopyEventFn.self),
              let getFloat = sym("IOHIDEventGetFloatValue", GetFloatFn.self),
              let client = create(kCFAllocatorDefault)?.takeRetainedValue()
        else { return nil }
        self.client = client
        self.setMatching = setMatching
        self.copyServices = copyServices
        self.copyProperty = copyProperty
        self.copyEvent = copyEvent
        self.getFloat = getFloat
        rescanLocked()
    }

    /// Sensoren neu suchen (z. B. wenn bisher keine gefunden wurden).
    func rescan() {
        lock.lock(); defer { lock.unlock() }
        rescanLocked()
    }

    var serviceCount: Int {
        lock.lock(); defer { lock.unlock() }
        return services.count
    }

    private func rescanLocked() {
        var found: [Service] = []
        // Temperatursensoren: Usage-Page 0xff00, Usage 5
        found += discover(matching: ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5],
                          eventType: Self.temperatureEventType)
        // Strom/Spannung: Usage-Page 0xff08 (2 = A, 3 = V)
        found += discover(matching: ["PrimaryUsagePage": 0xff08],
                          eventType: Self.powerEventType)
        services = found
    }

    private func discover(matching: [String: Any], eventType: Int64) -> [Service] {
        setMatching(client, matching as CFDictionary)
        let refs = copyServices(client)?.takeRetainedValue() as? [CFTypeRef] ?? []
        return refs.map { ref in
            let name = copyProperty(ref, "Product" as CFString)?.takeRetainedValue() as? String ?? "?"
            let usage = (copyProperty(ref, "PrimaryUsage" as CFString)?.takeRetainedValue() as? NSNumber)?.intValue ?? 0
            let location = (copyProperty(ref, "LocationID" as CFString)?.takeRetainedValue() as? NSNumber)?.uint32Value ?? 0
            return Service(ref: ref, name: name, key: Self.smcKey(location), usage: usage, eventType: eventType)
        }
    }

    /// Vierstelliger SMC-Schlüssel aus der LocationID (0x54473042 = "TG0B").
    private static func smcKey(_ location: UInt32) -> String {
        let bytes = withUnsafeBytes(of: location.bigEndian) { Array($0) }
        guard location != 0, bytes.allSatisfy({ (32...126).contains($0) }) else { return "" }
        return String(decoding: bytes, as: UTF8.self)
    }

    private func sample(_ service: Service) -> Double? {
        guard let event = copyEvent(service.ref, service.eventType, 0, 0)?.takeRetainedValue() else { return nil }
        return getFloat(event, Int32(service.eventType << 16))
    }

    // MARK: Vollständiger Scan (Sensor-Explorer)

    /// Ein HID-Dienst aus dem vollständigen Scan
    struct ScanEntry: Identifiable, Hashable {
        let id: Int
        /// Produktname, z. B. "PMU tdie3"
        let name: String
        /// SMC-Schlüssel aus der LocationID, z. B. "TG0B"
        let key: String
        let page: Int
        let usage: Int
        /// Ereignistyp, mit dem ein Wert gelesen werden konnte (nil = kein Wert)
        let eventType: Int64?
        let value: Double?
    }

    /// Welche Ereignistypen bei einem Dienst ausprobiert werden.
    /// 15 = Temperatur, 25 = Strom/Spannung, 12 = Umgebungslicht, 14 = Näherung,
    /// 13 = Beschleunigung, 20 = Drehrate, 21 = Kompass
    private static func probeTypes(page: Int, usage: Int) -> [Int64] {
        switch page {
        case 0xff00 where usage == 5: return [15]
        case 0xff08: return [25]
        case 0x20: return [12, 14, 13, 20, 21, 15]
        case 0xff00...0xffff: return [15, 25, 12, 14, 13, 20, 21]
        default: return []   // Tasten, Touch, Tastatur … – nur auflisten
        }
    }

    /// Listet ALLE HID-Dienste auf, die iOS der App zeigt, und versucht jeweils einen Wert zu lesen.
    /// Nutzt denselben Client (nur einer pro Prozess erlaubt) und stellt danach die normale Auswahl wieder her.
    func scanAll() -> [ScanEntry] {
        lock.lock(); defer { lock.unlock() }
        setMatching(client, [String: Any]() as CFDictionary)
        let refs = copyServices(client)?.takeRetainedValue() as? [CFTypeRef] ?? []
        var result: [ScanEntry] = []
        for (index, ref) in refs.enumerated() {
            let name = copyProperty(ref, "Product" as CFString)?.takeRetainedValue() as? String ?? "?"
            let page = (copyProperty(ref, "PrimaryUsagePage" as CFString)?.takeRetainedValue() as? NSNumber)?.intValue ?? 0
            let usage = (copyProperty(ref, "PrimaryUsage" as CFString)?.takeRetainedValue() as? NSNumber)?.intValue ?? 0
            let location = (copyProperty(ref, "LocationID" as CFString)?.takeRetainedValue() as? NSNumber)?.uint32Value ?? 0
            var foundType: Int64? = nil
            var foundValue: Double? = nil
            for type in Self.probeTypes(page: page, usage: usage) {
                if let event = copyEvent(ref, type, 0, 0)?.takeRetainedValue() {
                    foundType = type
                    let v = getFloat(event, Int32(type << 16))
                    foundValue = v.isFinite ? v : nil
                    break
                }
            }
            result.append(ScanEntry(id: index, name: name, key: Self.smcKey(location),
                                    page: page, usage: usage, eventType: foundType, value: foundValue))
        }
        rescanLocked()
        return result
    }

    /// Aktuelle Werte aller gefundenen Sensoren. NaN und unplausible Werte werden verworfen.
    func read() -> [Reading] {
        lock.lock(); defer { lock.unlock() }
        if services.isEmpty { rescanLocked() }
        return services.enumerated().compactMap { index, service in
            guard let value = sample(service), value.isFinite, abs(value) < 1000 else { return nil }
            return Reading(index: index, name: service.name, key: service.key, usage: service.usage, value: value)
        }
    }
}
