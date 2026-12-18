import AppKit
import Common

@MainActor private var pointToMonitor: [Point: Monitor] = [:]
@MainActor private var monitorPlacementHistory = MonitorPlacementHistory()
@MainActor private var pendingMonitorAssignments = PendingMonitorAssignments()
@MainActor private var lastVisibleWorkspaceByDisplay: [String: String] = [:]

final class Monitor: TreeNode, NonLeafTreeNodeObject {
    fileprivate var _info: MonitorInfo
    var info: MonitorInfo { _info }

    @MainActor fileprivate init(_ info: MonitorInfo) {
        self._info = info
        super.init(parent: NilTreeNode.instance, adaptiveWeight: 0, index: 0)
    }

    override func getWeight(_ targetOrientation: Orientation) -> CGFloat {
        info.visibleRectPaddedByOuterGaps.getDimension(targetOrientation)
    }

    override func setWeight(_ targetOrientation: Orientation, _ newValue: CGFloat) {
        die("It's not possible to change weight of Monitor")
    }

    @MainActor static var all: [Monitor] { Array(pointToMonitor.values) }
}

@MainActor func isWorkspaceAwaitingDisplay(_ workspace: Workspace) -> Bool {
    monitorPlacementHistory.isAwaitingDisplay(workspace: workspace.name)
}

@MainActor func recordExplicitWorkspaceMonitorMove(_ workspace: Workspace) {
    monitorPlacementHistory.recordExplicitMove(workspace: workspace.name, displayId: workspace.workspaceMonitorInfo.physicalDisplayId)
    pendingMonitorAssignments.cancel(workspace: workspace.name)
}

@MainActor func rememberWorkspaceMonitorPlacement(_ workspace: Workspace) {
    monitorPlacementHistory.observe(workspace: workspace.name, displayId: workspace.workspaceMonitorInfo.physicalDisplayId)
}

@MainActor func restoreRememberedWorkspaceMonitorPlacement(_ workspace: Workspace) {
    guard workspace.forceAssignedMonitorInfo == nil,
          let displayId = monitorPlacementHistory.resolvedDisplayId(workspace: workspace.name),
          let monitor = pointToMonitor.values.first(where: { $0.info.physicalDisplayId == displayId })
    else { return }
    _ = monitor.info.bindWorkspace(workspace)
}

@MainActor func reconcileMonitors(_ newInfos: [MonitorInfo]) {
    // Display enumeration may briefly be empty during wake. Keep the previous tree intact.
    guard !newInfos.isEmpty else { return }
    invalidateWakeFocusSynchronization()
    let oldMonitors = Array(pointToMonitor.values)
    var oldByDisplay = Dictionary(uniqueKeysWithValues: oldMonitors.map { ($0.info.physicalDisplayId, $0) })
    let previouslyPresentIds = Set(oldByDisplay.keys)
    let incomingDisplayIds = Set(newInfos.map(\.physicalDisplayId))
    for monitor in oldMonitors where !incomingDisplayIds.contains(monitor.info.physicalDisplayId) {
        protectFloatingWindowsForSystemTransition(monitor.allLeafWindowsRecursive)
    }
    for monitor in oldMonitors {
        let container = monitor.getWorkspacesContainerOrCreate()
        if let visibleName = container.visibleWorkspaceNameOrStale {
            lastVisibleWorkspaceByDisplay[monitor.info.physicalDisplayId] = visibleName
        }
        for workspace in container.children.filterIsInstance(of: Workspace.self) {
            monitorPlacementHistory.observe(workspace: workspace.name, displayId: monitor.info.physicalDisplayId)
        }
    }

    pointToMonitor = [:]
    for info in newInfos {
        let monitor = oldByDisplay.removeValue(forKey: info.physicalDisplayId) ?? Monitor(info)
        monitor._info = info
        pointToMonitor[info.rect.topLeftCorner] = monitor
    }
    let byDisplay = Dictionary(uniqueKeysWithValues: pointToMonitor.values.map { ($0.info.physicalDisplayId, $0) })
    let presentIds = Set(byDisplay.keys)
    let newDisplayIds = monitorPlacementHistory.reconcile(
        availableDisplayIds: presentIds,
        externalDisplayIds: Set(newInfos.filter { !$0.isBuiltIn }.map(\.physicalDisplayId)),
    )
    let fallback = pointToMonitor[.zero] ?? pointToMonitor.values.first.orDie()

    for disconnectedMonitor in oldByDisplay.values {
        for workspace in disconnectedMonitor.getWorkspacesContainerOrCreate().children.filterIsInstance(of: Workspace.self) {
            // This is a temporary fallback, not a new user-selected placement.
            workspace.bind(to: fallback.getWorkspacesContainerOrCreate(), adaptiveWeight: 1, index: INDEX_BIND_LAST)
        }
    }

    for workspace in Workspace.all {
        guard let displayId = monitorPlacementHistory.resolvedDisplayId(workspace: workspace.name),
              let target = byDisplay[displayId]
        else { continue }
        if workspace.parent !== target.getWorkspacesContainerOrCreate() {
            _ = target.info.bindWorkspace(workspace)
        }
    }
    for displayId in presentIds.subtracting(previouslyPresentIds) {
        guard let name = lastVisibleWorkspaceByDisplay[displayId],
              monitorPlacementHistory.resolvedDisplayId(workspace: name) == displayId
        else { continue }
        // AX disappearance may have collected the empty object, not the visible choice.
        // Recreate by name before layout's visibility lookup can allocate a stub.
        let workspace = Workspace.get(byName: name)
        guard workspace.forceAssignedMonitorInfo.map({ $0.physicalDisplayId == displayId }) != false else { continue }
        _ = byDisplay[displayId]?.info.setVisibleWorkspace(workspace)
    }

    // Geometry/order refreshes and known displays returning from sleep are not new connections.
    // Retry only unfinished rules for genuinely new displays as their geometry settles.
    pendingMonitorAssignments.retainConnectedDisplays(presentIds)
    if !previouslyPresentIds.isEmpty {
        pendingMonitorAssignments.register(
            newDisplayIds: newDisplayIds,
            workspaceNames: Set(config.workspaceToMonitorAssignmentOnConnect.keys),
        )
    }
    for displayId in presentIds.sorted() {
        let workspaceNames = pendingMonitorAssignments.pendingWorkspaces(for: displayId)
        guard !workspaceNames.isEmpty else { continue }
        applyWorkspaceToMonitorAssignmentsOnConnect(
            onlyDisplayIds: [displayId],
            onlyWorkspaceNames: workspaceNames,
        )
    }
}

