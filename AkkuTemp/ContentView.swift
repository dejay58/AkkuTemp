import SwiftUI
import Charts
import UniformTypeIdentifiers
import UIKit

struct ContentView: View {
    @EnvironmentObject private var monitor: TemperatureMonitor
    @State private var showImporter = false
    @State private var range: HistoryRange = .day
    @State private var showAllSensors = false

    var body: some View {
        NavigationStack {
            List {
                headerSection
                detailsSection
                displaySection
                historySection
                cyclesSection
                sensorsSection
                aboutSection
            }
            .listStyle(.insetGrouped)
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
    }

    // MARK: - Kopf: große Temperaturanzeige

    private var headerSection: some View {
        Section {
            VStack(spacing: 12) {
                let c = monitor.snapshot?.batteryC
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "thermometer.medium")
                        .font(.system(size: 34, weight: .semibold))
                        .foregroundStyle(Fmt.color(c))
                    Text(Fmt.temp(c))
                        .font(.system(size: 60, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .animation(.default, value: c)
                }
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
                } else if !monitor.sensorsAvailable {
                    Text("Keine Temperatursensoren gefunden. Dieses iPhone/iOS stellt die Sensoren eventuell nicht bereit.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        }
    }

    // MARK: - Details

    private var detailsSection: some View {
        Section("Weitere Werte") {
            LabeledContent {
                Text(Fmt.temp(monitor.snapshot?.chargerC)).monospacedDigit()
            } label: {
                Label("Ladechip", systemImage: "bolt.fill")
            }
            LabeledContent {
                VStack(alignment: .trailing) {
                    Text(Fmt.temp(monitor.snapshot?.hottestC)).monospacedDigit()
                    if let n = monitor.snapshot?.hottestName {
                        Text(n).font(.caption2).foregroundStyle(.secondary)
                    }
                }
            } label: {
                Label("Heißester Sensor", systemImage: "flame.fill")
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
        }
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
                Label("Beim Öffnen automatisch starten", systemImage: "arrow.clockwise")
            }
            Toggle(isOn: $monitor.backgroundMode) {
                Label("Hintergrund-Modus", systemImage: "moon.zzz.fill")
            }
        } header: {
            Text("Neben der Uhr anzeigen")
        } footer: {
            Text("""
            Die Live-Aktivität zeigt die Temperatur in der Dynamic Island direkt neben der Uhr und auf dem Sperrbildschirm. iOS beendet sie nach spätestens 8 Stunden – dann einfach die App kurz öffnen.

            Hintergrund-Modus: Hält die App per stiller Audiowiedergabe aktiv, damit Live-Aktivität und Widget auch bei geschlossener App alle 30 Sekunden aktualisiert werden. Verbraucht etwas mehr Akku.

            Widgets: Homescreen lange drücken › „+“ › AkkuTemp. Für die Zeile über der Uhr: Sperrbildschirm lange drücken › Anpassen › Sperrbildschirm › Feld über der Uhr antippen › AkkuTemp.
            """)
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
            } else {
                Chart(pts) { p in
                    LineMark(x: .value("Zeit", p.date), y: .value("°C", p.batteryC))
                        .interpolationMethod(.monotone)
                        .foregroundStyle(.orange)
                }
                .chartYAxisLabel("°C")
                .frame(height: 180)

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

    // MARK: - Ladezyklen

    private var cyclesSection: some View {
        Section {
            if let c = monitor.cycles {
                LabeledContent("Ladezyklen", value: c.cycleCount.map(String.init) ?? "–")
                LabeledContent("Maximale Kapazität", value: c.maximumCapacityPercent.map { "\($0) %" } ?? "–")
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
        } footer: {
            Text("iOS schreibt diese Werte etwa einmal täglich in die Analysedatei. Ein Live-Auslesen der Ladezyklen ist auf dem iPhone ohne Jailbreak nicht möglich.")
        }
    }

    // MARK: - Alle Sensoren

    private var sensorsSection: some View {
        Section {
            DisclosureGroup("Alle Sensoren (\(monitor.readings.count))", isExpanded: $showAllSensors) {
                ForEach(monitor.readings.sorted { ($0.usage, $0.name, $0.key) < ($1.usage, $1.name, $1.key) }) { r in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(r.name).font(.subheadline)
                            if !r.key.isEmpty {
                                Text(r.key).font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Text(format(r)).monospacedDigit().font(.subheadline)
                    }
                }
            }
        } footer: {
            Text("Rohwerte der Sensoren von Akku-Messchip, Ladechip und Power-Management. Namen und Anzahl hängen vom iPhone-Modell ab.")
        }
    }

    private func format(_ r: HIDSensors.Reading) -> String {
        switch r.usage {
        case 2: return String(format: "%.3f A", r.value)
        case 3: return String(format: "%.3f V", r.value)
        case 5: return Fmt.temp(r.value)
        default: return String(format: "%.3f", r.value)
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
