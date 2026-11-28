import SwiftUI
import UserNotifications

@main
struct AkkuTempApp: App {
    @StateObject private var monitor = TemperatureMonitor()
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