extension MonitorInfo {
    @MainActor var visibleWorkspace: Workspace {
        let monitor = toMonitorOrRearrangeMonitors()
        return monitor.getWorkspacesContainerOrCreate().getVisibleWorkspaceOrCreate(parent: monitor)
    }

    @MainActor func toMonitorOrRearrangeMonitors() -> Monitor {
        if let existing = pointToMonitor[rect.topLeftCorner], existing.info.physicalDisplayId == physicalDisplayId {
            return existing
        }
        reconcileMonitors(globalUnsortedMonitorInfos)
        return pointToMonitor.values.first(where: { $0.info.physicalDisplayId == physicalDisplayId }).orDie("Display is no longer connected")
    }

    @MainActor func setVisibleWorkspace(_ workspace: Workspace) -> Bool {
        let container = toMonitorOrRearrangeMonitors().getWorkspacesContainerOrCreate()
        if container.visibleWorkspaceNameOrStale != workspace.name { invalidateWakeFocusSynchronization() }
        return container.setVisibleWorkspace(workspace)
    }

    @MainActor func bindWorkspace(_ workspace: Workspace) -> Bool {
        if workspace.nodeMonitorInfo?.physicalDisplayId != physicalDisplayId { invalidateWakeFocusSynchronization() }
        return toMonitorOrRearrangeMonitors().getWorkspacesContainerOrCreate().bindWorkspace(workspace)
    }
}

@MainActor func gcMonitors() {
    func rectEquals(_ lhs: Rect, _ rhs: Rect) -> Bool {
        lhs.topLeftX == rhs.topLeftX && lhs.topLeftY == rhs.topLeftY &&
            lhs.width == rhs.width && lhs.height == rhs.height
    }

    let newMonitorInfos = globalUnsortedMonitorInfos
    let topologyChanged = pointToMonitor.count != newMonitorInfos.count || newMonitorInfos.contains { newInfo in
        guard let oldInfo = pointToMonitor[newInfo.rect.topLeftCorner]?.info else { return true }
        return oldInfo.physicalDisplayId != newInfo.physicalDisplayId ||
            oldInfo.monitorAppKitNsScreenScreensId != newInfo.monitorAppKitNsScreenScreensId ||
            oldInfo.name != newInfo.name ||
            !rectEquals(oldInfo.rect, newInfo.rect) ||
            !rectEquals(oldInfo.visibleRect, newInfo.visibleRect) ||
            oldInfo.isMain != newInfo.isMain
    }
    if topologyChanged {
        reconcileMonitors(newMonitorInfos)
    }
}
