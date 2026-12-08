import Foundation
import ActivityKit
import UIKit

/// Startet, aktualisiert und beendet die Live-Aktivität
/// (Temperatur in der Dynamic Island neben der Uhr und auf dem Sperrbildschirm).
@MainActor
final class LiveActivityManager {
    static let shared = LiveActivityManager()

    private(set) var activity: Activity<TempActivityAttributes>?
    private var lastPushed: TempActivityAttributes.ContentState?

    private init() {
        activity = Activity<TempActivityAttributes>.activities.first
    }

    var isEnabledInSettings: Bool {
        ActivityAuthorizationInfo().areActivitiesEnabled
    }

    var isActive: Bool {
        refresh()
        return activity != nil
    }

    /// Prüft, ob die Aktivität noch läuft (iOS beendet sie spätestens nach ca. 8 Stunden).
    func refresh() {
        if let a = activity, a.activityState == .ended || a.activityState == .dismissed {
            activity = nil
        }
        if activity == nil {
            activity = Activity<TempActivityAttributes>.activities.first {
                $0.activityState == .active || $0.activityState == .stale
            }
        }
    }

    static func state(from s: TemperatureSnapshot) -> TempActivityAttributes.ContentState {
        let st = UIDevice.current.batteryState
        let alarm = AlarmManager.shared
        return .init(batteryC: s.batteryC,
                     hottestC: s.hottestC,
                     isCharging: st == .charging || st == .full,
                     updated: s.date,
                     alarm: alarm.enabled ? alarm.level.rawValue : 0,
                     highThreshold: alarm.enabled ? alarm.highThreshold : nil,
                     lowThreshold: alarm.enabled ? alarm.lowThreshold : nil)
    }

    func start(with snapshot: TemperatureSnapshot) throws {
        refresh()
        if activity != nil { return }
        let state = Self.state(from: snapshot)
        let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(45 * 60))
        activity = try Activity.request(attributes: TempActivityAttributes(startedAt: Date()),
                                        content: content,
                                        pushType: nil)
        lastPushed = state
    }

    /// Aktualisiert die Live-Aktivität. `force` ignoriert die Drosselung.
    func update(with snapshot: TemperatureSnapshot, force: Bool = false) async {
        // Ausstehenden Alarm immer abholen, damit er nicht später unerwartet auftaucht
        let alert = AlarmManager.shared.takeActivityAlert()
        refresh()
        guard let activity else { return }
        let state = Self.state(from: snapshot)
        if !force, alert == nil, let last = lastPushed {
            let tempChanged = abs((state.batteryC ?? 0) - (last.batteryC ?? 0)) >= 0.1
            let chargingChanged = state.isCharging != last.isCharging
            let alarmChanged = state.alarm != last.alarm
            let old = state.updated.timeIntervalSince(last.updated) >= 60
            guard tempChanged || chargingChanged || alarmChanged || old else { return }
        }
        lastPushed = state
        let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(45 * 60))
        if let alert {
            // Klappt die Dynamic Island auf, spielt einen Ton und weckt den Sperrbildschirm
            let config = AlertConfiguration(title: "\(alert.title)", body: "\(alert.body)", sound: .default)
            await activity.update(content, alertConfiguration: config)
        } else {
            await activity.update(content)
        }
    }

    /// Startzeit der laufenden Live-Aktivität (iOS beendet sie 8 Stunden danach)
    var startedAt: Date? {
        refresh()
        return activity?.attributes.startedAt
    }

    /// Startet die Live-Aktivität frisch (neue 8 Stunden). Erst die neue anlegen, dann die alte
    /// beenden – schlägt der Start fehl, bleibt die alte erhalten.
    func restart(with snapshot: TemperatureSnapshot) async throws {
        let old = Activity<TempActivityAttributes>.activities
        let state = Self.state(from: snapshot)
        let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(45 * 60))
        let new = try Activity.request(attributes: TempActivityAttributes(startedAt: Date()),
                                       content: content,
                                       pushType: nil)
        for a in old where a.id != new.id {
            await a.end(nil, dismissalPolicy: .immediate)
        }
        activity = new
        lastPushed = state
    }

    func stop() async {
        for a in Activity<TempActivityAttributes>.activities {
            await a.end(nil, dismissalPolicy: .immediate)
        }
        activity = nil
        lastPushed = nil
    }
}
