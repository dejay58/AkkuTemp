import SwiftUI
import UserNotifications

@main
struct AkkuTempApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var monitor = TemperatureMonitor.shared
    @StateObject private var alarm = AlarmManager.shared
    @StateObject private var updater = UpdateChecker.shared
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // Mitteilungen (Alarm) auch anzeigen, während die App offen ist
        UNUserNotificationCenter.current().delegate = NotificationDelegate.shared
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(monitor)
                .environmentObject(alarm)
                .environmentObject(updater)
                // Analytics-Datei, die per „Teilen“ / „Öffnen in“ an die App geschickt wurde
                .onOpenURL { url in
                    if url.isFileURL { monitor.importAnalytics(from: url) }
                }
        }
        .onChange(of: scenePhase) { _, phase in
            monitor.scenePhaseChanged(phase)
        }
    }
}

/// Startet die Messung schon beim Programmstart – auch wenn iOS die App im Hintergrund startet
/// (nach Ortswechsel, Neustart oder Kurzbefehl), ohne dass ein Fenster aufgeht.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        MainActor.assumeIsolated { _ = TemperatureMonitor.shared }
        // Für stille Push-Mitteilungen vom Server (Neustart, falls keine Daten mehr ankommen)
        application.registerForRemoteNotifications()
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        let hex = deviceToken.map { String(format: "%02x", $0) }.joined()
        MainActor.assumeIsolated { CloudUploader.shared.pushToken = hex }
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        MainActor.assumeIsolated { CloudUploader.shared.pushError = error.localizedDescription }
    }

    /// Stille Push-Mitteilung: iOS hat AkkuTemp dafür (falls nötig) im Hintergrund gestartet.
    /// Messung läuft durch TemperatureMonitor.shared wieder; kurz messen und hochladen.
    func application(_ application: UIApplication,
                     didReceiveRemoteNotification userInfo: [AnyHashable: Any],
                     fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
        Task { @MainActor in
            let monitor = TemperatureMonitor.shared
            monitor.tick()
            CloudUploader.shared.flush()
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            completionHandler(.newData)
        }
    }
}
