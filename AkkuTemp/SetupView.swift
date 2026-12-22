import SwiftUI
import CoreLocation
import UserNotifications

/// Einrichtung beim ersten Start (und später, falls etwas fehlt):
/// Hintergrund-Modus, Standort „Immer“, Mitteilungen, Hintergrundaktualisierung.
struct SetupView: View {
    @EnvironmentObject private var monitor: TemperatureMonitor
    @ObservedObject private var location = LocationKeeper.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var notifStatus: UNAuthorizationStatus = .notDetermined
    @State private var bgRefresh = UIApplication.shared.backgroundRefreshStatus
    @State private var askedAlways = false
    let onClose: (_ later: Bool) -> Void

    init(onClose: @escaping (_ later: Bool) -> Void) {
        self.onClose = onClose
    }

    static var hasIsland: Bool {
        // Modelle mit Dynamic Island: iPhone 14 Pro (iPhone15,2) und neuer, außer iPhone SE / 16e
        let id = PowerMeter.modelIdentifier
        guard id.hasPrefix("iPhone") else { return false }
        let parts = id.dropFirst(6).split(separator: ",").compactMap { Int($0) }
        guard parts.count == 2 else { return false }
        let (major, minor) = (parts[0], parts[1])
        if id == "iPhone17,5" { return false }          // iPhone 16e
        if major == 15 { return (2...5).contains(minor) } // 14 Pro/Pro Max, 15/15 Plus
        return major >= 16
    }

