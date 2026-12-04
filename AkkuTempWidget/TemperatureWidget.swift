import WidgetKit
import SwiftUI

// MARK: - Timeline

struct TempEntry: TimelineEntry {
    let date: Date
    let snapshot: TemperatureSnapshot?
    let cycles: CycleInfo?
    /// true = direkt im Widget gemessen, false = letzter von der App gespeicherter Wert
    let isLive: Bool

    static let placeholder = TempEntry(
        date: Date(),
        snapshot: TemperatureSnapshot(date: Date(), batteryC: 29.4, chargerC: 31.0, hottestC: 33.2,
                                      hottestName: nil, batterySensorCount: 3, temperatureSensorCount: 30),
        cycles: nil, isLive: true)
}

struct TempProvider: TimelineProvider {
    func placeholder(in context: Context) -> TempEntry { .placeholder }

    func getSnapshot(in context: Context, completion: @escaping (TempEntry) -> Void) {
        completion(context.isPreview ? .placeholder : makeEntry())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<TempEntry>) -> Void) {
        let entry = makeEntry()
        // iOS entscheidet selbst, wie oft Widgets neu geladen werden (Budget meist ca. alle 15 Min).
        // Häufiger geht es, wenn die App (z. B. im Hintergrund-Modus) neu laden lässt.
        let next = Date().addingTimeInterval(5 * 60)
        let timeline = Timeline(entries: [entry], policy: .after(next))
        // Läuft die App gerade nicht, lädt das Widget selbst einen Messwert hoch (füllt Lücken)
        if entry.isLive, let s = entry.snapshot {
            WidgetUploader.uploadIfAppIsSilent(s) { completion(timeline) }
        } else {
            completion(timeline)
        }
    }

    private func makeEntry() -> TempEntry {
        let cycles = SharedStore.loadCycles()
        // 1) Versuch: direkt im Widget-Prozess messen
        if let live = SensorAnalysis.readNow(), live.snapshot.batteryC != nil {
            SharedStore.saveSnapshot(live.snapshot)
            return TempEntry(date: Date(), snapshot: live.snapshot, cycles: cycles, isLive: true)
        }
        // 2) Fallback: letzter Wert, den die App gespeichert hat
        return TempEntry(date: Date(), snapshot: SharedStore.loadSnapshot(), cycles: cycles, isLive: false)
    }
}

// MARK: - Widget

struct TemperatureWidget: Widget {
    let kind = "AkkuTempWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: TempProvider()) { entry in
            TemperatureWidgetView(entry: entry)
        }
        .configurationDisplayName("Akkutemperatur")
        .description("Zeigt die echte Akkutemperatur vom Sensor.")
        .supportedFamilies([.systemSmall, .systemMedium,
                            .accessoryInline, .accessoryCircular, .accessoryRectangular])
    }
}

struct TemperatureWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: TempEntry

    private var c: Double? { entry.snapshot?.batteryC }

    var body: some View {
        content
            .containerBackground(for: .widget) {
                if family == .systemSmall || family == .systemMedium {
                    LinearGradient(colors: [Color(red: 0.10, green: 0.11, blue: 0.27),
                                            Color(red: 0.18, green: 0.13, blue: 0.38)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                } else {
                    Color.clear
                }
            }
    }

    @ViewBuilder
    private var content: some View {
        switch family {
        case .accessoryInline:
            // Die Zeile über der Uhr auf dem Sperrbildschirm
            Label("Akku \(Fmt.short(c))", systemImage: "thermometer.medium")

        case .accessoryCircular:
            Gauge(value: min(max(c ?? 0, 10), 45), in: 10...45) {
                Image(systemName: "thermometer.medium")
            } currentValueLabel: {
                Text(c.map { String(Int($0.rounded())) } ?? "–")
            }
            .gaugeStyle(.accessoryCircular)

        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 1) {
                Label("Akku", systemImage: "thermometer.medium")
                    .font(.caption)
                Text(Fmt.temp(c))
                    .font(.title3.bold())
                    .monospacedDigit()
                    .widgetAccentable()
                if let d = entry.snapshot?.date {
                    Text(d, style: .time)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

        case .systemMedium:
            HStack(spacing: 16) {
                bigTemperature
                Rectangle()
                    .fill(Color.white.opacity(0.25))
                    .frame(width: 1)
                VStack(alignment: .leading, spacing: 6) {
                    row("bolt.fill", "Ladechip", Fmt.temp(entry.snapshot?.chargerC))
                    row("flame.fill", "Heißester", Fmt.temp(entry.snapshot?.hottestC))
                    row("arrow.triangle.2.circlepath", "Zyklen",
                        entry.cycles?.cycleCount.map(String.init) ?? "–")
                    row("heart.fill", "Kapazität",
                        entry.cycles?.maximumCapacityPercent.map { "\($0) %" } ?? "–")
                }
                .font(.caption)
            }
            .foregroundStyle(.white)

        default:
            bigTemperature
                .foregroundStyle(.white)
        }
    }

    private var bigTemperature: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Image(systemName: "thermometer.medium")
                    .foregroundStyle(Fmt.color(c))
                Text("Akku")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.8))
            }
            Text(Fmt.short(c))
                .font(.system(size: 40, weight: .bold, design: .rounded))
                .monospacedDigit()
                .minimumScaleFactor(0.6)
                .lineLimit(1)
                .foregroundStyle(Fmt.color(c))
            Text(Fmt.verdict(c))
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.8))
                .lineLimit(2)
            Spacer(minLength: 0)
            if let d = entry.snapshot?.date {
                Text(d, style: .time)
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.6))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row(_ icon: String, _ title: String, _ value: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon).frame(width: 14)
            Text(title).foregroundStyle(.white.opacity(0.75))
            Spacer(minLength: 4)
            Text(value).monospacedDigit().bold()
        }
    }
}
