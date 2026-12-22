import Foundation
import AVFoundation

/// Optionaler Hintergrund-Modus: spielt dauerhaft Stille ab (gemischt mit anderer Audiowiedergabe),
/// damit iOS die App im Hintergrund nicht einfriert. So können Live-Aktivität und Widget
/// laufend aktualisiert werden. Kostet etwas Akku – deshalb nur auf Wunsch aktiv.
///
/// Hinweis: Für den App Store wäre das nicht zulässig; für eine private Ad-hoc-App funktioniert es.
final class BackgroundKeeper {
    static let shared = BackgroundKeeper()

    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private(set) var isRunning = false
    private var observers: [NSObjectProtocol] = []

    private init() {
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            guard let self, self.isRunning else { return }
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            if raw == AVAudioSession.InterruptionType.ended.rawValue {
                self.restart()
            }
        })
        observers.append(nc.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self, self.isRunning else { return }
            self.restart()
        })
        observers.append(nc.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] note in
            // Nur reagieren, wenn UNSERE Engine dadurch gestoppt wurde (verhindert Neustart-Schleifen)
            guard let self, self.isRunning, let engine = self.engine,
                  (note.object as AnyObject?) === engine, !engine.isRunning else { return }
            self.restart()
        })
    }

    /// Läuft die Wiedergabe wirklich? Sonst neu starten (z. B. nach einem Push-Start oder Anruf).
    func ensureRunning() {
        if isRunning, let engine, engine.isRunning, player?.isPlaying == true { return }
        restart()
    }

    func start() {
        guard !isRunning else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)

            let engine = AVAudioEngine()
            let player = AVAudioPlayerNode()
            engine.attach(player)
            guard let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2) else { return }
            engine.connect(player, to: engine.mainMixerNode, format: format)

            let frames: AVAudioFrameCount = 44_100
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return }
            buffer.frameLength = frames
            if let channels = buffer.floatChannelData {
                for ch in 0..<Int(format.channelCount) {
                    memset(channels[ch], 0, Int(frames) * MemoryLayout<Float>.size)
                }
            }
            player.scheduleBuffer(buffer, at: nil, options: .loops, completionHandler: nil)
            engine.prepare()
            try engine.start()
            player.play()

            self.engine = engine
            self.player = player
            isRunning = true
            DiagLog.shared.log("Stille Audiowiedergabe gestartet")
        } catch {
            DiagLog.shared.log("Stille Audiowiedergabe konnte nicht starten: \(error.localizedDescription)")
            stop()
        }
    }

    func stop() {
        player?.stop()
        engine?.stop()
        player = nil
        engine = nil
        isRunning = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func restart() {
        player?.stop()
        engine?.stop()
        player = nil
        engine = nil
        isRunning = false
        start()
    }
}
