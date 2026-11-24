@testable import AppBundle
import CoreFoundation
import Testing

struct PendingMonitorAssignmentsTest {
    @MainActor @Test func sizeRuleCanRetryAfterInitialGeometryDoesNotMatch() {
        var pending = PendingMonitorAssignments()
        pending.register(newDisplayIds: ["new-display"], workspaceNames: ["C"])
        let rule = WorkspaceToMonitorAssignmentOnConnect(
            target: [.pattern("External")!], largerThan: [.main], smallerThan: nil,
        )
        let transitional = ConnectionTestMonitor(width: 800, height: 600)
        #expect(rule.resolveMonitor(sortedMonitors: [mainMonitorInfo, transitional]) == nil)
        #expect(pending.pendingWorkspaces(for: "new-display") == ["C"])

        // The same display is no longer new when its final dimensions arrive.
        pending.register(newDisplayIds: [], workspaceNames: ["C"])
        let settled = ConnectionTestMonitor(width: 3840, height: 2160)
        #expect(rule.resolveMonitor(sortedMonitors: [mainMonitorInfo, settled])?.physicalDisplayId == "new-display")
        #expect(pending.pendingWorkspaces(for: "new-display") == ["C"])
        pending.cancel(workspace: "C") // A successful assignment completes the pending rule.
        #expect(pending.pendingWorkspaces(for: "new-display").isEmpty)
    }

    @Test func successfulAssignmentsAreNotReplayedOnGeometryChanges() {
        var pending = PendingMonitorAssignments()
        pending.register(newDisplayIds: ["external"], workspaceNames: ["C", "V"])
        pending.cancel(workspace: "C")
        pending.retainConnectedDisplays(["main", "external"])
        pending.register(newDisplayIds: [], workspaceNames: ["C", "V"])
        #expect(pending.pendingWorkspaces(for: "external") == ["V"])
    }

    @Test func explicitUserMoveCancelsPendingRule() {
        var pending = PendingMonitorAssignments()
        pending.register(newDisplayIds: ["external", "other"], workspaceNames: ["C"])
        pending.cancel(workspace: "C")
        #expect(pending.pendingWorkspaces(for: "external").isEmpty)
        #expect(pending.pendingWorkspaces(for: "other").isEmpty)
    }

    @Test func knownDisplayReturningFromSleepDoesNotRestartRules() {
        var history = MonitorPlacementHistory()
        var pending = PendingMonitorAssignments()
        _ = history.reconcile(availableDisplayIds: ["main"])
        pending.register(newDisplayIds: history.reconcile(availableDisplayIds: ["main", "external"]), workspaceNames: ["C"])
        pending.retainConnectedDisplays(["main"])
        _ = history.reconcile(availableDisplayIds: ["main"])
        pending.register(newDisplayIds: history.reconcile(availableDisplayIds: ["main", "external"]), workspaceNames: ["C"])
        #expect(pending.pendingWorkspaces(for: "external").isEmpty)
    }
}

private struct ConnectionTestMonitor: MonitorInfo {
    let physicalDisplayId = "new-display"
    let monitorAppKitNsScreenScreensId = 2
    let name = "External"
    let isMain = false
    let rect: Rect
    var visibleRect: Rect { rect }
    var width: CGFloat { rect.width }
    var height: CGFloat { rect.height }

    init(width: CGFloat, height: CGFloat) {
        rect = Rect(topLeftX: 1920, topLeftY: 0, width: width, height: height)
    }
}
