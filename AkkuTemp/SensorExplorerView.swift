import SwiftUI
import CoreMotion
import AVFoundation
import UIKit

/// Test-Ansicht: listet alle privaten (HID) und öffentlichen Sensoren mit Erklärung auf.
/// Dient nur dazu herauszufinden, ob es noch interessante Sensoren gibt.
@MainActor
final class SensorExplorerModel: ObservableObject {
    typealias Vec3 = (x: Double, y: Double, z: Double)

    // Private Sensoren
    @Published private(set) var hid: [HIDSensors.ScanEntry] = []
    @Published private(set) var scanning = false
    @Published private(set) var lastScan: Date?
    @Published private(set) var hidAvailable = true

    // Öffentliche Sensoren
    @Published private(set) var accel: Vec3?
    @Published private(set) var gyro: Vec3?
    @Published private(set) var magRaw: Vec3?
    @Published private(set) var magCalibrated: Vec3?
    @Published private(set) var magAccuracy: Int?
    @Published private(set) var attitude: Vec3?       // Neigung, Rollen, Drehung in Grad
    @Published private(set) var heading: Double?
    @Published private(set) var pressureKPa: Double?
    @Published private(set) var relativeAltitude: Double?
    @Published private(set) var absoluteAltitude: Double?
    @Published private(set) var absoluteAccuracy: Double?
    @Published private(set) var proximityCovered = false
    @Published var proximityEnabled = false {
        didSet {
            UIDevice.current.isProximityMonitoringEnabled = proximityEnabled
            proximityCovered = UIDevice.current.proximityState
        }
    }

    private let motion = CMMotionManager()
    private let altimeter = CMAltimeter()
    private var timer: Timer?
    private var proximityObserver: NSObjectProtocol?

    func start() {
        scanHID()
        let t = Timer(timeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.scanHID() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t

        if motion.isAccelerometerAvailable {
            motion.accelerometerUpdateInterval = 0.5
            motion.startAccelerometerUpdates(to: .main) { [weak self] data, _ in
                guard let a = data?.acceleration else { return }
                let v: Vec3 = (a.x, a.y, a.z)
                Task { @MainActor in self?.accel = v }
            }
        }
        if motion.isGyroAvailable {
            motion.gyroUpdateInterval = 0.5
            motion.startGyroUpdates(to: .main) { [weak self] data, _ in
                guard let r = data?.rotationRate else { return }
                let v: Vec3 = (r.x, r.y, r.z)
                Task { @MainActor in self?.gyro = v }
            }
        }
        if motion.isMagnetometerAvailable {
            motion.magnetometerUpdateInterval = 0.5
            motion.startMagnetometerUpdates(to: .main) { [weak self] data, _ in
                guard let m = data?.magneticField else { return }
                let v: Vec3 = (m.x, m.y, m.z)
                Task { @MainActor in self?.magRaw = v }
            }
        }
        if motion.isDeviceMotionAvailable {
            motion.deviceMotionUpdateInterval = 0.5
            let frames = CMMotionManager.availableAttitudeReferenceFrames()
            let frame: CMAttitudeReferenceFrame = frames.contains(.xMagneticNorthZVertical)
                ? .xMagneticNorthZVertical : .xArbitraryZVertical
            motion.startDeviceMotionUpdates(using: frame, to: .main) { [weak self] data, _ in
                guard let d = data else { return }
                let deg = 180.0 / Double.pi
                let att: Vec3 = (d.attitude.pitch * deg, d.attitude.roll * deg, d.attitude.yaw * deg)
                let field = d.magneticField
                let cal: Vec3 = (field.field.x, field.field.y, field.field.z)
                let acc = Int(field.accuracy.rawValue)
                let head = d.heading
                Task { @MainActor in
                    self?.attitude = att
                    self?.magCalibrated = acc >= 0 ? cal : nil
                    self?.magAccuracy = acc
                    self?.heading = head >= 0 ? head : nil
                }
            }
        }
        if CMAltimeter.isRelativeAltitudeAvailable() {
            altimeter.startRelativeAltitudeUpdates(to: .main) { [weak self] data, _ in
                guard let d = data else { return }
                let p = d.pressure.doubleValue
                let r = d.relativeAltitude.doubleValue
                Task { @MainActor in
                    self?.pressureKPa = p
                    self?.relativeAltitude = r
                }
            }
        }
        if CMAltimeter.isAbsoluteAltitudeAvailable() {
            altimeter.startAbsoluteAltitudeUpdates(to: .main) { [weak self] data, _ in
                guard let d = data else { return }
                let a = d.altitude
                let acc = d.accuracy
                Task { @MainActor in
                    self?.absoluteAltitude = a
                    self?.absoluteAccuracy = acc
                }
            }
        }
        proximityObserver = NotificationCenter.default.addObserver(
            forName: UIDevice.proximityStateDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.proximityCovered = UIDevice.current.proximityState }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        motion.stopAccelerometerUpdates()
        motion.stopGyroUpdates()
        motion.stopMagnetometerUpdates()
        motion.stopDeviceMotionUpdates()
        altimeter.stopRelativeAltitudeUpdates()
        altimeter.stopAbsoluteAltitudeUpdates()
        if let o = proximityObserver { NotificationCenter.default.removeObserver(o) }
        proximityObserver = nil
        if proximityEnabled { proximityEnabled = false }
    }

    func scanHID() {
        guard !scanning else { return }
        guard HIDSensors.shared != nil else { hidAvailable = false; return }
        scanning = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let entries = HIDSensors.shared?.scanAll() ?? []
            Task { @MainActor in
                self?.hid = entries
                self?.lastScan = Date()
                self?.scanning = false
            }
        }
    }

