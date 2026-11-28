import SwiftUI

@main
struct AkkuTempApp: App {
    @StateObject private var monitor = TemperatureMonitor()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(monitor)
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
