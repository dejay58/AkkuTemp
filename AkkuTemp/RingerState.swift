import Foundation

/// Erkennt, ob das iPhone im Lautlos-Modus ist (Schalter bzw. Aktionstaste).
///
/// iOS hat dafür keine offizielle Schnittstelle. Gelesen wird der Systemzustand
/// „com.apple.springboard.ringerstate“ über libnotify (0 = lautlos, 1 = Klingeln).
/// Die Funktionen werden – wie bei den Sensoren – zur Laufzeit geladen.
/// Liefert `nil`, wenn der Zustand nicht lesbar ist (dann verhält sich der Alarm wie bisher).
@MainActor
enum RingerState {
    private typealias RegisterCheckFn = @convention(c) (UnsafePointer<CChar>, UnsafeMutablePointer<Int32>) -> UInt32
    private typealias GetStateFn = @convention(c) (Int32, UnsafeMutablePointer<UInt64>) -> UInt32

    private static var token: Int32?
    private static var failed = false

    private static let functions: (register: RegisterCheckFn, getState: GetStateFn)? = {
        guard let handle = dlopen(nil, RTLD_NOW),
              let reg = dlsym(handle, "notify_register_check"),
              let get = dlsym(handle, "notify_get_state") else { return nil }
        return (unsafeBitCast(reg, to: RegisterCheckFn.self),
                unsafeBitCast(get, to: GetStateFn.self))
    }()

    /// true = lautlos, false = Klingeln, nil = unbekannt
    static func isSilent() -> Bool? {
        guard !failed, let fn = functions else { return nil }
        if token == nil {
            var t: Int32 = -1
            let status = "com.apple.springboard.ringerstate".withCString { fn.register($0, &t) }
            guard status == 0, t >= 0 else { failed = true; return nil }
            token = t
        }
        guard let t = token else { return nil }
        var state: UInt64 = 0
        guard fn.getState(t, &state) == 0 else { return nil }
        return state == 0
    }
}
