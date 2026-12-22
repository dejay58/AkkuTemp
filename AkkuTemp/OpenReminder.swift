import Foundation
import UserNotifications

/// Wurde AkkuTemp beendet (weggewischt, Speichermangel, Update) und nur per stillem Push
/// im Hintergrund geweckt, kann iOS den Standortdienst nicht dauerhaft halten – die App misst
/// dann nur kurz nach jedem Push. Dann eine Mitteilung zeigen: einmal tippen → läuft wieder durchgehend.
enum OpenReminder {
    /// War die App seit dem Programmstart schon einmal im Vordergrund?
    nonisolated(unsafe) static var foregroundSinceLaunch = false
    static let id = "akkutemp.open"
    private static let lastKey = "openReminderLast"

    /// Läuft nur eingeschränkt (nur per Push geweckt) – geht auch an den Server (schnellere Pushes)
    /// Mit stiller Audiowiedergabe läuft sie auch nach einem Push-Start durchgehend weiter.
    static var limited: Bool { !foregroundSinceLaunch && !BackgroundKeeper.shared.isRunning }

    /// Bei einem stillen Push im Hintergrund aufrufen
    static func pushWake() {
        guard limited else { return }
        let d = UserDefaults.standard
        let now = Date().timeIntervalSince1970
        // Höchstens alle 2 Std. mit Ton, dazwischen nur still aktualisieren
        let loud = now - d.double(forKey: lastKey) > 2 * 3600
        let c = UNMutableNotificationContent()
        c.title = "Bitte AkkuTemp kurz öffnen"
        c.body = "iOS hat AkkuTemp beendet – es misst gerade nur ab und zu. Tippe hier, dann misst es wieder durchgehend."
        c.threadIdentifier = id
        if loud {
            c.sound = .default
            c.interruptionLevel = .active
            d.set(now, forKey: lastKey)
            DiagLog.shared.log("Hinweis „Bitte AkkuTemp öffnen“ gezeigt")
        } else {
            c.interruptionLevel = .passive
        }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: c, trigger: nil))
    }

    /// Beim Öffnen der App: Hinweis entfernen
    static func appOpened() {
        foregroundSinceLaunch = true
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [id])
        UserDefaults.standard.set(0, forKey: lastKey)
    }
}
