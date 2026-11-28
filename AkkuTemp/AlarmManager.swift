import Foundation
import SwiftUI
import UserNotifications
import AudioToolbox

/// Temperatur-Alarm mit oberer und unterer Schwelle.
/// Meldet sich akustisch und optisch über:
///  • Mitteilung mit Ton (auch auf dem Sperrbildschirm)
///  • Live-Aktivität (Dynamic Island klappt auf, Ton, rote Darstellung)
///  • In der App: roter Banner, Alarmton und Vibration
/// Mit Hysterese (Standard 1 °C), damit der Alarm nicht ständig an/aus springt.
@MainActor
final class AlarmManager: ObservableObject {
    static let shared = AlarmManager()

    enum Level: Int, Codable {
        case low = -1, normal = 0, high = 1
    }

    // MARK: Einstellungen (dauerhaft gespeichert)
    @Published var enabled: Bool = UserDefaults.standard.bool(forKey: "alarm.enabled") {
        didSet {
            UserDefaults.standard.set(enabled, forKey: "alarm.enabled")
            if enabled { requestPermission() } else { reset() }
        }
    }
    @Published var highThreshold: Double = AlarmManager.double("alarm.high", default: 40) {
        didSet { UserDefaults.standard.set(highThreshold, forKey: "alarm.high") }
    }
    @Published var lowThreshold: Double = AlarmManager.double("alarm.low", default: 5) {
        didSet { UserDefaults.standard.set(lowThreshold, forKey: "alarm.low") }
    }
    /// Wiederholung in Minuten, solange die Schwelle überschritten ist (0 = nur einmal)
    @Published var repeatMinutes: Int = UserDefaults.standard.object(forKey: "alarm.repeat") as? Int ?? 5 {
        didSet { UserDefaults.standard.set(repeatMinutes, forKey: "alarm.repeat") }
    }
    @Published var soundEnabled: Bool = UserDefaults.standard.object(forKey: "alarm.sound") as? Bool ?? true {
        didSet { UserDefaults.standard.set(soundEnabled, forKey: "alarm.sound") }
    }
    @Published var notifyOnRecovery: Bool = UserDefaults.standard.object(forKey: "alarm.recovery") as? Bool ?? true {
        didSet { UserDefaults.standard.set(notifyOnRecovery, forKey: "alarm.recovery") }
    }

    let hysteresis: Double = 1.0

    // MARK: Zustand
    @Published private(set) var level: Level = .normal
    @Published private(set) var acknowledged = false
    @Published private(set) var lastAlarmTemp: Double?
    @Published private(set) var permissionDenied = false
    private var lastFired: Date = .distantPast

    /// Wird von der Live-Aktivität abgeholt, um beim nächsten Update einen Alarm anzuzeigen
    private(set) var pendingActivityAlert: (title: String, body: String)?

    private init() {}

    nonisolated private static func double(_ key: String, default d: Double) -> Double {
        UserDefaults.standard.object(forKey: key) as? Double ?? d
    }

    // MARK: Auswertung

    /// Wird bei jeder Messung aufgerufen.
    func evaluate(_ c: Double?, isForeground: Bool) {
        guard enabled, let c else { return }

        var newLevel = level
        switch level {
        case .normal:
            if c >= highThreshold { newLevel = .high }
            else if c <= lowThreshold { newLevel = .low }
        case .high:
            if c <= highThreshold - hysteresis { newLevel = .normal }
        case .low:
            if c >= lowThreshold + hysteresis { newLevel = .normal }
        }

        if newLevel != level {
            let old = level
            level = newLevel
            acknowledged = false
            if newLevel == .normal {
                if notifyOnRecovery { notifyRecovery(c, from: old) }
            } else {
                fire(c, isForeground: isForeground)
            }
            return
        }

        // Wiederholung, solange der Alarm besteht und nicht quittiert wurde
        if level != .normal, !acknowledged, repeatMinutes > 0,
           Date().timeIntervalSince(lastFired) >= Double(repeatMinutes) * 60 {
            fire(c, isForeground: isForeground)
        }
    }

    func acknowledge() {
        acknowledged = true
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["akkutemp.alarm"])
    }

    func reset() {
        level = .normal
        acknowledged = false
        pendingActivityAlert = nil
    }

    /// Probealarm zum Testen von Ton und Darstellung
    func test(current c: Double?) {
        requestPermission()
        let t = c ?? highThreshold
        sendNotification(title: "🔔 Probealarm",
                         body: "So meldet sich AkkuTemp bei einem Alarm. Aktuell: \(Fmt.temp(t))",
                         id: "akkutemp.test")
        pendingActivityAlert = ("Probealarm", "Akku \(Fmt.temp(t))")
        playLocalAlert()
    }

    func takeActivityAlert() -> (title: String, body: String)? {
        defer { pendingActivityAlert = nil }
        return pendingActivityAlert
    }

    // MARK: Auslösen

    private func fire(_ c: Double, isForeground: Bool) {
        lastFired = Date()
        lastAlarmTemp = c
        let title: String
        let body: String
        if level == .high {
            title = "🔥 Akku zu heiß: \(Fmt.temp(c))"
            body = "Obere Alarmschwelle \(Fmt.temp(highThreshold)) erreicht. Gerät abkühlen lassen, ggf. Laden unterbrechen."
        } else {
            title = "🥶 Akku zu kalt: \(Fmt.temp(c))"
            body = "Untere Alarmschwelle \(Fmt.temp(lowThreshold)) erreicht. Gerät aufwärmen, nicht laden."
        }
        sendNotification(title: title, body: body, id: "akkutemp.alarm")
        pendingActivityAlert = (title, body)
        if isForeground { playLocalAlert() }
    }

    private func notifyRecovery(_ c: Double, from old: Level) {
        let what = old == .high ? "abgekühlt" : "wieder aufgewärmt"
        sendNotification(title: "✅ Akkutemperatur wieder normal",
                         body: "Der Akku hat sich \(what): \(Fmt.temp(c)).",
                         id: "akkutemp.alarm",
                         silent: true)
    }

    private func playLocalAlert() {
        if soundEnabled {
            AudioServicesPlayAlertSound(SystemSoundID(1005)) // Alarm-Ton
        }
        AudioServicesPlayAlertSound(SystemSoundID(kSystemSoundID_Vibrate))
    }

    // MARK: Mitteilungen

    func requestPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
            Task { @MainActor in self.permissionDenied = !granted }
        }
    }

    private func sendNotification(title: String, body: String, id: String, silent: Bool = false) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        if soundEnabled && !silent { content.sound = .default }
        content.interruptionLevel = silent ? .passive : .active
        content.threadIdentifier = "akkutemp.alarm"
        let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    // MARK: Anzeige

    var levelText: String {
        switch level {
        case .high: return "ZU HEISS"
        case .low: return "ZU KALT"
        case .normal: return "Normal"
        }
    }
}

/// Zeigt Mitteilungen auch an, während die App im Vordergrund ist.
final class NotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationDelegate()

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }
}
