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
        // Nach einem Neustart vor dem ersten Entsperren sind die Daten verschlüsselt – nichts anfassen
        if BootGuard.isBeforeFirstUnlock { exit(0) }
        // Mitteilungen (Alarm) auch anzeigen, während die App offen ist
        UNUserNotificationCenter.current().delegate = NotificationDelegate.shared
        FindPhone.registerCategory()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .overlay { FindOverlay() }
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
        DiagLog.shared.start()
        var why: [String] = []
        if launchOptions?[.location] != nil { why.append("Ortswechsel") }
        if launchOptions?[.remoteNotification] != nil { why.append("Push") }
        let background = application.applicationState == .background
        DiagLog.shared.log("App gestartet" + (background ? " im Hintergrund" : "")
                           + (why.isEmpty ? "" : " durch " + why.joined(separator: "/"))
                           + " · Hintergrundaktualisierung \(DiagLog.backgroundRefreshText)"
                           + (ProcessInfo.processInfo.isLowPowerModeEnabled ? " · Stromsparmodus" : ""))
        MainActor.assumeIsolated { _ = TemperatureMonitor.shared }
        // Für stille Push-Mitteilungen vom Server (Neustart, falls keine Daten mehr ankommen)
        application.registerForRemoteNotifications()
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        let hex = deviceToken.map { String(format: "%02x", $0) }.joined()
        MainActor.assumeIsolated { CloudUploader.shared.pushToken = hex }
    }

    func applicationWillTerminate(_ application: UIApplication) {
        DiagLog.shared.log("App wird beendet")
    }

    func applicationDidReceiveMemoryWarning(_ application: UIApplication) {
        DiagLog.shared.log("Speicherwarnung")
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        MainActor.assumeIsolated { CloudUploader.shared.pushError = error.localizedDescription }
    }

    /// Stille Push-Mitteilung: iOS hat AkkuTemp dafür (falls nötig) im Hintergrund gestartet.
    /// Messung läuft durch TemperatureMonitor.shared wieder; kurz messen und hochladen.
    func application(_ application: UIApplication,
                     didReceiveRemoteNotification userInfo: [AnyHashable: Any],
                     fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
        DiagLog.shared.log("Stiller Push empfangen (\(application.applicationState == .background ? "Hintergrund" : "Vordergrund"))")
        let isFind = (userInfo["akkutemp"] as? String) == "find"
        Task { @MainActor in
            if isFind { FindPhone.shared.start() }
            let monitor = TemperatureMonitor.shared
            monitor.ensureKeepAlive()
            monitor.tick()
            if application.applicationState == .background { OpenReminder.pushWake() }
            CloudUploader.shared.flush()
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            completionHandler(.newData)
        }
    }
}
