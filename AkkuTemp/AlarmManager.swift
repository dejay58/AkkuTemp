import Foundation
import SwiftUI
import UserNotifications
import AudioToolbox
import UIKit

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
    /// iOS-Einstellung „Töne“ für AkkuTemp ist aus
    @Published private(set) var notificationSoundOff = false
    /// Diagnose: letzte Prüfung (und ob die App dabei im Hintergrund lief)
    @Published private(set) var lastCheck: Date?
    @Published private(set) var lastCheckInBackground = false
    @Published private(set) var lastFiredAt: Date?
    @Published private(set) var lastDeliveryError: String?
    /// Lautlos-Modus (Schalter/Aktionstaste): true = lautlos, false = Klingeln, nil = nicht erkennbar
    @Published private(set) var ringerSilent: Bool?
    /// Countdown für den verzögerten Probealarm
    @Published private(set) var delayedTestAt: Date?
    private var lastFired: Date = .distantPast
    private var deliveredIDs: [String] = []

    /// Wird von der Live-Aktivität abgeholt, um beim nächsten Update einen Alarm anzuzeigen
    private(set) var pendingActivityAlert: (title: String, body: String)?

    static let soundFile = "alarm.wav"

    private init() {}

    nonisolated private static func double(_ key: String, default d: Double) -> Double {
        UserDefaults.standard.object(forKey: key) as? Double ?? d
    }

    private var appIsActive: Bool {
        UIApplication.shared.applicationState == .active
    }

    // MARK: Auswertung

    /// Wird bei jeder Messung aufgerufen.
    func evaluate(_ c: Double?, isForeground: Bool) {
        refreshRinger()
        guard enabled, let c else { return }
        lastCheck = Date()
        lastCheckInBackground = !isForeground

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
                AlarmSound.shared.stop()
                if notifyOnRecovery { notifyRecovery(c, from: old) }
            } else {
                fire(c, isForeground: isForeground)
            }
            return
        }

        // Wiederholung, solange der Alarm besteht und nicht quittiert wurde –
        // im Lautlos-Modus nicht: dort meldet sich der Alarm nur ein einziges Mal.
        if level != .normal, !acknowledged, repeatMinutes > 0, ringerSilent != true,
           Date().timeIntervalSince(lastFired) >= Double(repeatMinutes) * 60 {
            fire(c, isForeground: isForeground)
        }
    }

    /// Liest den Lautlos-Modus neu ein
    func refreshRinger() {
        let v = RingerState.isSilent()
        if v != ringerSilent { ringerSilent = v }
    }

    func acknowledge() {
        acknowledged = true
        AlarmSound.shared.stop()
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: deliveredIDs)
        deliveredIDs.removeAll()
    }

    func reset() {
        level = .normal
        acknowledged = false
        pendingActivityAlert = nil
        AlarmSound.shared.stop()
    }

    /// Probealarm – nimmt exakt denselben Weg wie ein echter Alarm
    func test(current c: Double?) {
        requestPermission()
        let t = c ?? highThreshold
        deliver(title: "🔔 Probealarm: \(Fmt.temp(t))",
                body: "So meldet sich AkkuTemp bei einem Alarm.",
                isForeground: appIsActive)
    }

    /// Probealarm mit Verzögerung: App schließen oder Bildschirm sperren und abwarten.
    /// Prüft so den Weg im Hintergrund (Hintergrund-Modus, Mitteilung, Ton).
    func testDelayed(seconds: Int = 15, current c: Double?) {
        requestPermission()
        let t = c ?? highThreshold
        delayedTestAt = Date().addingTimeInterval(Double(seconds))
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(seconds) * 1_000_000_000)
            self.delayedTestAt = nil
            self.deliver(title: "🔔 Probealarm (verzögert): \(Fmt.temp(t))",
                         body: "Hintergrund-Alarm funktioniert.",
                         isForeground: self.appIsActive)
        }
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
            title = "🔥 ALARM – Akku zu heiß: \(Fmt.temp(c))"
            body = "Obere Alarmschwelle \(Fmt.temp(highThreshold)) erreicht. Gerät abkühlen lassen, ggf. Laden unterbrechen."
        } else {
            title = "🥶 ALARM – Akku zu kalt: \(Fmt.temp(c))"
            body = "Untere Alarmschwelle \(Fmt.temp(lowThreshold)) erreicht. Gerät aufwärmen, nicht laden."
        }
        deliver(title: title, body: body, isForeground: isForeground)
    }

    /// Gemeinsamer Weg für echten Alarm und Probealarm:
    /// Mitteilung (mit Alarmton) + Alarmton über die App (auch im Lautlos-Modus) + Vibration + Live-Aktivität
    private func deliver(title: String, body: String, isForeground: Bool) {
        lastFiredAt = Date()
        // In der App spielt der eigene Player – dann die Mitteilung ohne Ton (sonst doppelt)
        sendAlarmNotification(title: title, body: body, withSound: soundEnabled && !isForeground)
        pendingActivityAlert = (title, body)
        refreshRinger()
        // Im Lautlos-Modus: Alarmton nur einmal abspielen (kein zweiter Durchlauf, keine Wiederholung)
        if soundEnabled { AlarmSound.shared.play(plays: ringerSilent == true ? 1 : 2) }
        AudioServicesPlayAlertSound(SystemSoundID(kSystemSoundID_Vibrate))
    }

    private func notifyRecovery(_ c: Double, from old: Level) {
        let what = old == .high ? "abgekühlt" : "wieder aufgewärmt"
        let content = UNMutableNotificationContent()
        content.title = "✅ Akkutemperatur wieder normal"
        content.body = "Der Akku hat sich \(what): \(Fmt.temp(c))."
        content.interruptionLevel = .passive
        content.threadIdentifier = "akkutemp.recovery"
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "akkutemp.recovery", content: content, trigger: nil))
    }

    // MARK: Mitteilungen

    func requestPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in
            Task { @MainActor in self.refreshNotificationSettings() }
        }
    }

    /// Liest die iOS-Mitteilungseinstellungen für AkkuTemp (für Warnhinweise in der App)
    func refreshNotificationSettings() {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let denied = settings.authorizationStatus == .denied
            let soundOff = settings.authorizationStatus == .authorized && settings.soundSetting == .disabled
            Task { @MainActor in
                self.permissionDenied = denied
                self.notificationSoundOff = soundOff
            }
        }
    }

    private func sendAlarmNotification(title: String, body: String, withSound: Bool) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        if withSound {
            content.sound = UNNotificationSound(named: UNNotificationSoundName(Self.soundFile))
        }
        content.interruptionLevel = .active
        content.threadIdentifier = "akkutemp.alarm"
        // Jede Alarm-Mitteilung bekommt eine eigene Kennung, damit iOS sie immer neu (mit Ton) zeigt
        let id = "akkutemp.alarm.\(UUID().uuidString)"
        deliveredIDs.append(id)
        if deliveredIDs.count > 20 { deliveredIDs.removeFirst(deliveredIDs.count - 20) }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil)) { error in
            let msg = error?.localizedDescription
            Task { @MainActor in self.lastDeliveryError = msg }
        }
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

    /// Mitteilung angetippt, „Gefunden“ gewählt oder weggewischt
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        if response.notification.request.content.categoryIdentifier == FindPhone.category {
            Task { @MainActor in
                FindPhone.shared.stop("found")
                completionHandler()
            }
        } else {
            completionHandler()
        }
    }
}
