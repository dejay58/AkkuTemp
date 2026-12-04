import Foundation
import AppIntents
import WidgetKit
import UserNotifications

/// Kurzbefehle-/Siri-Aktion: liest die Akkutemperatur, aktualisiert Widget und Live-Aktivität
/// und gibt den Wert zurück. Lässt sich in der Kurzbefehle-App auch zeitgesteuert automatisieren.
struct GetBatteryTemperatureIntent: AppIntent {
    static let title: LocalizedStringResource = "Akkutemperatur abrufen"
    static let description: IntentDescription? = IntentDescription("Liest die echte Akkutemperatur vom Sensor, aktualisiert Widget und Live-Aktivität und gibt den Wert in °C zurück.")
    static let openAppWhenRun: Bool = false

    struct NoSensorError: Error, CustomLocalizedStringResourceConvertible {
        var localizedStringResource: LocalizedStringResource {
            "Auf diesem iPhone wurden keine Temperatursensoren gefunden."
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<Double> & ProvidesDialog {
        guard let result = SensorAnalysis.readNow(), let c = result.snapshot.batteryC else {
            throw NoSensorError()
        }
        DiagLog.shared.log("Kurzbefehl: Akkutemperatur abrufen")
        SharedStore.saveSnapshot(result.snapshot)
        HistoryStore.shared.add(result.snapshot)
        AlarmManager.shared.evaluate(c, isForeground: false)
        WidgetCenter.shared.reloadAllTimelines()
        await LiveActivityManager.shared.update(with: result.snapshot, force: true)
        let rounded = (c * 10).rounded() / 10
        return .result(value: rounded, dialog: "Akkutemperatur: \(Fmt.temp(c)) – \(Fmt.verdict(c))")
    }
}

/// Kurzbefehle-Aktion: startet die Live-Aktivität (Dynamic Island) frisch, damit sie weitere
/// 8 Stunden läuft. Als LiveActivityIntent darf sie das auch, ohne die App zu öffnen –
/// ideal für eine Automation alle 6 Stunden.
struct RestartLiveActivityIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Dynamic Island auffrischen"
    static let description: IntentDescription? = IntentDescription("Startet die Temperaturanzeige in der Dynamic Island neu, damit sie weitere 8 Stunden läuft. Für eine Automation alle 6 Stunden (0, 6, 12, 18 Uhr).")
    static let openAppWhenRun: Bool = false

    struct ActivitiesDisabledError: Error, CustomLocalizedStringResourceConvertible {
        var localizedStringResource: LocalizedStringResource {
            "Live-Aktivitäten sind für AkkuTemp deaktiviert (Einstellungen › AkkuTemp › Live-Aktivitäten)."
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        DiagLog.shared.log("Kurzbefehl: Dynamic Island auffrischen")
        // War AkkuTemp beendet, läuft die Messung (und der Upload) ab jetzt wieder im Hintergrund
        _ = TemperatureMonitor.shared
        guard let result = SensorAnalysis.readNow() else {
            throw GetBatteryTemperatureIntent.NoSensorError()
        }
        guard LiveActivityManager.shared.isEnabledInSettings else { throw ActivitiesDisabledError() }
        SharedStore.saveSnapshot(result.snapshot)
        HistoryStore.shared.add(result.snapshot)
        try await LiveActivityManager.shared.restart(with: result.snapshot)
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["akkutemp.island"])
        WidgetCenter.shared.reloadAllTimelines()
        // Nach dem Kurzbefehl friert iOS die App sonst manchmal ein (v. a. nachts):
        // Standortdienst und Hintergrundsitzung ausdrücklich neu anstoßen und gleich messen.
        LocationKeeper.shared.reassert()
        TemperatureMonitor.shared.tick()
        DiagLog.shared.log("Kurzbefehl fertig – Hintergrundbetrieb neu angestoßen")
        return .result()
    }
}

struct AkkuTempShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: GetBatteryTemperatureIntent(),
            phrases: [
                "Akkutemperatur in \(.applicationName)",
                "Wie warm ist mein Akku in \(.applicationName)",
                "\(.applicationName) Temperatur"
            ],
            shortTitle: "Akkutemperatur",
            systemImageName: "thermometer.medium"
        )
        AppShortcut(
            intent: RestartLiveActivityIntent(),
            phrases: [
                "Dynamic Island auffrischen in \(.applicationName)",
                "\(.applicationName) Anzeige neu starten"
            ],
            shortTitle: "Island auffrischen",
            systemImageName: "capsule.fill"
        )
    }
}
