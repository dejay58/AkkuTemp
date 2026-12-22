import Foundation
import SwiftUI
import UIKit
import WidgetKit
import UserNotifications

/// Zentrale Messlogik der App: liest die Sensoren periodisch, führt den Verlauf,
/// aktualisiert Widget (über den gemeinsamen Speicher) und Live-Aktivität.
@MainActor
final class TemperatureMonitor: ObservableObject {
    /// Eine Instanz für die ganze App – wird auch beim Start im Hintergrund (Standort, Kurzbefehl) angelegt.
    static let shared = TemperatureMonitor()

    // MARK: Veröffentlichte Werte
    @Published private(set) var snapshot: TemperatureSnapshot?
    @Published private(set) var readings: [HIDSensors.Reading] = []
    @Published private(set) var sensorsAvailable = true
    @Published private(set) var thermalState: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState
    @Published private(set) var batteryLevel: Float = -1
    @Published private(set) var batteryState: UIDevice.BatteryState = .unknown
    @Published private(set) var history: [HistoryPoint] = []
    @Published private(set) var cycles: CycleInfo? = SharedStore.loadCycles()
    @Published private(set) var liveActivityActive = false
    @Published private(set) var power = PowerReading(watts: nil, kind: .pending, detail: "wird ermittelt …")
    private var levelRate = LevelRateEstimator()
    /// Höchste Ladeleistung seit dem Anstecken
    private var peakChargeW: Double?
    private var peakInputW: Double?
    @Published var lastError: String?

