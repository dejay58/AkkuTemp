import SwiftUI
import Charts
import UniformTypeIdentifiers
import UIKit

struct ContentView: View {
    @EnvironmentObject private var monitor: TemperatureMonitor
    @EnvironmentObject private var alarm: AlarmManager
    @EnvironmentObject private var updater: UpdateChecker
    @ObservedObject private var location = LocationKeeper.shared
    @Environment(\.scenePhase) private var setupScenePhase
    @State private var showSetup = false
    @ObservedObject private var fullCharge = FullChargeTracker.shared
    @ObservedObject private var uploader = CloudUploader.shared
    @ObservedObject private var cycleEstimator = CycleEstimator.shared
    @ObservedObject private var stats = TempStats.shared
    @State private var statPopover: String?
    @State private var showImporter = false
    @State private var range: HistoryRange = .day
    @State private var selectedDate: Date?
    @AppStorage("tileOrder") private var tileOrderRaw = ""
    @State private var arranging = false

    var body: some View {
        NavigationStack {
            List {
                if arranging {
                    arrangeSection
                } else {
                    bannerSection
                    ForEach(tileOrder) { tile in
                        tileView(tile)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .environment(\.editMode, .constant(arranging ? .active : .inactive))
            .animation(.default, value: arranging)
            .toolbar {
                if arranging {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Standard") { tileOrderRaw = "" }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Fertig") { arranging = false }.fontWeight(.semibold)
                    }
                }
            }
            .onAppear {
                alarm.refreshNotificationSettings()
                alarm.refreshRinger()
            }
            .navigationTitle("AkkuTemp")
            .refreshable { monitor.tick() }
            .fileImporter(isPresented: $showImporter, allowedContentTypes: [.item, .data, .text]) { result in
                if case .success(let url) = result { monitor.importAnalytics(from: url) }
            }
            .alert("Hinweis", isPresented: Binding(get: { monitor.lastError != nil },
                                                   set: { if !$0 { monitor.lastError = nil } })) {
                Button("OK", role: .cancel) { monitor.lastError = nil }
            } message: {
                Text(monitor.lastError ?? "")
            }
        }
        .fullScreenCover(isPresented: $showSetup) {
            SetupView { later in
                UserDefaults.standard.set(true, forKey: "setupSeen")
                UserDefaults.standard.set(later ? Date().addingTimeInterval(24 * 3600) : Date.distantPast, forKey: "setupSnooze")
                showSetup = false
            }
            .environmentObject(monitor)
        }
        .task { await checkSetup() }
        .onChange(of: setupScenePhase) { _, p in if p == .active { Task { await checkSetup() } } }
        .alert("Neues Update verfügbar", isPresented: $updater.showPrompt) {
            Button("Jetzt installieren") { updater.install() }
            Button("Später", role: .cancel) {}
        } message: {
            if let r = updater.available {
                Text("Version \(r.version) (Build \(r.build))\(r.notes.map { "\n\($0)" } ?? "")\n\nInstalliert ist Version \(updater.currentVersion) (Build \(updater.currentBuild)).")
            }
        }
    }

    // MARK: - Kacheln anordnen (lange drücken → verschieben)

    enum Tile: String, CaseIterable, Identifiable {
        case header, details, history, usage, alarm, display, fullCharge, online, cycles, update, about
        var id: String { rawValue }
        var title: String {
            switch self {
            case .header: return "Akkutemperatur"
            case .details: return "Weitere Werte"
            case .history: return "Verlauf"
            case .usage: return "Verbrauch"
            case .alarm: return "Alarm"
            case .display: return "Anzeige"
            case .fullCharge: return "Volladungen"
            case .online: return "Online"
            case .cycles: return "Ladezyklen"
            case .update: return "Update"
            case .about: return "Info"
            }
        }
        var icon: String {
            switch self {
            case .header: return "thermometer.medium"
            case .details: return "list.bullet"
            case .history: return "chart.xyaxis.line"
            case .usage: return "bolt"
            case .alarm: return "bell"
            case .display: return "platter.filled.top.iphone"
            case .fullCharge: return "battery.100percent"
            case .online: return "icloud.and.arrow.up"
            case .cycles: return "arrow.triangle.2.circlepath"
            case .update: return "arrow.down.circle"
            case .about: return "info.circle"
            }
        }
    }

    private var tileOrder: [Tile] {
        var order = tileOrderRaw.split(separator: ",").compactMap { Tile(rawValue: String($0)) }
        for t in Tile.allCases where !order.contains(t) { order.append(t) }
        var seen = Set<Tile>()
        return order.filter { seen.insert($0).inserted }
    }

    @ViewBuilder
    private func tileView(_ tile: Tile) -> some View {
        switch tile {
        case .header: headerSection.contextMenu { arrangeMenu }
        case .details: detailsSection.contextMenu { arrangeMenu }
        case .history: historySection          // Diagramm: Menü nur an der Min/Ø/Max-Zeile (Wischen bleibt frei)
        case .usage: usageSection.contextMenu { arrangeMenu }
        case .alarm: alarmSection.contextMenu { arrangeMenu }
        case .display: displaySection.contextMenu { arrangeMenu }
        case .fullCharge: fullChargeSection.contextMenu { arrangeMenu }
        case .online: onlineSection.contextMenu { arrangeMenu }
        case .cycles: cyclesSection.contextMenu { arrangeMenu }
        case .update: updateSection.contextMenu { arrangeMenu }
        case .about: aboutSection.contextMenu { arrangeMenu }
        }
    }

    @ViewBuilder
    private var arrangeMenu: some View {
        Button {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            arranging = true
        } label: {
            Label("Kacheln verschieben", systemImage: "arrow.up.arrow.down")
        }
    }

    private var arrangeSection: some View {
        Section {
            ForEach(tileOrder) { tile in
                Label(tile.title, systemImage: tile.icon)
                    .padding(.vertical, 6)
            }
            .onMove { from, to in
                var order = tileOrder
                order.move(fromOffsets: from, toOffset: to)
                tileOrderRaw = order.map(\.rawValue).joined(separator: ",")
            }
        } header: {
            Text("Zum Verschieben ziehen")
        }
    }

    // MARK: - Banner (Alarm / Update)

    @ViewBuilder
    private var bannerSection: some View {
        if alarm.enabled && alarm.level != .normal {
            Section {
                HStack(spacing: 12) {
                    Image(systemName: alarm.level == .high ? "flame.fill" : "snowflake")
                        .font(.title)
                        .symbolEffect(.pulse, isActive: !alarm.acknowledged)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("ALARM: \(alarm.levelText)").font(.headline)
                        Text(alarm.level == .high
                             ? "Schwelle \(Fmt.temp(alarm.highThreshold)) erreicht"
                             : "Schwelle \(Fmt.temp(alarm.lowThreshold)) erreicht")
                            .font(.caption)
                    }
                    Spacer()
                    if !alarm.acknowledged {
                        Button("Quittieren") { alarm.acknowledge() }
                            .buttonStyle(.borderedProminent)
                            .tint(.white.opacity(0.25))
                    } else {
                        Image(systemName: "checkmark.circle.fill")
                    }
                }
                .foregroundStyle(.white)
                .listRowBackground(alarm.level == .high ? Color.red : Color.blue)
            }
        }
        if let remote = updater.available {
            Section {
                HStack(spacing: 12) {
                    Image(systemName: "arrow.down.app.fill").font(.title)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Update verfügbar").font(.headline)
                        Text("Version \(remote.version) (Build \(remote.build))").font(.caption)
                    }
                    Spacer()
                    Button("Installieren") { updater.install() }
                        .buttonStyle(.borderedProminent)
                        .tint(.white.opacity(0.25))
                }
                .foregroundStyle(.white)
                .listRowBackground(Color.indigo)
            }
        }
    }

    // MARK: - Alarm

    private static let repeatOptions: [LabeledOption<Int>] = [
        LabeledOption(label: "Nur einmal", value: 0),
        LabeledOption(label: "Jede Minute", value: 1),
        LabeledOption(label: "Alle 5 Min.", value: 5),
        LabeledOption(label: "Alle 10 Min.", value: 10),
        LabeledOption(label: "Alle 30 Min.", value: 30)
    ]

    private var alarmSection: some View {
        Section {
            Toggle(isOn: $alarm.enabled) {
                Label("Temperatur-Alarm", systemImage: "bell.badge.fill")
            }
            if alarm.enabled {
                Stepper(value: $alarm.highThreshold, in: (alarm.lowThreshold + 2)...60, step: 0.5) {
                    LabeledContent {
                        Text(Fmt.temp(alarm.highThreshold)).monospacedDigit().foregroundStyle(.red)
                    } label: {
                        Label("Obere Schwelle", systemImage: "thermometer.high")
                    }
                }
                Stepper(value: $alarm.lowThreshold, in: -20...(alarm.highThreshold - 2), step: 0.5) {
                    LabeledContent {
                        Text(Fmt.temp(alarm.lowThreshold)).monospacedDigit().foregroundStyle(.cyan)
                    } label: {
                        Label("Untere Schwelle", systemImage: "thermometer.low")
                    }
                }
                Picker(selection: $alarm.repeatMinutes) {
                    ForEach(Self.repeatOptions) { option in Text(option.label).tag(option.value) }
                } label: {
                    Label("Wiederholen", systemImage: "repeat")
                }
                Toggle(isOn: $alarm.soundEnabled) {
                    Label("Ton", systemImage: "speaker.wave.2.fill")
                }
                Toggle(isOn: $alarm.notifyOnRecovery) {
                    Label("Entwarnung melden", systemImage: "checkmark.seal")
                }
                Button {
                    alarm.test(current: monitor.snapshot?.batteryC)
                } label: {
                    Label("Probealarm auslösen", systemImage: "bell.and.waves.left.and.right")
                }
                Button {
                    alarm.testDelayed(seconds: 15, current: monitor.snapshot?.batteryC)
                } label: {
                    if let at = alarm.delayedTestAt {
                        Label {
                            Text("Probealarm in \(Text(timerInterval: Date()...at, countsDown: true)) – jetzt App schließen oder sperren")
                        } icon: {
                            Image(systemName: "timer")
                        }
                    } else {
                        Label("Probealarm in 15 Sek. (zum Test im Hintergrund)", systemImage: "timer")
                    }
                }
                .disabled(alarm.delayedTestAt != nil)
                if let last = alarm.lastCheck {
                    LabeledContent {
                        Text(last, format: .dateTime.hour().minute().second())
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    } label: {
                        Label(alarm.lastCheckInBackground ? "Letzte Prüfung (Hintergrund)" : "Letzte Prüfung",
                              systemImage: "checkmark.shield")
                    }
                }
                ringerRow
                if let err = alarm.lastDeliveryError {
                    Label("Mitteilung fehlgeschlagen: \(err)", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
                if alarm.notificationSoundOff {
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    } label: {
                        Label("Töne für AkkuTemp-Mitteilungen sind aus – in Einstellungen › Mitteilungen einschalten",
                              systemImage: "speaker.slash.fill")
                            .foregroundStyle(.orange)
                    }
                }
                if alarm.permissionDenied {
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    } label: {
                        Label("Mitteilungen sind aus – in Einstellungen erlauben", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }
                if !monitor.backgroundMode {
                    Button {
                        monitor.backgroundMode = true
                    } label: {
                        Label("Hintergrund-Modus einschalten (nötig für Alarm bei geschlossener App)",
                              systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }
            }
        } header: {
            Text("Alarm")
        }
    }

    /// Zeile „Lautlos-Modus“ in der Alarm-Kachel
    private var ringerRow: some View {
        let silent: Bool? = alarm.ringerSilent
        let text: String
        if silent == true {
            text = "an – Alarm nur 1×"
        } else if silent == false {
            text = "aus – Alarm wiederholt"
        } else {
            text = "nicht erkennbar"
        }
        let color: Color = silent == true ? .orange : .gray
        let icon: String = silent == true ? "bell.slash.fill" : "bell.fill"
        return LabeledContent {
            Text(text).foregroundColor(color)
        } label: {
            Label("Lautlos-Modus", systemImage: icon)
        }
    }

    // MARK: - Kopf: große Temperaturanzeige

    private var headerSection: some View {
        Section {
            VStack(spacing: 12) {
                let c = monitor.snapshot?.batteryC
                let frozen = (c ?? 1) < 0
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: frozen ? "snowflake" : "thermometer.medium")
                        .font(.system(size: 34, weight: .semibold))
                        .foregroundStyle(Fmt.color(c))
                    Text(Fmt.temp(c))
                        .font(.system(size: 60, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .animation(.default, value: c)
                        .foregroundStyle(frozen ? Color.cyan : Color.primary)
                }
                // Unter 0°: Anzeige blinkt, rundherum hängen Eiszapfen
                .phaseAnimator(frozen ? [1.0, 0.2] : [1.0]) { content, phase in
                    content.opacity(phase)
                } animation: { _ in .easeInOut(duration: 0.55) }
                .padding(.horizontal, frozen ? 14 : 0)
                .padding(.vertical, frozen ? 6 : 0)
                .background {
                    if frozen {
                        RoundedRectangle(cornerRadius: 14)
                            .strokeBorder(LinearGradient(colors: [.white.opacity(0.9), .cyan.opacity(0.6)],
                                                         startPoint: .top, endPoint: .bottom), lineWidth: 2)
                            .background(RoundedRectangle(cornerRadius: 14).fill(Color.cyan.opacity(0.08)))
                    }
                }
                .overlay(alignment: .bottom) {
                    if frozen { IcicleRow(seed: 3).frame(height: 22).offset(y: 22).padding(.horizontal, 10) }
                }
                .padding(.bottom, frozen ? 16 : 0)
                Text(Fmt.verdict(c))
                    .font(.headline)
                    .foregroundStyle(Fmt.color(c))

                if let c {
                    Gauge(value: min(max(c, 0), 50), in: 0...50) {
                        EmptyView()
                    } currentValueLabel: {
                        EmptyView()
                    } minimumValueLabel: {
                        Text("0°").font(.caption2)
                    } maximumValueLabel: {
                        Text("50°").font(.caption2)
                    }
                    .gaugeStyle(.accessoryLinear)
                    .tint(Gradient(colors: [.cyan, .green, .green, .yellow, .orange, .red]))
                }

                if let s = monitor.snapshot {
                    Text("Akkutemperatur · Median aus \(s.batterySensorCount) Akkusensor\(s.batterySensorCount == 1 ? "" : "en")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    headerStats
                } else if !monitor.sensorsAvailable {
                    Text("Keine Temperatursensoren gefunden. Dieses iPhone/iOS stellt die Sensoren eventuell nicht bereit.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .padding(.top, (monitor.snapshot?.batteryC ?? 1) < 0 ? 22 : 0)
            .overlay(alignment: .top) {
                if (monitor.snapshot?.batteryC ?? 1) < 0 {
                    IcicleRow(seed: 0).frame(height: 30).padding(.top, -6)
                }
            }
        }
    }

    // MARK: - Min/Max

    private func deg(_ v: Double) -> String {
        v.formatted(.number.precision(.fractionLength(1))) + "°"
    }

    /// „24 h ↓ 28,1° ↑ 33,4°“ und „All Time ↓ 18,0° ↑ 41,2°“
    @ViewBuilder
    private func statsLines(_ f: TempStats.Field) -> some View {
        let _ = stats.revision
        if let r = stats.last24h(f) {
            Text("24 h  ↓ \(deg(r.min))  ↑ \(deg(r.max))")
                .font(.caption2).monospacedDigit().foregroundStyle(.secondary)
        }
        if let r = stats.allTime(f) {
            Text("All Time  ↓ \(deg(r.min))  ↑ \(deg(r.max))")
                .font(.caption2).monospacedDigit().foregroundStyle(.secondary)
        }
    }

    private var headerStats: some View {
        let _ = stats.revision
        let life = stats.lifetimeAverage(cycles: monitor.cycles, hoursPerCycle: cycleEstimator.hoursPerCycle)
        let d24 = stats.last24h(.battery)
        let rec = stats.allTime(.battery)
        return Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 3) {
            GridRow {
                Text("Durchschnitt:").fontWeight(.semibold)
                Text("24 h: \(degOrDash(stats.average24h(.battery)))")
                Text("All Time: \(degOrDash(life?.value))")
            }
            GridRow {
                Text("Min:").fontWeight(.semibold)
                tappableStat("24 h: ", d24?.min, d24?.minDate, id: "min24", title: "Min. der letzten 24 h")
                tappableStat("All Time: ", rec?.min, rec?.minDate, id: "minRec", title: "Kälteste Akkutemperatur")
            }
            GridRow {
                Text("Max:").fontWeight(.semibold)
                tappableStat("24 h: ", d24?.max, d24?.maxDate, id: "max24", title: "Max. der letzten 24 h")
                tappableStat("All Time: ", rec?.max, rec?.maxDate, id: "maxRec", title: "Heißeste Akkutemperatur")
            }
        }
        .font(.caption)
        .monospacedDigit()
        .foregroundStyle(.secondary)
    }

    private func degOrDash(_ v: Double?) -> String { v.map(deg) ?? "–" }

    /// Wert, der beim Antippen den Zeitpunkt zeigt – sieht genauso aus wie normaler Text.
    @ViewBuilder
    private func tappableStat(_ prefix: String, _ value: Double?, _ date: Date?, id: String, title: String) -> some View {
        let text = Text(prefix + degOrDash(value))
        if let value, let date {
            text
                .contentShape(Rectangle())
                .onTapGesture { statPopover = id }
                .popover(isPresented: Binding(
                    get: { statPopover == id },
                    set: { if !$0 { statPopover = nil } }
                )) {
                    VStack(spacing: 4) {
                        Text(title).font(.subheadline).fontWeight(.semibold)
                        Text(deg(value)).font(.title3).fontWeight(.bold).monospacedDigit()
                        Text(date.formatted(.dateTime.weekday(.wide).day().month(.wide).year()))
                            .font(.footnote)
                        Text(date.formatted(date: .omitted, time: .standard) + " Uhr")
                            .font(.footnote).monospacedDigit()
                    }
                    .padding()
                    .presentationCompactAdaptation(.popover)
                }
        } else {
            text
        }
    }

    // MARK: - Details

    /// Zeile für eine Sensorgruppe: Durchschnitt groß, Spanne (min – max) klein darunter
    private func groupRow(_ title: String, icon: String, avg: Double?, max: Double?, min: Double?, count: Int?,
                          field: TempStats.Field) -> some View {
        LabeledContent {
            VStack(alignment: .trailing, spacing: 1) {
                Text(Fmt.temp(avg ?? max)).monospacedDigit()
                if let count, count > 1 {
                    Text("Ø aus \(count) Sensoren")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                statsLines(field)
            }
        } label: {
            Label(title, systemImage: icon)
        }
    }

    private var detailsSection: some View {
        Section("Weitere Werte") {
            LabeledContent {
                VStack(alignment: .trailing, spacing: 1) {
                    Text(Fmt.temp(monitor.snapshot?.chargerC)).monospacedDigit()
                    statsLines(.charger)
                }
            } label: {
                Label("Ladechip", systemImage: "bolt.fill")
            }
            if let b = monitor.snapshot?.batteryBoardC {
                LabeledContent {
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(Fmt.temp(b)).monospacedDigit()
                        Text("TG0B").font(.caption2).foregroundStyle(.secondary)
                        statsLines(.batteryBoard)
                    }
                } label: {
                    Label("Akku-Elektronik", systemImage: "minus.plus.batteryblock")
                }
            }
            groupRow("Platine", icon: "square.grid.3x3.square",
                     avg: monitor.snapshot?.boardAvgC,
                     max: monitor.snapshot?.boardMaxC, min: monitor.snapshot?.boardMinC,
                     count: monitor.snapshot?.boardCount, field: .board)
            groupRow("Power-Chip", icon: "cpu.fill",
                     avg: monitor.snapshot?.pmuAvgC,
                     max: monitor.snapshot?.pmuMaxC, min: monitor.snapshot?.pmuMinC,
                     count: monitor.snapshot?.pmuCount, field: .pmu)
            LabeledContent {
                VStack(alignment: .trailing, spacing: 1) {
                    Text(Fmt.temp(monitor.snapshot?.nandC)).monospacedDigit()
                    statsLines(.nand)
                }
            } label: {
                Label("Speicher", systemImage: "internaldrive.fill")
            }
            LabeledContent {
                Text(monitor.thermalStateText)
            } label: {
                Label("Systemwärme (iOS)", systemImage: "cpu")
            }
            LabeledContent {
                Text(monitor.batteryText).monospacedDigit()
            } label: {
                Label("Akkustand", systemImage: "battery.75percent")
            }
            LabeledContent {
                VStack(alignment: .trailing, spacing: 2) {
                    Text(Fmt.signedWatts(monitor.power.watts))
                        .monospacedDigit()
                        .fontWeight(.semibold)
                        .foregroundStyle(powerColor(monitor.power.watts))
                    if let type = monitor.power.chargeType {
                        Text(type)
                            .font(.caption)
                            .fontWeight(.medium)
                            .foregroundColor(chargeTypeColor(type))
                    }
                    if let adapter = adapterText {
                        Text(adapter)
                            .font(.caption)
                            .monospacedDigit()
                    }
                    if let extra = powerExtraText {
                        Text(extra)
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Text(monitor.power.detail)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                }
            } label: {
                Label("Laden/Entladen", systemImage: "bolt.batteryblock.fill")
            }
        }
    }

    /// „Netzteil mind. 20 W · liefert 18,4 W“
    private var adapterText: String? {
        let p = monitor.power
        guard monitor.batteryState == .charging || monitor.batteryState == .full else { return nil }
        let name = p.wireless ? "Ladegerät" : "Netzteil"
        var parts: [String] = []
        if let a = p.adapterWatts { parts.append("\(name) mind. \(Int(a)) W") }
        if let i = p.inputWatts { parts.append((parts.isEmpty ? "\(name) liefert " : "liefert ") + Fmt.watts(i)) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// „Wirkungsgrad 88 % · Max. 24,8 W“
    private var powerExtraText: String? {
        var parts: [String] = []
        if let e = monitor.power.efficiency {
            parts.append("Wirkungsgrad \(Int((e * 100).rounded())) %")
        }
        if let p = monitor.power.peakWatts, p > 0 {
            parts.append("Max. " + Fmt.watts(p))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func chargeTypeColor(_ type: String) -> Color {
        if type.hasPrefix("Schnell") { return .orange }
        if type.hasPrefix("Kabellos") { return .teal }
        return .blue
    }

    private func powerColor(_ w: Double?) -> Color {
        guard let w, abs(w) >= 0.05 else { return .secondary }
        return w > 0 ? .green : .red
    }

    // MARK: - Anzeige außerhalb der App

    private var displaySection: some View {
        Section {
            Toggle(isOn: Binding(
                get: { monitor.liveActivityActive },
                set: { $0 ? monitor.startLiveActivity() : monitor.stopLiveActivity() }
            )) {
                Label("Live-Aktivität (Dynamic Island)", systemImage: "capsule.fill")
            }
            Toggle(isOn: $monitor.autoLiveActivity) {
                Label("Automatisch starten & erneuern", systemImage: "arrow.clockwise")
            }
            Toggle(isOn: $monitor.islandReminder) {
                Label("Erinnern, bevor die Anzeige endet", systemImage: "bell.badge")
            }
            Toggle(isOn: $monitor.backgroundMode) {
                Label("Hintergrund-Modus", systemImage: "moon.zzz.fill")
            }
            if monitor.backgroundMode {
                Picker(selection: $monitor.keepAudio) {
                    Text("Standort").tag(false)
                    Text("Stille Audiowiedergabe").tag(true)
                } label: {
                    Label("Wachhalten über", systemImage: "bolt.horizontal.circle")
                }
                Picker(selection: $monitor.backgroundInterval) {
                    ForEach(TemperatureMonitor.intervalOptions) { option in Text(option.label).tag(option.value) }
                } label: {
                    Label("Aktualisierung im Hintergrund", systemImage: "timer")
                }
                LabeledContent {
                    Text(monitor.effectiveIntervalText).monospacedDigit()
                } label: {
                    Label("Gerade im Hintergrund", systemImage: "gauge.with.dots.needle.33percent")
                }
                .font(.subheadline)
                if monitor.keepAudio {
                    Label("Kein blauer Pfeil, startet nach einem Push selbst wieder · braucht etwas mehr Akku",
                          systemImage: "speaker.wave.1")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else if location.isDenied {
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    } label: {
                        Label("Standort ist nicht erlaubt – die Dynamic Island aktualisiert sich dann nicht im Hintergrund. Hier antippen › Standort › „Immer“.",
                              systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                } else if location.status == .authorizedWhenInUse {
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    } label: {
                        Label("Tipp: Standort auf „Immer“ stellen – dann verschwindet die blaue Standortanzeige.",
                              systemImage: "location.circle")
                    }
                } else if location.status == .authorizedAlways {
                    Label("Dynamic Island wird im Hintergrund aktualisiert", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                }
            }
        } header: {
            Text("Neben der Uhr anzeigen")
        }
    }

    // MARK: - Verlauf

    enum HistoryRange: String, CaseIterable, Identifiable {
        case hour = "1 Std", day = "24 Std", week = "7 Tage"
        var id: String { rawValue }
        var seconds: TimeInterval {
            switch self { case .hour: 3600; case .day: 86_400; case .week: 604_800 }
        }
    }

    /// Achsenbeschriftung: nur Uhrzeit (bei 7 Tagen der Wochentag, sonst wären die Zeiten mehrdeutig)
    private var axisTimeFormat: Date.FormatStyle {
        range == .week ? .dateTime.weekday(.abbreviated) : .dateTime.hour().minute()
    }

    /// Ablesezeile: Uhrzeit (bei 7 Tagen mit Wochentag)
    private var pointTimeFormat: Date.FormatStyle {
        range == .week ? .dateTime.weekday(.abbreviated).hour().minute() : .dateTime.hour().minute()
    }

    /// Messpunkt, der der gewählten Zeit am nächsten liegt (Punkte sind zeitlich sortiert)
    private func nearestPoint(to date: Date?, in pts: [HistoryPoint]) -> HistoryPoint? {
        guard let date, !pts.isEmpty else { return nil }
        var lo = 0, hi = pts.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if pts[mid].date < date { lo = mid + 1 } else { hi = mid }
        }
        let candidates = [pts[lo], pts[max(lo - 1, 0)]]
        return candidates.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
    }

    // MARK: Farbige Kurve

    struct ChartPt: Identifiable { let id: Int; let date: Date; let c: Double }
    struct ColorSegment: Identifiable { let id: Int; let color: Color; let points: [ChartPt] }
    /// Datenlücke: gestrichelte Verbindung vom letzten Wert davor zum ersten danach
    struct GapSegment: Identifiable { let id: Int; let from: ChartPt; let to: ChartPt }
    struct ChartParts { var segments: [ColorSegment] = []; var gaps: [GapSegment] = []; var dots: [ChartPt] = [] }

    /// Ab wann zwei Messpunkte als Lücke gelten: tagsüber 10 Min.
    /// Nachts (Fenster 23:30–6:35, 0–6 Uhr wird planmäßig seltener gemessen) gibt es keine Lücke,
    /// solange in dieser Nacht überhaupt Werte zwischen 0 und 6 Uhr da sind – nur eine ganz leere
    /// Nacht wird gestrichelt.
    static func isGap(_ a: Date, _ b: Date, nightsWithData: Set<Date>) -> Bool {
        if b.timeIntervalSince(a) <= 10 * 60 { return false }
        let cal = Calendar.current
        // Nacht, zu der b gehört: ab 23:30 zählt schon die folgende Nacht
        let startB = cal.startOfDay(for: b)
        let night = b.timeIntervalSince(startB) >= 23.5 * 3600
            ? (cal.date(byAdding: .day, value: 1, to: startB) ?? startB) : startB
        let winStart = night.addingTimeInterval(-30 * 60)
        let winEnd = night.addingTimeInterval(6 * 3600 + 35 * 60)
        if a >= winStart && b <= winEnd && nightsWithData.contains(night) { return false }
        return true
    }

    /// Nächte (Tagesbeginn), in denen zwischen 0 und 6 Uhr mindestens ein Wert gemessen wurde
    static func nightsWithData(_ pts: [HistoryPoint]) -> Set<Date> {
        let cal = Calendar.current
        var s = Set<Date>()
        for p in pts where cal.component(.hour, from: p.date) < 6 { s.insert(cal.startOfDay(for: p.date)) }
        return s
    }

    /// Grenzen wie bei Fmt.color: unter 15 kalt, 35 warm, 38 heiß, 42 sehr heiß
    private static let colorBounds: [Double] = [15, 35, 38, 42]

    private static func zone(_ c: Double) -> Int { colorBounds.filter { c >= $0 }.count }

    /// Zerlegt den Verlauf in einfarbige Abschnitte; beim Überschreiten einer Grenze wird der
    /// Schnittpunkt eingefügt, damit die Linie ohne Lücke die Farbe wechselt.
    static func chartParts(_ pts: [HistoryPoint]) -> ChartParts {
        var parts = ChartParts()
        guard let first = pts.first else { return parts }
        var segs: [ColorSegment] = []
        var cur: [ChartPt] = []
        var n = 0
        var curZone = zone(first.batteryC)
        func push(_ d: Date, _ c: Double) { cur.append(ChartPt(id: n, date: d, c: c)); n += 1 }
        func close(next zone: Int) {
            let sample: [Double] = [10, 25, 36, 40, 50]   // ein Wert je Farbbereich
            if cur.count >= 2 { segs.append(ColorSegment(id: segs.count, color: Fmt.color(sample[curZone]), points: cur)) }
            else if cur.count == 1 { parts.dots.append(cur[0]) }   // einzelner Wert zwischen zwei Lücken
            cur = []; curZone = zone
        }
        let nights = nightsWithData(pts)
        push(first.date, first.batteryC)
        for (a, b) in zip(pts, pts.dropFirst()) {
            let zb = zone(b.batteryC)
            if isGap(a.date, b.date, nightsWithData: nights) {
                // Lücke: Kurve hier unterbrechen und gestrichelt verbinden
                close(next: zb)
                // Kennungen müssen im ganzen Diagramm eindeutig sein (Swift Charts stürzt sonst ab)
                let g = parts.gaps.count
                parts.gaps.append(GapSegment(id: g,
                                             from: ChartPt(id: -(2 * g + 1), date: a.date, c: a.batteryC),
                                             to: ChartPt(id: -(2 * g + 2), date: b.date, c: b.batteryC)))
                push(b.date, b.batteryC)
                continue
            }
            if zb != curZone {
                // alle überschrittenen Grenzen der Reihe nach
                let up = zb > curZone
                var z = curZone
                while z != zb {
                    let bound = colorBounds[up ? z : z - 1]
                    let f = (bound - a.batteryC) / (b.batteryC - a.batteryC)
                    let t = a.date.addingTimeInterval(b.date.timeIntervalSince(a.date) * min(max(f, 0), 1))
                    push(t, bound)
                    z += up ? 1 : -1
                    close(next: z)
                    push(t, bound)
                }
            }
            push(b.date, b.batteryC)
        }
        close(next: curZone)
        parts.segments = segs
        return parts
    }

    /// Einrichtung zeigen: beim ersten Start, und später, wenn etwas fehlt („Später“ = 24 Std. Ruhe)
    private func checkSetup() async {
        guard !showSetup else { return }
        let needs = await SetupView.needsSetup(monitor: monitor)
        let first = !UserDefaults.standard.bool(forKey: "setupSeen")
        let snooze = UserDefaults.standard.object(forKey: "setupSnooze") as? Date ?? .distantPast
        if !needs {
            UserDefaults.standard.set(true, forKey: "setupSeen")
        } else if first || Date() > snooze {
            showSetup = true
        }
    }

    private var historySection: some View {
        Section {
            Picker("Zeitraum", selection: $range) {
                ForEach(HistoryRange.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)

            let pts = monitor.history.filter { $0.date >= Date().addingTimeInterval(-range.seconds) }
            if pts.count < 2 {
                Text("Noch zu wenige Messpunkte. Die App speichert einen Wert pro Minute, solange sie läuft (oder im Hintergrund-Modus).")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .contextMenu { arrangeMenu }
            } else {
                let selected = nearestPoint(to: selectedDate, in: pts)

                // Ablesezeile: zeigt den Wert unter dem Finger
                HStack(spacing: 6) {
                    if let sel = selected {
                        Text(sel.date, format: pointTimeFormat)
                            .foregroundStyle(.secondary)
                        Text(Fmt.temp(sel.batteryC))
                            .fontWeight(.semibold)
                            .foregroundStyle(Fmt.color(sel.batteryC))
                    } else {
                        Image(systemName: "hand.point.up.left")
                            .foregroundStyle(.secondary)
                        Text("Zum Ablesen über das Diagramm streichen")
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .font(.subheadline)
                .monospacedDigit()
                .frame(height: 22)

                let parts = Self.chartParts(pts)
                Chart {
                    // Kurve in den Farben der Temperaturanzeige (an den Grenzen exakt umgefärbt)
                    ForEach(parts.segments) { seg in
                        ForEach(seg.points) { p in
                            LineMark(x: .value("Zeit", p.date), y: .value("°C", p.c),
                                     series: .value("Abschnitt", "s\(seg.id)"))
                                .interpolationMethod(.linear)
                                .foregroundStyle(seg.color)
                                .lineStyle(StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
                        }
                    }
                    // Datenlücken: gestrichelt
                    ForEach(parts.gaps) { gap in
                        ForEach([gap.from, gap.to], id: \.id) { p in
                            LineMark(x: .value("Zeit", p.date), y: .value("°C", p.c),
                                     series: .value("Abschnitt", "g\(gap.id)"))
                                .interpolationMethod(.linear)
                                .foregroundStyle(Color.gray.opacity(0.8))
                                .lineStyle(StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [4, 4]))
                        }
                    }
                    ForEach(parts.dots) { p in
                        PointMark(x: .value("Zeit", p.date), y: .value("°C", p.c))
                            .foregroundStyle(Fmt.color(p.c))
                            .symbolSize(14)
                    }
                    if let sel = selected {
                        RuleMark(x: .value("Auswahl", sel.date))
                            .foregroundStyle(Color.gray.opacity(0.6))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                        PointMark(x: .value("Zeit", sel.date), y: .value("°C", sel.batteryC))
                            .foregroundStyle(Fmt.color(sel.batteryC))
                            .symbolSize(70)
                    }
                }
                .chartXSelection(value: $selectedDate)
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: range == .hour ? 5 : 4)) { _ in
                        AxisGridLine()
                        AxisTick()
                        AxisValueLabel(format: axisTimeFormat)
                            .font(.caption)
                            .foregroundStyle(Color.primary)
                    }
                }
                .chartYAxis {
                    AxisMarks { _ in
                        AxisGridLine()
                        AxisValueLabel()
                            .font(.caption)
                            .foregroundStyle(Color.primary)
                    }
                }
                .chartYAxisLabel("°C")
                .frame(height: 200)
                .onChange(of: range) { _, _ in selectedDate = nil }

                let values = pts.map(\.batteryC)
                HStack {
                    Text("Min \(Fmt.temp(values.min()))")
                    Spacer()
                    Text("Ø \(Fmt.temp(values.reduce(0, +) / Double(values.count)))")
                    Spacer()
                    Text("Max \(Fmt.temp(values.max()))")
                }
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .contextMenu { arrangeMenu }
            }
        } header: {
            Text("Verlauf")
        } footer: {
            if !monitor.history.isEmpty {
                Button("Verlauf löschen", role: .destructive) { monitor.clearHistory() }
                    .font(.footnote)
            }
        }
    }

    // MARK: - Volladungen (100 %)

    private var fullChargeSection: some View {
        Section {
            LabeledContent {
                Text("\(fullCharge.count)×").monospacedDigit().fontWeight(.semibold)
            } label: {
                Label("Auf 100 % geladen", systemImage: "battery.100percent.bolt")
            }
            LabeledContent {
                VStack(alignment: .trailing, spacing: 1) {
                    Text("\(fullCharge.minutesAtFull) Min.").monospacedDigit().fontWeight(.semibold)
                    if fullCharge.minutesAtFull >= 60 {
                        Text(FullChargeTracker.durationText(minutes: fullCharge.minutesAtFull))
                            .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
            } label: {
                Label("Zeit bei 100 %", systemImage: "clock.badge.checkmark")
            }
            if let at = fullCharge.currentFullSince {
                LabeledContent {
                    Text("seit \(at.formatted(date: .omitted, time: .shortened))")
                        .monospacedDigit().foregroundStyle(.green)
                } label: {
                    Label("Gerade bei 100 %", systemImage: "bolt.fill")
                }
            }
        } header: {
            Text("Volladungen")
        }
    }

    // MARK: - Online-Ansicht

    private var onlineSection: some View {
        Section {
            Link(destination: CloudUploader.dashboard) {
                Label("ki.dronepix.at/iPhoneAkku", systemImage: "safari")
            }
            LabeledContent {
                TextField(CloudUploader.modelName, text: $uploader.deviceName)
                    .multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.words)
                    .submitLabel(.done)
            } label: {
                Label("Gerätename", systemImage: "iphone")
            }
            Group {
                if !uploader.isConfigured {
                    Text("Kein Upload-Schlüssel in dieser Version.").font(.caption).foregroundStyle(.orange)
                } else if let err = uploader.lastError {
                    Text("Fehler: \(err)\(uploader.pending > 1 ? " · \(uploader.pending) Werte warten" : "")")
                        .font(.caption).foregroundStyle(.orange)
                } else if let last = uploader.lastSuccess {
                    Text("Zuletzt gesendet: \(last.formatted(date: .omitted, time: .shortened)) · Upload \(uploader.uploadIntervalText)")
                        .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            // Neustart per stiller Push-Mitteilung braucht die Hintergrundaktualisierung
            if UIApplication.shared.backgroundRefreshStatus != .available {
                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                } label: {
                    Label("Hintergrundaktualisierung ist aus – ohne sie kann der Server AkkuTemp nicht neu starten. Tippen zum Einschalten.",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            } else if uploader.pushToken == nil {
                Text("Neustart per Push: noch nicht angemeldet\(uploader.pushError.map { " (\($0))" } ?? "")")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } header: {
            Text("Online-Ansicht")
        }
    }

    // MARK: - Verbrauch (Wh im Akkubetrieb)

    private var usageSection: some View {
        let cap = PowerMeter.capacityWh(cycles: monitor.cycles)
        let wins = EnergyUsage.compute(monitor.history, capacityWh: cap)
        return Section {
            Grid(alignment: .trailing, horizontalSpacing: 14, verticalSpacing: 6) {
                ForEach(wins) { w in
                    GridRow {
                        Text(w.hours == 1 ? "1 Std." : "\(w.hours) Std.")
                            .gridColumnAlignment(.leading)
                            .foregroundStyle(.secondary)
                        Text(String(format: "%.1f Wh", w.wh).replacingOccurrences(of: ".", with: ","))
                            .fontWeight(.semibold)
                        Text(String(format: "%.0f %%", w.percent))
                            .foregroundStyle(.secondary)
                        Text(w.averageW.map { String(format: "Ø %.2f W", $0).replacingOccurrences(of: ".", with: ",") } ?? "–")
                            .foregroundStyle(.secondary)
                    }
                    .opacity(w.partial ? 0.55 : 1)
                }
            }
            .font(.subheadline)
            .monospacedDigit()
        } header: {
            Text("Verbrauch im Akkubetrieb")
        }
    }

    // MARK: - Ladezyklen

    private var cyclesSection: some View {
        Section {
            if let est = cycleEstimator.estimate(cycles: monitor.cycles) {
                LabeledContent {
                    VStack(alignment: .trailing, spacing: 1) {
                        Text("≈ " + est.value.formatted(.number.precision(.fractionLength(1))))
                            .monospacedDigit().fontWeight(.semibold)
                        Text(cycleEstimateDetail(est))
                            .font(.caption2).monospacedDigit().foregroundStyle(.secondary)
                            .multilineTextAlignment(.trailing)
                    }
                } label: {
                    Label("Ladezyklen jetzt", systemImage: "arrow.triangle.2.circlepath")
                }
                .id(cycleEstimator.revision)
            }
            if let c = monitor.cycles {
                LabeledContent("Ladezyklen (Datei)", value: c.cycleCount.map(String.init) ?? "–")
                LabeledContent("SOH", value: c.maximumCapacityPercent.map { "\($0) %" } ?? "–")
                if let n = c.nominalChargeCapacity {
                    LabeledContent("Nennkapazität aktuell", value: "\(n) mAh")
                }
                if let r = c.rawMaxCapacity {
                    LabeledContent("Rohkapazität (max.)", value: "\(r) mAh")
                }
                if c.averageTemperatureC != nil || c.maximumTemperatureC != nil {
                    LabeledContent("Ø-Temperatur (Datei)", value: Fmt.temp(c.averageTemperatureC, decimals: 0))
                    LabeledContent("Min / Max (Datei)",
                                   value: "\(Fmt.temp(c.minimumTemperatureC)) / \(Fmt.temp(c.maximumTemperatureC))")
                }
                VStack(alignment: .leading, spacing: 2) {
                    if let ts = c.fileTimestamp { Text("Stand der Datei: \(ts)") }
                    if let os = c.osVersion { Text("System: \(os)") }
                    Text("Importiert: \(c.importedAt.formatted(date: .abbreviated, time: .shortened))")
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            } else {
                Text("Noch keine Daten. Importiere die neueste Analysedatei deines iPhones.")
                    .foregroundStyle(.secondary)
            }

            Button {
                showImporter = true
            } label: {
                Label("Analysedatei aus „Dateien“ importieren", systemImage: "doc.badge.plus")
            }
            Button {
                if let s = UIPasteboard.general.string { monitor.importAnalytics(text: s) }
                else { monitor.lastError = "Die Zwischenablage enthält keinen Text." }
            } label: {
                Label("Aus Zwischenablage einfügen", systemImage: "doc.on.clipboard")
            }

            DisclosureGroup("So bekommst du die Datei") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("1. Einstellungen › Datenschutz & Sicherheit › Analyse & Verbesserungen › „iPhone-Analyse teilen“ einschalten (danach ggf. 1 Tag warten).")
                    Text("2. Dort auf „Analysedaten“ tippen.")
                    Text("3. Die neueste Datei „Analytics-JJJJ-MM-TT-….ips.ca.synced“ öffnen.")
                    Text("4. Oben rechts auf Teilen tippen › AkkuTemp wählen. Alternativ „In Dateien sichern“ und hier importieren.")
                }
                .font(.footnote)
            }
        } header: {
            Text("Ladezyklen & Akkuzustand")
        }
    }

    private func cycleEstimateDetail(_ e: CycleEstimator.Estimate) -> String {
        let added = e.added.formatted(.number.precision(.fractionLength(1)))
        let day = e.anchor.formatted(.dateTime.day().month(.twoDigits))
        var text = e.base.map { "geschätzt · \($0) (Datei \(day)) + \(added)" } ?? "seit \(day) gezählt: \(added)"
        if e.base != nil, e.anchor < cycleEstimator.countingSince.addingTimeInterval(-3600) {
            text += " · Zählung erst ab " + cycleEstimator.countingSince.formatted(.dateTime.day().month(.twoDigits))
        }
        return text
    }

    // MARK: - Updates

    private var updateSection: some View {
        Section {
            LabeledContent("Installiert", value: "Version \(updater.currentVersion) (Build \(updater.currentBuild))")
            if let remote = updater.available {
                LabeledContent("Verfügbar", value: "Version \(remote.version) (Build \(remote.build))")
                if let notes = remote.notes, !notes.isEmpty {
                    Text(notes).font(.caption).foregroundStyle(.secondary)
                }
                Button {
                    updater.install()
                } label: {
                    Label(updater.isInstalling ? "App wird geschlossen …" : "Update jetzt installieren",
                          systemImage: "arrow.down.circle.fill")
                }
                .disabled(updater.isInstalling)
                Text("AkkuTemp schließt sich dabei – danach „Installieren“ bestätigen.")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            Button {
                Task { await updater.check() }
            } label: {
                HStack {
                    Label("Nach Updates suchen", systemImage: "arrow.clockwise")
                    if updater.isChecking { Spacer(); ProgressView() }
                }
            }
            .disabled(updater.isChecking)
            if let last = updater.lastCheck {
                Text("Zuletzt geprüft: \(last.formatted(date: .abbreviated, time: .shortened))\(updater.available == nil ? " – aktuell" : "")")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            if let err = updater.lastError {
                Text(err).font(.caption2).foregroundStyle(.orange)
            }
        } header: {
            Text("Updates")
        }
    }

    // MARK: - Info

    private var aboutSection: some View {
        Section("Info") {
            Text("AkkuTemp liest die echten Temperatursensoren über eine nicht öffentliche iOS-Schnittstelle. Die App ist nur für die private Nutzung (Ad-hoc) gedacht und nicht App-Store-tauglich.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Text("Tipp: In der Kurzbefehle-App gibt es die Aktion „Akkutemperatur abrufen“ – z. B. für Automationen oder Siri („Akkutemperatur in AkkuTemp“).")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}