    private var locationOK: Bool { location.status == .authorizedAlways || monitor.keepAudio }
    private var notifOK: Bool { notifStatus == .authorized || notifStatus == .provisional }
    private var bgOK: Bool { bgRefresh == .available }
    private var allOK: Bool { monitor.backgroundMode && locationOK && notifOK && bgOK }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Image(systemName: "thermometer.medium")
                            .font(.system(size: 40, weight: .semibold))
                            .foregroundStyle(.green)
                        Text("Damit AkkuTemp durchgehend misst – auch wenn du gerade etwas anderes machst oder das iPhone gesperrt ist –, braucht es diese Freigaben.")
                            .font(.subheadline)
                    }
                    .padding(.vertical, 4)
                }

                // 1. Standort
                Section {
                    step(done: monitor.backgroundMode && locationOK,
                         icon: monitor.keepAudio ? "speaker.wave.1.fill" : "location.fill",
                         title: monitor.keepAudio ? "Wachhalten: stille Audiowiedergabe" : "Standort: „Immer“",
                         detail: locationDetail) {
                        locationButton
                    }
                } footer: {
                    Text("AkkuTemp ruft deinen Standort nicht ab, speichert ihn nicht und schickt ihn nirgendwohin. iOS lässt eine App aber nur dann dauerhaft im Hintergrund weiterlaufen, wenn sie den Standortdienst nutzt. Ohne „Immer“ hält iOS AkkuTemp nach kurzer Zeit an – dann gibt es Lücken im Verlauf und auf der Website, und der Temperatur-Alarm kommt nicht\(Self.hasIsland ? ", auch die Dynamic Island bleibt stehen" : "").\nOhne Standort und ohne blauen Pfeil: in AkkuTemp unter „Wachhalten über“ auf „Stille Audiowiedergabe“ stellen.")
                }

                // 2. Mitteilungen
                Section {
                    step(done: notifOK, icon: "bell.badge.fill", title: "Mitteilungen",
                         detail: "Für den Temperatur-Alarm und den Hinweis, falls AkkuTemp einmal pausiert."
                            + (notifStatus == .denied ? "\nSo änderst du es: Einstellungen › AkkuTemp › Mitteilungen › „Mitteilungen erlauben“ ein." : "")) {
                        if notifStatus == .notDetermined {
                            Button("Erlauben") {
                                UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in
                                    Task { @MainActor in refresh() }
                                }
                            }
                        } else if !notifOK {
                            settingsButton
                        }
                    }
                }

                // 3. Hintergrundaktualisierung
                Section {
                    step(done: bgOK, icon: "arrow.clockwise.circle.fill", title: "Hintergrundaktualisierung",
                         detail: "Damit der Server AkkuTemp wieder anstoßen kann, falls iOS die App angehalten hat."
                            + (bgOK ? "" : "\nApps können das nicht selbst einschalten. So geht es:\n1. Einstellungen › AkkuTemp › „Hintergrundaktualisierung“ ein.\n2. Fehlt der Schalter oder ist er grau: Einstellungen › Allgemein › Hintergrundaktualisierung › „WLAN & Mobile Daten“.\n3. Stromsparmodus ausschalten – er stellt die Hintergrundaktualisierung ab.")) {
                        if !bgOK { settingsButton }
                    }
                }

                // 4. Wichtig: im Hintergrund offen lassen
                Section {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.title2)
                            .foregroundStyle(.orange)
                            .frame(width: 32)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("App im Hintergrund offen lassen").font(.headline)
                            Text("AkkuTemp misst nur, solange die App im Hintergrund geöffnet ist. Schiebe sie im App-Umschalter (vom unteren Rand nach oben wischen und halten) nicht nach oben weg – sonst stoppt die Messung, bis du AkkuTemp wieder öffnest.\nNach einem Neustart des iPhones oder wenn der Akku leer war, AkkuTemp einmal öffnen – iOS startet Apps nicht von selbst.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section {
                    Button {
                        onClose(!allOK)
                    } label: {
                        Text(allOK ? "Fertig" : "Später")
                            .frame(maxWidth: .infinity)
                            .fontWeight(.semibold)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(allOK ? .green : .gray)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }
            }
            .navigationTitle("Einrichtung")
            .onAppear {
                // Hintergrund-Modus der App automatisch einschalten (iOS fragt den Standort erst über „Erlauben“ ab)
                if !monitor.backgroundMode { monitor.backgroundMode = true }
                refresh()
            }
            .onChange(of: scenePhase) { _, p in if p == .active { refresh() } }
            .onChange(of: location.status) { _, _ in refresh() }
        }
        .interactiveDismissDisabled()
    }

    private var locationDetail: String {
        if monitor.keepAudio {
            return "Nicht nötig – AkkuTemp bleibt über stille Audiowiedergabe wach (kein blauer Pfeil). Umstellen: Einstellungen in AkkuTemp › „Wachhalten über“."
        }
        switch location.status {
        case .authorizedAlways:
            return location.precise ? "Erlaubt." : "Erlaubt. Tipp: „Genauer Standort“ einschalten, dann startet AkkuTemp auch nach kurzen Ortswechseln (100 m) neu."
        case .authorizedWhenInUse:
            return "Steht auf „Beim Verwenden“ – bitte auf „Immer“ ändern.\nFalls keine Abfrage kommt: Einstellungen › AkkuTemp › Standort › „Immer“ und „Genauer Standort“ ein."
        case .denied, .restricted:
            return "Nicht erlaubt.\nSo änderst du es: Einstellungen › AkkuTemp › Standort › „Immer“ und „Genauer Standort“ ein. Steht AkkuTemp dort nicht: Einstellungen › Datenschutz & Sicherheit › Ortungsdienste oben einschalten."
        default:
            return "Tippe auf „Erlauben“ und wähle „Beim Verwenden der App erlauben“. Danach auf „Immer“ ändern."
        }
    }

    @ViewBuilder private var locationButton: some View {
        if monitor.keepAudio {
            if !monitor.backgroundMode {
                Button("Hintergrund-Modus einschalten") { monitor.backgroundMode = true }
            }
        } else {
            locationButtonForStatus
        }
    }

    @ViewBuilder private var locationButtonForStatus: some View {
        switch location.status {
        case .notDetermined:
            Button("Erlauben") {
                monitor.backgroundMode = true   // startet den Standortdienst und damit die iOS-Abfrage
                location.start()
            }
        case .authorizedWhenInUse:
            if !askedAlways {
                Button("Auf „Immer“ ändern") {
                    askedAlways = true
                    if !monitor.backgroundMode { monitor.backgroundMode = true }
                    location.requestAlways()
                }
            } else {
                settingsButton
            }
        case .authorizedAlways:
            if !monitor.backgroundMode {
                Button("Hintergrund-Modus einschalten") { monitor.backgroundMode = true }
            } else if !location.precise {
                settingsButton
            }
        default:
            settingsButton
        }
    }

    private var settingsButton: some View {
        Button("Einstellungen öffnen") {
            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
        }
    }

    private func step<B: View>(done: Bool, icon: String, title: String, detail: String,
                               @ViewBuilder button: () -> B) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: icon).foregroundStyle(.blue).frame(width: 24)
                Text(title).font(.headline)
                Spacer()
                Image(systemName: done ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(done ? .green : .secondary)
                    .font(.title3)
            }
            Text(detail).font(.subheadline).foregroundStyle(.secondary)
            if !done { button().buttonStyle(.bordered) }
        }
        .padding(.vertical, 4)
    }

    private func refresh() {
        bgRefresh = UIApplication.shared.backgroundRefreshStatus
        UNUserNotificationCenter.current().getNotificationSettings { s in
            let st = s.authorizationStatus
            Task { @MainActor in notifStatus = st }
        }
    }

    /// Fehlt etwas? (für die automatische Anzeige beim Öffnen)
    @MainActor
    static func needsSetup(monitor: TemperatureMonitor) async -> Bool {
        let s = await UNUserNotificationCenter.current().notificationSettings()
        let notifOK = s.authorizationStatus == .authorized || s.authorizationStatus == .provisional
        return !monitor.backgroundMode
            || (LocationKeeper.shared.status != .authorizedAlways && !monitor.keepAudio)
            || !notifOK
            || UIApplication.shared.backgroundRefreshStatus != .available
    }
}
