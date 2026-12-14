import Foundation
import CoreLocation

/// Hält die App im Hintergrund über den Standortdienst aktiv.
///
/// Warum? iOS verwirft Updates der Live-Aktivität von Apps, die im Hintergrund
/// NUR Audio abspielen („Process is only playing background media so is forbidden
/// to update activity“). Apps mit laufendem Standortdienst dürfen dagegen
/// aktualisieren. Es wird die gröbste Genauigkeit (ca. 3 km) genutzt – das spart
/// Akku. Der Standort wird weder gespeichert noch ausgewertet oder verschickt.
@MainActor
final class LocationKeeper: NSObject, ObservableObject, CLLocationManagerDelegate {
    static let shared = LocationKeeper()

    private let manager = CLLocationManager()
    /// Zweiter Manager nur für den 100-m-Geofence (einmalige genauere Position + Regionsüberwachung)
    private let fenceManager = CLLocationManager()
    private static let fenceID = "akkutemp.fence"
    static let fenceRadius: CLLocationDistance = 100
    /// iOS-17-Hintergrundsitzung: hält die App ausdrücklich „in Benutzung“, auch nach einem
    /// Kurzbefehl oder Push. Ohne sie friert iOS die App nach dem Kurzbefehl ein (1.30: bis zu 6 Std.).
    /// Nebenwirkung: iOS zeigt dafür den blauen Standortpfeil in der Dynamic Island.
    private var bgSession: CLBackgroundActivitySession?

    /// Hintergrundsitzung beenden (blauer Pfeil verschwindet) – auch vor einem Update aufrufen,
    /// sonst kann der Pfeil nach der Installation bis zum Neustart des iPhones hängen bleiben.
    func endSession() {
        bgSession?.invalidate()
        bgSession = nil
    }
    private var lastFenceLog: Date = .distantPast
    @Published private(set) var status: CLAuthorizationStatus = .notDetermined
    /// „Genauer Standort“ erlaubt (für den 100-m-Bereich)
    @Published private(set) var precise = true
    private(set) var isRunning = false
    private var wanted = false

    /// Wird aufgerufen, wenn sich die Berechtigung ändert
    var onChange: (@MainActor () -> Void)?

    private override init() {
        super.init()
        manager.delegate = self
        fenceManager.delegate = self
        status = manager.authorizationStatus
        precise = manager.accuracyAuthorization == .fullAccuracy
    }

    /// Nach „Beim Verwenden“: iOS fragt (einmalig) nach, ob auf „Immer“ umgestellt werden soll
    func requestAlways() {
        manager.requestAlwaysAuthorization()
    }

    var isAuthorized: Bool {
        status == .authorizedAlways || status == .authorizedWhenInUse
    }

    var isDenied: Bool {
        status == .denied || status == .restricted
    }

    func start(requestIfNeeded: Bool = true) {
        wanted = true
        status = manager.authorizationStatus
        switch status {
        case .notDetermined:
            if requestIfNeeded { manager.requestAlwaysAuthorization() }
        case .authorizedAlways, .authorizedWhenInUse:
            begin()
        default:
            break
        }
    }

    func stop() {
        wanted = false
        guard isRunning else { return }
        manager.stopUpdatingLocation()
        manager.stopMonitoringSignificantLocationChanges()
        manager.stopMonitoringVisits()
        bgSession?.invalidate()
        bgSession = nil
        for r in fenceManager.monitoredRegions where r.identifier == Self.fenceID { fenceManager.stopMonitoring(for: r) }
        manager.allowsBackgroundLocationUpdates = false
        isRunning = false
    }

    private func begin() {
        guard wanted, !isRunning else { return }
        manager.desiredAccuracy = kCLLocationAccuracyThreeKilometers
        manager.distanceFilter = 3000
        manager.activityType = .other
        manager.pausesLocationUpdatesAutomatically = false
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = false
        manager.startUpdatingLocation()
        if bgSession == nil { bgSession = CLBackgroundActivitySession() }
        // Falls iOS die App beendet (Speicher, Update): bei Ortswechsel (~500 m) oder Ankunft/Abfahrt
        // startet iOS sie automatisch im Hintergrund neu – nur mit Standortfreigabe „Immer“.
        if manager.authorizationStatus == .authorizedAlways {
            manager.startMonitoringSignificantLocationChanges()
            manager.startMonitoringVisits()
        }
        isRunning = true
        updateFence()
    }

