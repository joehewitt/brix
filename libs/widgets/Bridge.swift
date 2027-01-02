import ActivityKit
import Foundation
import WidgetKit

private typealias BrixActivity = Activity<BrixActivityAttributes>

private let activityLock = NSLock()
private var activityWork: Task<Void, Never>?
private var endingActivities = Set<String>()

private func text(_ value: UnsafePointer<CChar>?) -> String? {
    value.map { String(cString: $0) }
}

private func copied(_ value: String?) -> UnsafeMutablePointer<CChar>? {
    value.flatMap { strdup($0) }
}

private func content(_ payload: String) -> ActivityContent<BrixActivityAttributes.ContentState> {
    ActivityContent(state: BrixActivityAttributes.ContentState(payload: payload), staleDate: nil)
}

private func liveActivities(id: String?, kind: String?) -> [BrixActivity] {
    let ending = activityLock.withLock { endingActivities }
    return BrixActivity.activities.filter { activity in
        (activity.activityState == .active || activity.activityState == .stale)
            && !ending.contains(activity.id)
            && (id == nil || activity.id == id)
            && (kind == nil || activity.attributes.kind == kind)
    }
}

private func enqueue(_ work: @escaping () async -> Void) {
    activityLock.withLock {
        let previous = activityWork
        activityWork = Task {
            await previous?.value
            await work()
        }
    }
}

@_cdecl("brixWidgetsCopyAppGroupPath")
public func brixWidgetsCopyAppGroupPath(_ group: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>? {
    copied(FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: String(cString: group))?.path)
}

@_cdecl("brixWidgetsReload")
public func brixWidgetsReload() {
    WidgetCenter.shared.reloadAllTimelines()
}

@_cdecl("brixWidgetsReloadControls")
public func brixWidgetsReloadControls() {
    ControlCenter.shared.reloadAllControls()
}

@_cdecl("brixWidgetsAreActivitiesEnabled")
public func brixWidgetsAreActivitiesEnabled() -> Bool {
    ActivityAuthorizationInfo().areActivitiesEnabled
}

@_cdecl("brixWidgetsStartActivity")
public func brixWidgetsStartActivity(
    _ kind: UnsafePointer<CChar>,
    _ id: UnsafePointer<CChar>,
    _ payload: UnsafePointer<CChar>,
    _ problem: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>
) -> UnsafeMutablePointer<CChar>? {
    do {
        let attributes = BrixActivityAttributes(kind: String(cString: kind), id: String(cString: id))
        let activity = try BrixActivity.request(attributes: attributes, content: content(String(cString: payload)))
        return copied(activity.id)
    } catch {
        problem.pointee = copied(error.localizedDescription)
        return nil
    }
}

@_cdecl("brixWidgetsUpdateActivities")
public func brixWidgetsUpdateActivities(
    _ id: UnsafePointer<CChar>?,
    _ kind: UnsafePointer<CChar>?,
    _ payload: UnsafePointer<CChar>
) {
    let found = liveActivities(id: text(id), kind: text(kind))
    let updated = content(String(cString: payload))
    enqueue {
        for activity in found {
            await activity.update(updated)
        }
    }
}

@_cdecl("brixWidgetsEndActivities")
public func brixWidgetsEndActivities(
    _ id: UnsafePointer<CChar>?,
    _ kind: UnsafePointer<CChar>?,
    _ payload: UnsafePointer<CChar>?,
    _ lingers: Bool
) {
    let found = liveActivities(id: text(id), kind: text(kind))
    let final = text(payload).map(content)
    activityLock.withLock { endingActivities.formUnion(found.map(\.id)) }
    enqueue {
        for activity in found {
            await activity.end(final, dismissalPolicy: lingers ? .default : .immediate)
        }
        activityLock.withLock { endingActivities.subtract(found.map(\.id)) }
    }
}

@_cdecl("brixWidgetsCopyActivityIds")
public func brixWidgetsCopyActivityIds(_ kind: UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar>? {
    copied(liveActivities(id: nil, kind: text(kind)).map(\.id).joined(separator: "\n"))
}
