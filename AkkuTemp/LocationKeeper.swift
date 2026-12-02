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
    @Published private(set) var status: CLAuthorizationStatus = .notDetermined
    private(set) var isRunning = false
    private var wanted = false

    /// Wird aufgerufen, wenn sich die Berechtigung ändert
    var onChange: (@MainActor () -> Void)?

    private override init() {
        super.init()
        manager.delegate = self
        status = manager.authorizationStatus
    }

    var isAuthorized: Bool {
        status == .authorizedAlways || status == .authorizedWhenInUse
    }

    var isDenied: Bool {
        status == .denied || status == .restricted
    }

    func start() {
        wanted = true
        status = manager.authorizationStatus
        switch status {
        case .notDetermined:
            manager.requestAlwaysAuthorization()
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
        // Falls iOS die App beendet (Speicher, Update): bei Ortswechsel (~500 m) oder Ankunft/Abfahrt
        // startet iOS sie automatisch im Hintergrund neu – nur mit Standortfreigabe „Immer“.
        if manager.authorizationStatus == .authorizedAlways {
            manager.startMonitoringSignificantLocationChanges()
            manager.startMonitoringVisits()
        }
        isRunning = true
    }

    private func authorizationChanged(_ newStatus: CLAuthorizationStatus) {
        status = newStatus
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
        // Positionen werden bewusst ignoriert – es geht nur ums Aktivbleiben.
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didVisit visit: CLVisit) {
        // nur zum Aufwecken
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // z. B. vorübergehend kein Standort – unkritisch
    }
}
