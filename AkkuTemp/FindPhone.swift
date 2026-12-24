import Foundation
import SwiftUI
import AVFoundation
import AudioToolbox
import MediaPlayer
import UserNotifications

/// „iPhone finden“ über die Website: Der Server schickt eine Mitteilung (mit Alarmton) und weckt
/// AkkuTemp im Hintergrund. Die App spielt dann den Alarmton als Dauerton (auch im Lautlos-Modus),
/// vibriert und dreht die Lautstärke auf – bis die Mitteilung weggedrückt, die App geöffnet und
/// „Gefunden“ getippt oder auf der Website „Ton stoppen“ gedrückt wird (spätestens nach 30 Min.).
@MainActor
final class FindPhone: ObservableObject {
    static let shared = FindPhone()
    nonisolated static let category = "AKKUTEMP_FIND"
    nonisolated static let foundAction = "AKKUTEMP_FOUND"

    @Published private(set) var ringing = false
    private var startedAt: Date?
    private var vibrateTimer: Timer?
    private var pollTimer: Timer?
    private var savedVolume: Float?
    private var volumeView: MPVolumeView?
    private static let maxDuration: TimeInterval = 30 * 60

    private static var endpoint: URL { CloudUploader.endpoint.deletingLastPathComponent().appendingPathComponent("find.php") }

    /// Mitteilungs-Kategorie mit „Gefunden“-Taste; Wegwischen meldet sich ebenfalls bei der App
    nonisolated static func registerCategory() {
        let found = UNNotificationAction(identifier: foundAction, title: "Gefunden – Ton aus", options: [])
        let cat = UNNotificationCategory(identifier: category, actions: [found], intentIdentifiers: [],
                                         options: [.customDismissAction])
        UNUserNotificationCenter.current().getNotificationCategories { existing in
            var all = existing.filter { $0.identifier != category }
            all.insert(cat)
            UNUserNotificationCenter.current().setNotificationCategories(all)
        }
    }

    func start() {
        guard !ringing else { return }
        ringing = true
        startedAt = Date()
        DiagLog.shared.log("iPhone finden: Dauerton gestartet")
        raiseVolume()
        AlarmSound.shared.play(plays: 0)   // 0 = Dauerschleife
        AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
        vibrateTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
            Task { @MainActor in
                AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
                // Falls iOS die Wiedergabe unterbrochen hat (z. B. Anruf): neu starten
                if FindPhone.shared.ringing, !AlarmSound.shared.isPlaying { AlarmSound.shared.play(plays: 0) }
            }
        }
        report("ringing")
        pollTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in
            Task { @MainActor in FindPhone.shared.poll() }
        }
    }

    /// - Parameter state: „found“ (am iPhone weggedrückt), „stopped“ (über die Website), „timeout“
    func stop(_ state: String) {
        guard ringing else {
            // App war nicht aktiv (z. B. beendet) und die Mitteilung wurde angetippt: trotzdem „gefunden“ melden
            if state == "found" { removeNotifications(); report(state) }
            return
        }
        ringing = false
        vibrateTimer?.invalidate(); vibrateTimer = nil
        pollTimer?.invalidate(); pollTimer = nil
        AlarmSound.shared.stop()
        restoreVolume()
        removeNotifications()
        DiagLog.shared.log("iPhone finden: Ton beendet (\(state == "found" ? "gefunden" : state == "stopped" ? "über die Website" : "nach 30 Min."))")
        report(state)
    }

    private func poll() {
        guard ringing else { return }
        if let s = startedAt, Date().timeIntervalSince(s) > Self.maxDuration { stop("timeout"); return }
        report("ringing")
    }

    /// Status an den Server; Antwort enthält, ob die Website „Ton stoppen“ gedrückt hat
    private func report(_ state: String) {
        let key = Bundle.main.object(forInfoDictionaryKey: "AkkuTempIngestKey") as? String ?? ""
        guard !key.isEmpty else { return }
        var req = URLRequest(url: Self.endpoint)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 10
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["key": key, "device": CloudUploader.shared.deviceID, "state": state])
        URLSession.shared.dataTask(with: req) { data, _, _ in
            guard let data, let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  obj["stop"] as? Bool == true else { return }
            Task { @MainActor in FindPhone.shared.stop("stopped") }
        }.resume()
    }

    private func removeNotifications() {
        let center = UNUserNotificationCenter.current()
        center.getDeliveredNotifications { list in
            let ids = list.filter { $0.request.content.categoryIdentifier == FindPhone.category }.map { $0.request.identifier }
            center.removeDeliveredNotifications(withIdentifiers: ids)
        }
    }

    // MARK: Lautstärke (Medienlautstärke kurz auf Maximum, danach zurück)

    private func raiseVolume() {
        savedVolume = AVAudioSession.sharedInstance().outputVolume
        setSystemVolume(1.0)
    }

    private func restoreVolume() {
        if let v = savedVolume { setSystemVolume(v) }
        savedVolume = nil
    }

    private func setSystemVolume(_ value: Float) {
        let view = volumeView ?? MPVolumeView(frame: CGRect(x: -2000, y: -2000, width: 10, height: 10))
        volumeView = view
        if view.superview == nil {
            let window = UIApplication.shared.connectedScenes
                .compactMap { ($0 as? UIWindowScene)?.windows.first }
                .first
            window?.addSubview(view)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            (view.subviews.first { $0 is UISlider } as? UISlider)?.setValue(value, animated: false)
        }
    }
}

/// Bildschirm während der Suche
struct FindOverlay: View {
    @ObservedObject var find = FindPhone.shared

    var body: some View {
        if find.ringing {
            ZStack {
                Color.red.opacity(0.92).ignoresSafeArea()
                VStack(spacing: 28) {
                    Image(systemName: "bell.and.waves.left.and.right.fill")
                        .font(.system(size: 80, weight: .bold))
                        .symbolEffect(.pulse)
                    Text("iPhone wird gesucht")
                        .font(.largeTitle.bold())
                    Button {
                        find.stop("found")
                    } label: {
                        Text("Gefunden – Ton aus")
                            .font(.title2.bold())
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 18)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.white)
                    .foregroundStyle(.red)
                    .padding(.horizontal, 32)
                }
                .foregroundStyle(.white)
            }
            .transition(.opacity)
        }
    }
}
