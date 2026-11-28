import ActivityKit
import WidgetKit
import SwiftUI

/// Live-Aktivität: Temperatur in der Dynamic Island (neben der Uhr) und auf dem Sperrbildschirm.
struct TempLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: TempActivityAttributes.self) { context in
            // Sperrbildschirm / Mitteilungszentrale / iPhones ohne Dynamic Island
            LockScreenTempView(state: context.state)
                .padding(16)
                .activityBackgroundTint(backgroundTint(context.state))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let s = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label(s.isAlarm ? "ALARM" : "Akku",
                          systemImage: s.isAlarm ? "exclamationmark.triangle.fill" : "thermometer.medium")
                        .font(.headline)
                        .foregroundStyle(s.isAlarm ? alarmColor(s) : Fmt.color(s.batteryC))
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(Fmt.temp(s.batteryC))
                        .font(.title2.bold())
                        .monospacedDigit()
                        .foregroundStyle(Fmt.color(s.batteryC))
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        if s.isAlarm {
                            Text((s.alarm ?? 0) > 0
                                 ? "Über \(Fmt.temp(s.highThreshold))"
                                 : "Unter \(Fmt.temp(s.lowThreshold))")
                                .foregroundStyle(alarmColor(s))
                        } else {
                            Text(Fmt.verdict(s.batteryC))
                        }
                        Spacer()
                        if s.isCharging { Image(systemName: "bolt.fill").foregroundStyle(.yellow) }
                        Text(s.updated, style: .time)
                            .foregroundStyle(.secondary)
                    }
                    .font(.caption)
                }
            } compactLeading: {
                Image(systemName: s.isAlarm ? "exclamationmark.triangle.fill"
                                            : (s.isCharging ? "bolt.batteryblock.fill" : "thermometer.medium"))
                    .foregroundStyle(s.isAlarm ? alarmColor(s) : Fmt.color(s.batteryC))
            } compactTrailing: {
                Text(Fmt.short(s.batteryC))
                    .monospacedDigit()
                    .foregroundStyle(Fmt.color(s.batteryC))
            } minimal: {
                Text(s.batteryC.map { String(Int($0.rounded())) } ?? "–")
                    .monospacedDigit()
                    .foregroundStyle(Fmt.color(s.batteryC))
            }
            .keylineTint(s.isAlarm ? alarmColor(s) : Fmt.color(s.batteryC))
        }
    }

    private func backgroundTint(_ s: TempActivityAttributes.ContentState) -> Color {
        switch s.alarm ?? 0 {
        case 1: return Color.red.opacity(0.85)
        case -1: return Color.blue.opacity(0.85)
        default: return Color(red: 0.10, green: 0.11, blue: 0.27).opacity(0.85)
        }
    }
}

func alarmColor(_ s: TempActivityAttributes.ContentState) -> Color {
    (s.alarm ?? 0) > 0 ? .red : .cyan
}

struct LockScreenTempView: View {
    let state: TempActivityAttributes.ContentState

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "thermometer.medium")
                .font(.system(size: 30, weight: .semibold))
                .foregroundStyle(Fmt.color(state.batteryC))
            VStack(alignment: .leading, spacing: 2) {
                Text(state.isAlarm ? ((state.alarm ?? 0) > 0 ? "⚠️ ALARM – ZU HEISS" : "⚠️ ALARM – ZU KALT")
                                   : "Akkutemperatur")
                    .font(.caption.weight(state.isAlarm ? .bold : .regular))
                    .foregroundStyle(.white.opacity(state.isAlarm ? 1 : 0.75))
                Text(Fmt.temp(state.batteryC))
                    .font(.system(size: 30, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(state.isAlarm ? .white : Fmt.color(state.batteryC))
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(Fmt.verdict(state.batteryC))
                    .font(.caption)
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.trailing)
                HStack(spacing: 4) {
                    if state.isCharging { Image(systemName: "bolt.fill").foregroundStyle(.yellow) }
                    Text(state.updated, style: .time)
                }
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.6))
            }
        }
    }
}