    // MARK: Einstellungen
    /// Hintergrund-Modus – bei neuer Installation automatisch an
    @Published var backgroundMode: Bool = UserDefaults.standard.object(forKey: "backgroundMode") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(backgroundMode, forKey: "backgroundMode")
            applyBackgroundKeepers()
            reschedule()
        }
    }
    /// Wachhalten im Hintergrund über stille Audiowiedergabe statt Standort (kein blauer Pfeil,
    /// kann nach einem Push auch selbst wieder starten). Optional, pro iPhone einstellbar.
    @Published var keepAudio: Bool = UserDefaults.standard.bool(forKey: "keepAudio") {
        didSet {
            UserDefaults.standard.set(keepAudio, forKey: "keepAudio")
            DiagLog.shared.log("Wachhalten über " + (keepAudio ? "stille Audiowiedergabe" : "Standort"))
            applyBackgroundKeepers()
        }
    }
    @Published var autoLiveActivity: Bool = UserDefaults.standard.bool(forKey: "autoLiveActivity") {
        didSet { UserDefaults.standard.set(autoLiveActivity, forKey: "autoLiveActivity") }
    }
    /// Mitteilung kurz bevor iOS die Live-Aktivität nach 8 Stunden beendet
    @Published var islandReminder: Bool = UserDefaults.standard.object(forKey: "islandReminder") as? Bool ?? true {
        didSet { UserDefaults.standard.set(islandReminder, forKey: "islandReminder") }
    }
    /// Ab diesem Alter wird die Live-Aktivität beim Öffnen der App frisch gestartet
    static let islandRefreshAge: TimeInterval = 4 * 3600
    /// Ab diesem Alter wird an das Verlängern erinnert (iOS-Grenze: 8 Stunden)
    static let islandReminderAge: TimeInterval = 7.5 * 3600
    private var remindedForStart: Date?
    private var islandRestartRunning = false
    /// Messintervall im Hintergrund (Sekunden) – bestimmt, wie oft Live-Aktivität,
    /// Widget und Alarm bei geschlossener App aktualisiert werden.
    @Published var backgroundInterval: Double = UserDefaults.standard.object(forKey: "bgInterval") as? Double ?? 30 {
        didSet {
            UserDefaults.standard.set(backgroundInterval, forKey: "bgInterval")
            reschedule()
        }
    }
    static let intervalOptions: [LabeledOption<Double>] = [
        LabeledOption(label: "5 Sek.", value: 5),
        LabeledOption(label: "10 Sek.", value: 10),
        LabeledOption(label: "30 Sek.", value: 30),
        LabeledOption(label: "1 Min.", value: 60),
        LabeledOption(label: "2 Min.", value: 120),
        LabeledOption(label: "5 Min.", value: 300)
    ]

    // MARK: Intern
    private var timer: Timer?
    private var isForeground = true
    private var lastWidgetReload: Date = .distantPast
    private var lastWidgetTemp: Double?
    private var lastSharedSave: Date = .distantPast
    private var lastTickAt: Date?

    private var scheduledInterval: TimeInterval = 0
    /// Bildschirm gesperrt (geschützte Daten nicht verfügbar)
    private var isLocked = false

    private static func isNight(_ d: Date = Date()) -> Bool { Calendar.current.component(.hour, from: d) < 6 }

    /// Messtakt nachts (0–6 Uhr) im Hintergrund
    static let nightInterval: TimeInterval = 1800

    /// Tatsächlicher Messtakt: im Vordergrund 5 s. Im Hintergrund das eingestellte Intervall,
    /// bei gesperrtem Bildschirm ×2, nachts (0–6 Uhr) alle 30 Min.; im Stromsparmodus mindestens 2 Min.
    private var interval: TimeInterval {
        if isForeground { return 5 }
        if Self.isNight() { return Self.nightInterval }
        let factor: Double = isLocked ? 2 : 1
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        return max(backgroundInterval * factor, lowPower ? 120 : 0)
    }

    /// Kurzbeschreibung für die Einstellungen, z. B. „alle 5 Min. · Nacht“
    var effectiveIntervalText: String {
        let wasFG = isForeground
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        let factor: Double = isLocked && !wasFG ? 2 : 1
        let v = Self.isNight() ? Self.nightInterval : max(backgroundInterval * factor, lowPower ? 120 : 0)
        let t = v < 60 ? "\(Int(v)) Sek." : (v.truncatingRemainder(dividingBy: 60) == 0 ? "\(Int(v / 60)) Min." : String(format: "%.1f Min.", v / 60))
        var why: [String] = []
        if Self.isNight() { why.append("Nacht") } else if isLocked && !wasFG { why.append("gesperrt ÷2") }
        if lowPower && v == 120 { why.append("Stromsparmodus") }
        return "alle \(t)" + (why.isEmpty ? "" : " · " + why.joined(separator: " · "))
    }

    private init() {
        // Beim Start im Hintergrund (z. B. von iOS nach Ortswechsel neu gestartet) nicht im 5-s-Takt messen
        isForeground = UIApplication.shared.applicationState != .background
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [UpdateChecker.restartNoteID])
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [UpdateChecker.restartNoteID])
        UIDevice.current.isBatteryMonitoringEnabled = true
        history = HistoryStore.shared.points
        NotificationCenter.default.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.thermalState = ProcessInfo.processInfo.thermalState }
        }
        isLocked = !UIApplication.shared.isProtectedDataAvailable
        let nc = NotificationCenter.default
        nc.addObserver(forName: UIApplication.protectedDataWillBecomeUnavailableNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.isLocked = true; self?.rescheduleIfNeeded() }
        }
        nc.addObserver(forName: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.isLocked = false; self?.rescheduleIfNeeded() }
        }
        nc.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.rescheduleIfNeeded() }
        }
        LocationKeeper.shared.onChange = { [weak self] in self?.applyBackgroundKeepers() }
        applyBackgroundKeepers()
        liveActivityActive = LiveActivityManager.shared.isActive
        tick()
        reschedule()
    }

    /// Hintergrund-Modus: bevorzugt Standortdienst (erlaubt Live-Aktivitäts-Updates),
    /// stille Audiowiedergabe nur als Ersatz, solange kein Standort erlaubt ist.
    /// Verlauf neu aus dem Speicher übernehmen (z. B. nach Ergänzung vom Server)
    func reloadHistory() {
        history = HistoryStore.shared.points
    }

    private func applyBackgroundKeepers() {
        guard backgroundMode else {
            LocationKeeper.shared.stop()
            BackgroundKeeper.shared.stop()
            return
        }
        if keepAudio {
            LocationKeeper.shared.stop()
            BackgroundKeeper.shared.start()
            return
        }
        // Die iOS-Standortabfrage erst nach der Erklärung in der Einrichtung zeigen
        LocationKeeper.shared.start(requestIfNeeded: UserDefaults.standard.bool(forKey: "setupSeen"))
        if LocationKeeper.shared.isAuthorized {
            BackgroundKeeper.shared.stop()
        } else {
            BackgroundKeeper.shared.start()
        }
    }

    /// Wachhalten neu anstoßen (nach Push, beim Öffnen, nach dem Einfrieren)
    func ensureKeepAlive() {
        guard backgroundMode else { return }
        if keepAudio {
            BackgroundKeeper.shared.ensureRunning()
        } else {
            LocationKeeper.shared.reassert()
        }
    }

    // MARK: Lebenszyklus

    func scenePhaseChanged(_ phase: ScenePhase) {
        switch phase {
        case .active:
            isForeground = true
            OpenReminder.appOpened()
            ensureKeepAlive()
            tick()
            reschedule()
            if autoLiveActivity { ensureFreshLiveActivity(startIfMissing: true) }
            liveActivityActive = LiveActivityManager.shared.isActive
            UpdateChecker.shared.checkOnOpen()
            AlarmManager.shared.refreshNotificationSettings()
            isLocked = false
            CloudUploader.shared.flush()   // beim Öffnen sofort aktuelle Werte an die Website
            ServerRestore.runIfNeeded()    // fehlende Daten (z. B. nach Neustart) vom Server holen
        case .background:
            isForeground = false
            CycleEstimator.shared.save()
            TempStats.shared.save()
            // Beim Verlassen der App sofort Widget mit dem neuesten Wert versorgen
            if let s = snapshot {
                SharedStore.saveSnapshot(s)
                WidgetCenter.shared.reloadAllTimelines()
                lastWidgetReload = Date()
            }
            reschedule()
        default:
            break
        }
    }

    private func reschedule() {
        timer?.invalidate()
        timer = nil
        // Im Hintergrund nur weiter messen, wenn der Hintergrund-Modus aktiv ist
        guard isForeground || backgroundMode else { return }
        let interval = self.interval
        scheduledInterval = interval
        CloudUploader.shared.measureInterval = interval
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        t.tolerance = interval * 0.2
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// Takt neu setzen, wenn sich Sperre, Stromsparmodus oder Tageszeit (0/6 Uhr) geändert haben
    private func rescheduleIfNeeded() {
        guard timer != nil, abs(interval - scheduledInterval) > 0.5 else { return }
        reschedule()
    }

    // MARK: Messung

    func tick() {
        // Lange keine Messung, obwohl die App lief? → sie war eingefroren. Protokollieren und neu anstoßen.
        let nowTick = Date()
        if let last = lastTickAt, !isForeground, backgroundMode,
           nowTick.timeIntervalSince(last) > max(180, scheduledInterval * 1.5 + 60) {
            DiagLog.shared.log("Messung fortgesetzt nach \(Int(nowTick.timeIntervalSince(last) / 60)) Min. Pause (App war eingefroren)")
            ensureKeepAlive()
        } else if backgroundMode, keepAudio {
            BackgroundKeeper.shared.ensureRunning()   // z. B. nach einem Anruf, falls iOS kein „Ende“ meldet
        }
        lastTickAt = nowTick
        let device = UIDevice.current
        batteryLevel = device.batteryLevel
        batteryState = device.batteryState
        thermalState = ProcessInfo.processInfo.thermalState
        levelRate.add(level: batteryLevel, charging: batteryState == .charging || batteryState == .full)
        FullChargeTracker.shared.update(level: batteryLevel, state: batteryState)
        CycleEstimator.shared.update(level: batteryLevel)

        guard let result = SensorAnalysis.readNow() else {
            sensorsAvailable = false
            return
        }
        sensorsAvailable = result.snapshot.batteryC != nil || result.snapshot.temperatureSensorCount > 0
        snapshot = result.snapshot
        TempStats.shared.record(result.snapshot)
        power = PowerMeter.reading(snapshot: result.snapshot, state: batteryState,
                                   estimator: levelRate, cycles: cycles)
        let plugged = batteryState == .charging || batteryState == .full
        if plugged {
            if power.kind == .measured, let w = power.watts, w > 0 {
                peakChargeW = max(peakChargeW ?? 0, w)
            }
            power.peakWatts = peakChargeW
            let snap = result.snapshot
            if let inW = snap.chargerInputW, inW > 0.3 {
                power.inputWatts = inW
                peakInputW = max(peakInputW ?? 0, inW)
            }
            power.wireless = snap.chargerInputV == nil && snap.wirelessInputV != nil
            power.adapterWatts = PowerMeter.adapterClass(peakInputW: peakInputW,
                                                         inputV: snap.chargerInputV ?? snap.wirelessInputV)
        } else {
            peakChargeW = nil
            peakInputW = nil
        }
        if isForeground { readings = result.readings }

        if HistoryStore.shared.add(result.snapshot,
                                   level: batteryLevel >= 0 ? Double(batteryLevel) * 100 : nil,
                                   plugged: batteryState == .unknown ? nil : plugged) {
            history = HistoryStore.shared.points
        }
        AlarmManager.shared.evaluate(result.snapshot.batteryC, isForeground: isForeground)
        publish(result.snapshot)
        CloudUploader.shared.record(snapshot: result.snapshot, power: power, level: batteryLevel,
                                    state: batteryState, thermal: thermalState,
                                    capacityWh: PowerMeter.capacityWh(cycles: cycles),
                                    soh: cycles?.maximumCapacityPercent,
                                    cycles: CycleEstimator.shared.estimate(cycles: cycles)?.value,
                                    lifetimeAvg: TempStats.shared.lifetimeAverage(
                                        cycles: cycles, hoursPerCycle: CycleEstimator.shared.hoursPerCycle)?.value)
        if isForeground {
            // Bleibt die App lange offen: laufende Anzeige rechtzeitig erneuern (kein Neustart-Versuch, falls aus)
            if autoLiveActivity { ensureFreshLiveActivity(startIfMissing: false) }
        } else {
            checkIslandExpiry()
        }
        if !isForeground { UpdateChecker.shared.checkIfDue(minInterval: 6 * 3600) }
        rescheduleIfNeeded()
    }

    /// Verteilt den Messwert an Widget (Keychain + Reload) und Live-Aktivität – gedrosselt.
    private func publish(_ s: TemperatureSnapshot) {
        let now = Date()
        if now.timeIntervalSince(lastSharedSave) >= 15 {
            SharedStore.saveSnapshot(s)
            lastSharedSave = now
        }

        // Widget-Neuladen: sobald sich der angezeigte Wert (0,1 °C) ändert – höchstens im
        // eingestellten Intervall (mind. 30 s) –, sonst spätestens alle 5 Minuten.
        let changed = abs((s.batteryC ?? 0) - (lastWidgetTemp ?? -100)) >= 0.1
        let minGap: TimeInterval = changed ? max(30, isForeground ? 30 : interval) : 300
        if now.timeIntervalSince(lastWidgetReload) >= minGap {
            SharedStore.saveSnapshot(s)
            WidgetCenter.shared.reloadAllTimelines()
            lastWidgetReload = now
            lastWidgetTemp = s.batteryC
        }

        Task { await LiveActivityManager.shared.update(with: s) }
    }

    // MARK: Live-Aktivität

    func startLiveActivity() {
        guard let s = snapshot else { lastError = "Noch kein Messwert vorhanden."; return }
        guard LiveActivityManager.shared.isEnabledInSettings else {
            lastError = "Live-Aktivitäten sind deaktiviert. Aktiviere sie unter Einstellungen › AkkuTemp › Live-Aktivitäten."
            return
        }
        do {
            try LiveActivityManager.shared.start(with: s)
        } catch {
            lastError = "Live-Aktivität konnte nicht gestartet werden: \(error.localizedDescription)"
        }
        liveActivityActive = LiveActivityManager.shared.isActive
    }

    /// Live-Aktivität starten, falls keine läuft – oder frisch starten, wenn sie älter als 4 Std. ist.
    /// (Funktioniert nur, solange die App im Vordergrund ist – iOS-Regel.)
    func ensureFreshLiveActivity(startIfMissing: Bool) {
        guard !islandRestartRunning else { return }
        let manager = LiveActivityManager.shared
        if !manager.isActive {
            if startIfMissing { startLiveActivity() }
            return
        }
        guard let started = manager.startedAt,
              Date().timeIntervalSince(started) > Self.islandRefreshAge,
              let s = snapshot,
              manager.isEnabledInSettings else { return }
        islandRestartRunning = true
        Task {
            do {
                try await manager.restart(with: s)
                UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["akkutemp.island"])
            } catch {
                lastError = "Live-Aktivität konnte nicht neu gestartet werden: \(error.localizedDescription)"
            }
            liveActivityActive = manager.isActive
            islandRestartRunning = false
        }
    }

    /// Im Hintergrund: kurz vor Ablauf der 8 Stunden eine stille Mitteilung schicken.
    /// Antippen öffnet die App – die startet die Anzeige dann frisch.
    private func checkIslandExpiry() {
        guard islandReminder, let started = LiveActivityManager.shared.startedAt,
              Date().timeIntervalSince(started) > Self.islandReminderAge,
              remindedForStart != started else { return }
        remindedForStart = started
        let content = UNMutableNotificationContent()
        content.title = "Dynamic Island endet bald"
        content.body = "iOS beendet die Temperaturanzeige nach 8 Stunden. Tippe hier, um sie zu verlängern."
        content.interruptionLevel = .passive
        content.threadIdentifier = "akkutemp.island"
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "akkutemp.island", content: content, trigger: nil))
    }

    func stopLiveActivity() {
        Task {
            await LiveActivityManager.shared.stop()
            liveActivityActive = false
        }
    }

    // MARK: Ladezyklen-Import

    func importAnalytics(from url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            let info = try AnalyticsParser.parse(data: data, fileName: url.lastPathComponent)
            cycles = info
            SharedStore.saveCycles(info)
            WidgetCenter.shared.reloadAllTimelines()
            if info.looksLikeWatch {
                lastError = "Achtung: Diese Datei scheint von deiner Apple Watch zu stammen. Nimm die Datei deines iPhones."
            }
        } catch {
            lastError = error.localizedDescription
        }
    }

    func importAnalytics(text: String) {
        do {
            let info = try AnalyticsParser.parse(text: text, fileName: "Zwischenablage")
            cycles = info
            SharedStore.saveCycles(info)
            WidgetCenter.shared.reloadAllTimelines()
        } catch {
            lastError = error.localizedDescription
        }
    }

    func clearHistory() {
        HistoryStore.shared.clear()
        history = []
    }

    // MARK: Hilfen für die Anzeige

    var thermalStateText: String {
        switch thermalState {
        case .nominal: return "Normal"
        case .fair: return "Erhöht"
        case .serious: return "Hoch – Leistung evtl. reduziert"
        case .critical: return "Kritisch – Leistung stark reduziert"
        @unknown default: return "Unbekannt"
        }
    }

    var batteryText: String {
        guard batteryLevel >= 0 else { return "–" }
        let pct = Int((batteryLevel * 100).rounded())
        switch batteryState {
        case .charging: return "\(pct) % · lädt"
        case .full: return "\(pct) % · voll"
        case .unplugged: return "\(pct) %"
        default: return "\(pct) %"
        }
    }
}
