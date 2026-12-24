import Foundation
import AVFoundation

/// Spielt den Alarmton (alarm.wav) über die App selbst ab.
/// Kategorie „Wiedergabe“: klingt auch im Lautlos-Modus und im Hintergrund
/// (solange die App im Hintergrund-Modus läuft). Lautstärke = Medienlautstärke.
@MainActor
final class AlarmSound: NSObject, AVAudioPlayerDelegate {
    static let shared = AlarmSound()

    private var player: AVAudioPlayer?
    private(set) var lastError: String?

    var isPlaying: Bool { player?.isPlaying ?? false }

    /// - Parameter plays: wie oft der ca. 9 s lange Ton hintereinander gespielt wird (0 = Dauerschleife)
    func play(plays: Int = 2) {
        guard let url = Bundle.main.url(forResource: "alarm", withExtension: "wav") else {
            lastError = "Alarmton fehlt im App-Paket"
            return
        }
        do {
            let session = AVAudioSession.sharedInstance()
            // Gleiche Einstellung wie der Hintergrund-Modus → keine Unterbrechung
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
            player?.stop()
            let p = try AVAudioPlayer(contentsOf: url)
            p.numberOfLoops = plays <= 0 ? -1 : plays - 1
            p.volume = 1.0
            p.delegate = self
            p.prepareToPlay()
            if p.play() {
                player = p
                lastError = nil
            } else {
                lastError = "Wiedergabe wurde von iOS abgelehnt"
            }
        } catch {
            lastError = error.localizedDescription
        }
    }

    func stop() {
        player?.stop()
        player = nil
        deactivateIfIdle()
    }

    private func deactivateIfIdle() {
        guard player == nil, !BackgroundKeeper.shared.isRunning else { return }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            self.player = nil
            self.deactivateIfIdle()
        }
    }
}
