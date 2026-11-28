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
        return .init(batteryC: s.batteryC,
                     hottestC: s.hottestC,
                     isCharging: st == .charging || st == .full,
                     updated: s.date)
    }

    func start(with snapshot: TemperatureSnapshot) throws {
        refresh()
        if activity != nil { return }
        let state = Self.state(from: snapshot)
        let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(15 * 60))
        activity = try Activity.request(attributes: TempActivityAttributes(startedAt: Date()),
                                        content: content,
                                        pushType: nil)
        lastPushed = state
    }

    /// Aktualisiert die Live-Aktivität. `force` ignoriert die Drosselung.
    func update(with snapshot: TemperatureSnapshot, force: Bool = false) async {
        refresh()
        guard let activity else { return }
        let state = Self.state(from: snapshot)
        if !force, let last = lastPushed {
            let tempChanged = abs((state.batteryC ?? 0) - (last.batteryC ?? 0)) >= 0.1
            let chargingChanged = state.isCharging != last.isCharging
            let old = state.updated.timeIntervalSince(last.updated) > 5 * 60
            guard tempChanged || chargingChanged || old else { return }
        }
        lastPushed = state
        await activity.update(ActivityContent(state: state, staleDate: Date().addingTimeInterval(15 * 60)))
    }

    func stop() async {
        for a in Activity<TempActivityAttributes>.activities {
            await a.end(nil, dismissalPolicy: .immediate)
        }
        activity = nil
        lastPushed = nil
    }
}