    // MARK: Gruppen

    var hidTemperatures: [HIDSensors.ScanEntry] { hid.filter { $0.eventType == 15 }.sorted(by: Self.order) }
    var hidPower: [HIDSensors.ScanEntry] { hid.filter { $0.eventType == 25 }.sorted(by: Self.order) }
    var hidOtherWithValue: [HIDSensors.ScanEntry] {
        hid.filter { $0.eventType != nil && $0.eventType != 15 && $0.eventType != 25 }.sorted(by: Self.order)
    }
    var hidWithoutValue: [HIDSensors.ScanEntry] { hid.filter { $0.eventType == nil }.sorted(by: Self.order) }

    private static func order(_ a: HIDSensors.ScanEntry, _ b: HIDSensors.ScanEntry) -> Bool {
        if a.name != b.name { return a.name < b.name }
        if a.key != b.key { return a.key < b.key }
        return a.id < b.id
    }
}

struct SensorExplorerView: View {
    @StateObject private var model = SensorExplorerModel()
    @State private var showWithoutValue = false
    @State private var copied = false

    var body: some View {
        List {
            introSection
            hidSection("Privat · Temperatur", model.hidTemperatures)
            hidSection("Privat · Strom & Spannung", model.hidPower)
            hidSection("Privat · weitere Sensoren mit Messwert", model.hidOtherWithValue)
            withoutValueSection
            motionSection
            environmentSection
            systemSection
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Sensor-Explorer")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { model.start() }
        .onDisappear { model.stop() }
    }

    // MARK: Abschnitte

    private var introSection: some View {
        Section {
            LabeledContent("Private Dienste gefunden", value: "\(model.hid.count)")
            if let at = model.lastScan {
                LabeledContent("Letzter Scan") {
                    Text(at, format: .dateTime.hour().minute().second()).monospacedDigit()
                }
            }
            if !model.hidAvailable {
                Text("Die privaten Sensoren sind auf diesem Gerät nicht erreichbar.")
                    .foregroundStyle(.orange)
            }
            Button {
                UIPasteboard.general.string = report()
                copied = true
            } label: {
                Label(copied ? "Kopiert – jetzt im Chat einfügen" : "Alles als Text kopieren",
                      systemImage: copied ? "checkmark" : "doc.on.doc")
            }
        } footer: {
            Text("Nur zum Testen. Private Sensoren werden alle 3 Sekunden neu gelesen. Die Erklärungen beruhen auf Namenskonventionen – „vermutlich“ heißt: nicht sicher belegt.")
        }
    }

    private func hidSection(_ title: String, _ entries: [HIDSensors.ScanEntry]) -> some View {
        Section {
            if entries.isEmpty {
                Text(model.scanning && model.hid.isEmpty ? "Suche …" : "Keine gefunden")
                    .foregroundStyle(.secondary)
            }
            ForEach(entries) { e in
                hidRow(e)
            }
        } header: {
            Text("\(title) (\(entries.count))")
        }
    }

    private var withoutValueSection: some View {
        Section {
            DisclosureGroup("Dienste ohne Messwert (\(model.hidWithoutValue.count))", isExpanded: $showWithoutValue) {
                ForEach(model.hidWithoutValue) { e in
                    hidRow(e)
                }
            }
        } footer: {
            Text("Tasten, Touch, Haptik usw. – iOS listet sie auf, liefert aber keinen lesbaren Wert.")
        }
    }

    private func hidRow(_ e: HIDSensors.ScanEntry) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(e.key.isEmpty ? e.name : "\(e.name) · \(e.key)")
                    .font(.subheadline)
                    .fontWeight(.medium)
                Spacer()
                Text(SensorCatalog.format(value: e.value, eventType: e.eventType, page: e.page, usage: e.usage))
                    .font(.subheadline)
                    .monospacedDigit()
            }
            Text(SensorCatalog.describe(name: e.name, key: e.key, page: e.page, usage: e.usage))
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(String(format: "Page 0x%04X · Usage %d · %@", e.page, e.usage, SensorCatalog.eventTypeName(e.eventType)))
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
    }

    private var motionSection: some View {
        Section {
            publicRow("Beschleunigung", vec(model.accel, unit: "g"),
                      "Beschleunigungssensor – Schwerkraft + Bewegung (x / y / z)")
            publicRow("Drehrate", vec(model.gyro, unit: "rad/s"),
                      "Gyroskop – wie schnell sich das iPhone dreht")
            publicRow("Lage", vec(model.attitude, unit: "°"),
                      "Neigung / Rollen / Drehung, aus allen Bewegungssensoren berechnet")
            publicRow("Magnetfeld (roh)", vec(model.magRaw, unit: "µT"),
                      "Magnetometer – Rohwert inkl. Störfelder des iPhones")
            publicRow("Magnetfeld (kalibriert)", vec(model.magCalibrated, unit: "µT"),
                      "Erdmagnetfeld ohne Eigenstörung" + accuracyText)
            publicRow("Kompass", model.heading.map { String(format: "%.0f°", $0) } ?? "–",
                      "Richtung zum magnetischen Norden")
        } header: {
            Text("Öffentlich · Bewegung")
        }
    }

    private var environmentSection: some View {
        Section {
            publicRow("Luftdruck",
                      model.pressureKPa.map { String(format: "%.1f hPa", $0 * 10) } ?? "–",
                      "Barometer – Normalwert auf Meereshöhe ca. 1013 hPa")
            publicRow("Höhenänderung",
                      model.relativeAltitude.map { String(format: "%+.1f m", $0) } ?? "–",
                      "Seit Öffnen dieser Ansicht, aus dem Luftdruck")
            publicRow("Höhe über Meer",
                      model.absoluteAltitude.map { a in
                          String(format: "%.0f m", a) + (model.absoluteAccuracy.map { String(format: " (±%.0f m)", $0) } ?? "")
                      } ?? "–",
                      "Barometer + GPS (nur mit Standortfreigabe)")
            Toggle(isOn: $model.proximityEnabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Näherungssensor")
                    Text(model.proximityEnabled ? (model.proximityCovered ? "verdeckt" : "frei") : "aus – zum Testen einschalten")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Öffentlich · Umgebung")
        } footer: {
            Text("Näherungssensor: Beim Abdecken (oben am Display) schaltet iOS den Bildschirm aus – das ist normal.")
        }
    }

    private var systemSection: some View {
        Section {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                VStack(spacing: 10) {
                    systemRows
                }
            }
        } header: {
            Text("Öffentlich · System")
        }
    }

    @ViewBuilder
    private var systemRows: some View {
        let device = UIDevice.current
        publicRow("Akkustand",
                  device.batteryLevel >= 0 ? "\(Int((device.batteryLevel * 100).rounded())) %" : "–",
                  "Ladezustand laut iOS (in 1-%-Schritten)")
        publicRow("Ladestatus", batteryStateText(device.batteryState), "Laut iOS")
        publicRow("Systemwärme", thermalText(ProcessInfo.processInfo.thermalState),
                  "Grobe Wärmestufe, die iOS selbst meldet")
        publicRow("Stromsparmodus", ProcessInfo.processInfo.isLowPowerModeEnabled ? "an" : "aus", "")
        publicRow("Bildschirmhelligkeit", "\(Int((UIScreen.main.brightness * 100).rounded())) %",
                  "Eingestellte Helligkeit (nicht das Umgebungslicht)")
        publicRow("Medienlautstärke", "\(Int((AVAudioSession.sharedInstance().outputVolume * 100).rounded())) %",
                  "Bestimmt die Lautstärke des Alarmtons")
        publicRow("Laufzeit seit Neustart", uptimeText(ProcessInfo.processInfo.systemUptime), "")
        publicRow("Arbeitsspeicher", String(format: "%.1f GB", Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824),
                  "Eingebauter RAM")
        publicRow("Freier Speicher", freeStorageText(), "Für Apps und Daten verfügbar")
        publicRow("Modell", PowerMeter.modelIdentifier, "Interne Gerätekennung")
    }

    private func publicRow(_ title: String, _ value: String, _ info: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.subheadline).fontWeight(.medium)
                Spacer()
                Text(value).font(.subheadline).monospacedDigit().multilineTextAlignment(.trailing)
            }
            if !info.isEmpty {
                Text(info).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Formatierung

    private func vec(_ v: SensorExplorerModel.Vec3?, unit: String) -> String {
        guard let v else { return "–" }
        return String(format: "%.2f / %.2f / %.2f %@", v.x, v.y, v.z, unit)
    }

    private var accuracyText: String {
        switch model.magAccuracy {
        case 0: return " · Genauigkeit: niedrig (iPhone in Achterform bewegen)"
        case 1: return " · Genauigkeit: mittel"
        case 2: return " · Genauigkeit: hoch"
        default: return ""
        }
    }

    private func batteryStateText(_ s: UIDevice.BatteryState) -> String {
        switch s {
        case .charging: return "lädt"
        case .full: return "voll"
        case .unplugged: return "nicht angesteckt"
        default: return "unbekannt"
        }
    }

    private func thermalText(_ s: ProcessInfo.ThermalState) -> String {
        switch s {
        case .nominal: return "Normal"
        case .fair: return "Erhöht"
        case .serious: return "Hoch"
        case .critical: return "Kritisch"
        @unknown default: return "Unbekannt"
        }
    }

    private func uptimeText(_ t: TimeInterval) -> String {
        let m = Int(t / 60)
        return FullChargeTracker.durationText(minutes: m)
    }

    private func freeStorageText() -> String {
        let url = URL(fileURLWithPath: NSHomeDirectory())
        if let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let bytes = values.volumeAvailableCapacityForImportantUsage {
            return String(format: "%.1f GB", Double(bytes) / 1_000_000_000)
        }
        return "–"
    }

    // MARK: Bericht zum Kopieren

    private func report() -> String {
        var lines: [String] = []
        lines.append("AkkuTemp Sensor-Explorer · \(PowerMeter.modelIdentifier) · iOS \(UIDevice.current.systemVersion)")
        lines.append("Private Dienste: \(model.hid.count)")
        func add(_ title: String, _ entries: [HIDSensors.ScanEntry]) {
            lines.append("")
            lines.append("== \(title) (\(entries.count)) ==")
            for e in entries {
                let value = SensorCatalog.format(value: e.value, eventType: e.eventType, page: e.page, usage: e.usage)
                lines.append(String(format: "%@ | %@ | 0x%04X/%d | %@ | %@",
                                    e.name, e.key.isEmpty ? "-" : e.key, e.page, e.usage,
                                    SensorCatalog.eventTypeName(e.eventType), value))
            }
        }
        add("Temperatur", model.hidTemperatures)
        add("Strom/Spannung", model.hidPower)
        add("Weitere mit Wert", model.hidOtherWithValue)
        add("Ohne Wert", model.hidWithoutValue)
        lines.append("")
        lines.append("== Öffentlich ==")
        lines.append("Beschleunigung: \(vec(model.accel, unit: "g"))")
        lines.append("Drehrate: \(vec(model.gyro, unit: "rad/s"))")
        lines.append("Magnetfeld roh: \(vec(model.magRaw, unit: "µT"))")
        lines.append("Luftdruck: " + (model.pressureKPa.map { String(format: "%.1f hPa", $0 * 10) } ?? "–"))
        lines.append("Höhe: " + (model.absoluteAltitude.map { String(format: "%.0f m", $0) } ?? "–"))
        return lines.joined(separator: "\n")
    }
}
