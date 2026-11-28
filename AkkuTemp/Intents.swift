import Foundation
import AppIntents
import WidgetKit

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
        SharedStore.saveSnapshot(result.snapshot)
        HistoryStore.shared.add(result.snapshot)
        AlarmManager.shared.evaluate(c, isForeground: false)
        WidgetCenter.shared.reloadAllTimelines()
        await LiveActivityManager.shared.update(with: result.snapshot, force: true)
        let rounded = (c * 10).rounded() / 10
        return .result(value: rounded, dialog: "Akkutemperatur: \(Fmt.temp(c)) – \(Fmt.verdict(c))")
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
    }
}
