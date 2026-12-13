import Foundation

/// Schutz vor Datenverlust nach einem Neustart des iPhones.
///
/// Startet iOS die App nach einem Neustart im Hintergrund, BEVOR das iPhone zum ersten Mal entsperrt
/// wurde (z. B. durch Ortswechsel oder Push), sind die gespeicherten Dateien noch verschlüsselt und
/// nicht lesbar. Früher hat die App dann mit leeren Daten weitergemacht und beim Speichern Verlauf,
/// All-Time-Werte und Zyklenzählung überschrieben (13.12.2026). Jetzt beendet sie sich in diesem Fall
/// sofort – nach dem Entsperren startet sie ein Kurzbefehl, Push oder Ortswechsel wieder normal.
enum BootGuard {
    static let isBeforeFirstUnlock: Bool = {
        let fm = FileManager.default
        let dir = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let url = dir.appendingPathComponent("unlock-probe")
        if fm.fileExists(atPath: url.path) {
            return (try? Data(contentsOf: url)) == nil
        }
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data("ok".utf8).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return false
        } catch {
            return true
        }
    }()
}

/// Liest eine Datei und meldet, ob sie zwar existiert, aber (noch) nicht lesbar ist.
/// In dem Fall darf sie keinesfalls überschrieben werden.
enum SafeFile {
    static func read(_ url: URL) -> (data: Data?, locked: Bool) {
        guard FileManager.default.fileExists(atPath: url.path) else { return (nil, false) }
        do { return (try Data(contentsOf: url), false) } catch { return (nil, true) }
    }
}
