import Foundation
import UIKit
import UserNotifications

/// Prüft auf der eigenen GitHub-Pages-Seite, ob eine neuere Version gebaut wurde,
/// und installiert sie auf Wunsch direkt (OTA, über die Ad-hoc-Installationsseite).
/// Daten und Einstellungen der App bleiben beim Update erhalten.
@MainActor
final class UpdateChecker: ObservableObject {
    static let shared = UpdateChecker()

    struct RemoteVersion: Decodable {
        let build: Int
        let version: String
        let date: String?
        let notes: String?
    }

    @Published private(set) var available: RemoteVersion?
    @Published private(set) var isChecking = false
    @Published private(set) var lastCheck: Date? = UserDefaults.standard.object(forKey: "update.lastCheck") as? Date
    @Published private(set) var lastError: String?
    /// Hinweis „Neues Update verfügbar“ beim Öffnen der App
    @Published var showPrompt = false
    private var lastOpenCheck: Date = .distantPast

    private var notifiedBuild: Int = UserDefaults.standard.integer(forKey: "update.notifiedBuild")

    let currentVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    let currentBuild = Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0") ?? 0

    /// z. B. https://dejay58.github.io/AkkuTemp
    let baseURL: URL? = {
        guard let repo = Bundle.main.object(forInfoDictionaryKey: "AKUpdateRepo") as? String,
              repo.contains("/"), !repo.contains("$") else { return nil }
        let parts = repo.split(separator: "/", maxSplits: 1).map(String.init)
        let owner = parts[0].lowercased()
        let name = parts[1]
        if name.lowercased() == "\(owner).github.io" { return URL(string: "https://\(owner).github.io") }
        return URL(string: "https://\(owner).github.io/\(name)")
    }()

    var installPageURL: URL? { baseURL }

    var installURL: URL? {
        guard let base = baseURL else { return nil }
        let manifest = base.appendingPathComponent("manifest.plist").absoluteString
        let enc = manifest.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? manifest
        return URL(string: "itms-services://?action=download-manifest&url=\(enc)")
    }

    private init() {}

    /// Prüft höchstens alle `minInterval` Sekunden (automatisch beim Öffnen / im Hintergrund).
    func checkIfDue(minInterval: TimeInterval = 3 * 3600) {
        if let last = lastCheck, Date().timeIntervalSince(last) < minInterval { return }
        Task { await check() }
    }

    /// Bei jedem Öffnen der App kurz prüfen; gibt es ein Update, einmal pro Öffnen nachfragen.
    func checkOnOpen() {
        guard Date().timeIntervalSince(lastOpenCheck) > 20 else { return }
        lastOpenCheck = Date()
        Task {
            await check()
            if available != nil, !isInstalling, UIApplication.shared.applicationState == .active {
                showPrompt = true
            }
        }
    }

    func check() async {
        guard let base = baseURL, !isChecking else { return }
        isChecking = true
        defer { isChecking = false }
        var comps = URLComponents(url: base.appendingPathComponent("version.json"), resolvingAgainstBaseURL: false)
        comps?.queryItems = [URLQueryItem(name: "t", value: String(Int(Date().timeIntervalSince1970)))]
        guard let url = comps?.url else { return }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 15)
        req.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        do {
            let (data, _) = try await URLSession.shared.data(for: req)
            let remote = try JSONDecoder().decode(RemoteVersion.self, from: data)
            lastError = nil
            lastCheck = Date()
            UserDefaults.standard.set(lastCheck, forKey: "update.lastCheck")
            if remote.build > currentBuild {
                available = remote
                notifyIfNeeded(remote)
            } else {
                available = nil
            }
        } catch {
            lastError = "Update-Prüfung fehlgeschlagen: \(error.localizedDescription)"
        }
    }

    /// Startet die Installation – iOS fragt „… möchte AkkuTemp installieren“.
    /// Solange AkkuTemp läuft, kann iOS die App nicht ersetzen („kann nicht installiert werden“).
    /// Deshalb: Daten sichern, Hintergrund-Dienste stoppen, Installationsdialog öffnen und die App beenden.
    /// Die Rückfrage von iOS bleibt auf dem Homescreen stehen.
    @Published private(set) var isInstalling = false

    static let restartNoteID = "akkutemp.restart"

    /// Nach dem Update startet iOS die neue Version nicht von selbst – ein Tipp auf diese Mitteilung genügt.
    /// Startet AkkuTemp vorher (geöffnet, Ortswechsel, Kurzbefehl), wird sie wieder gelöscht.
    static func scheduleRestartNote() {
        let content = UNMutableNotificationContent()
        content.title = "AkkuTemp"
        content.body = "Update fertig? Tippe hier, damit Messung und Upload weiterlaufen."
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        UNUserNotificationCenter.current().add(UNNotificationRequest(
            identifier: restartNoteID, content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 75, repeats: false)))
    }

    func install() {
        guard let url = installURL, !isInstalling else { return }
        isInstalling = true
        FullChargeTracker.shared.save()
        CycleEstimator.shared.save()
        TempStats.shared.save()
        AlarmSound.shared.stop()
        UIApplication.shared.open(url) { [weak self] opened in
            guard opened else {
                Task { @MainActor in self?.isInstalling = false }
                return
            }
            Task { @MainActor in
                Self.scheduleRestartNote()
                // Standort-Überwachung bewusst NICHT stoppen: so kann iOS die neue Version beim nächsten Ortswechsel selbst starten
                BackgroundKeeper.shared.stop()
                LocationKeeper.shared.endSession()
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                exit(0)
            }
        }
    }

    private func notifyIfNeeded(_ remote: RemoteVersion) {
        guard remote.build != notifiedBuild else { return }
        notifiedBuild = remote.build
        UserDefaults.standard.set(remote.build, forKey: "update.notifiedBuild")
        guard UIApplication.shared.applicationState != .active else { return }
        let content = UNMutableNotificationContent()
        content.title = "AkkuTemp-Update verfügbar"
        content.body = "Version \(remote.version) (Build \(remote.build)) – öffne die App zum Installieren."
        content.interruptionLevel = .passive
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "akkutemp.update", content: content, trigger: nil))
    }
}