    /// Standortdienst neu anstoßen – z. B. nachdem ein Kurzbefehl lief oder die App eingefroren war.
    func reassert() {
        guard wanted, isAuthorized else { return }
        bgSession?.invalidate()
        bgSession = CLBackgroundActivitySession()
        manager.allowsBackgroundLocationUpdates = true
        manager.pausesLocationUpdatesAutomatically = false
        manager.stopUpdatingLocation()
        manager.startUpdatingLocation()
        isRunning = true
    }

    // MARK: Geofence (100 m)

    /// Legt einen Kreis mit 100 m Radius um den aktuellen Ort. Verlässt man ihn, startet iOS die App
    /// (falls beendet) im Hintergrund neu – danach wird der Kreis um den neuen Ort gelegt.
    /// Die Position bleibt auf dem iPhone und wird nicht gespeichert oder verschickt.
    func updateFence() {
        guard wanted, manager.authorizationStatus == .authorizedAlways,
              manager.accuracyAuthorization == .fullAccuracy,
              CLLocationManager.isMonitoringAvailable(for: CLCircularRegion.self) else { return }
        fenceManager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        fenceManager.requestLocation()
    }

    private func placeFence(latitude: Double, longitude: Double, accuracy: Double) {
        guard wanted, accuracy > 0, accuracy <= 250 else { return }
        for r in fenceManager.monitoredRegions where r.identifier == Self.fenceID { fenceManager.stopMonitoring(for: r) }
        let region = CLCircularRegion(center: CLLocationCoordinate2D(latitude: latitude, longitude: longitude),
                                      radius: Self.fenceRadius, identifier: Self.fenceID)
        region.notifyOnEntry = false
        region.notifyOnExit = true
        fenceManager.startMonitoring(for: region)
    }

    private func authorizationChanged(_ newStatus: CLAuthorizationStatus) {
        status = newStatus
        precise = manager.accuracyAuthorization == .fullAccuracy
        if isAuthorized {
            begin()
        } else if isRunning {
            manager.stopUpdatingLocation()
            isRunning = false
        }
        onChange?()
    }

    // MARK: CLLocationManagerDelegate

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let newStatus = manager.authorizationStatus
        Task { @MainActor in self.authorizationChanged(newStatus) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        // Positionen des Haupt-Managers werden bewusst ignoriert – es geht nur ums Aktivbleiben.
        // Nur die einmalige Position des Geofence-Managers wird für den Kreismittelpunkt genutzt.
        guard let loc = locations.last else { return }
        let id = ObjectIdentifier(manager)
        let lat = loc.coordinate.latitude, lon = loc.coordinate.longitude, acc = loc.horizontalAccuracy
        Task { @MainActor in
            guard id == ObjectIdentifier(self.fenceManager) else { return }
            self.placeFence(latitude: lat, longitude: lon, accuracy: acc)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didExitRegion region: CLRegion) {
        // iOS meldet Regionen an alle Manager – nur den Geofence-Manager beachten
        let id = ObjectIdentifier(manager)
        Task { @MainActor in
            guard id == ObjectIdentifier(self.fenceManager) else { return }
            if Date().timeIntervalSince(self.lastFenceLog) > 600 {
                self.lastFenceLog = Date()
                DiagLog.shared.log("100-m-Bereich verlassen")
            }
            self.updateFence()
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, monitoringDidFailFor region: CLRegion?, withError error: Error) {
        // z. B. zu viele Regionen – unkritisch
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didVisit visit: CLVisit) {
        // nur zum Aufwecken
        let id = ObjectIdentifier(manager)
        let text = visit.departureDate == .distantFuture ? "Ort angekommen" : "Ort verlassen"
        Task { @MainActor in
            guard id == ObjectIdentifier(self.manager) else { return }
            DiagLog.shared.log(text)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // z. B. vorübergehend kein Standort – unkritisch
    }
}
