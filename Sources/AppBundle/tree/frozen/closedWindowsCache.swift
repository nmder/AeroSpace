import AppKit
import Common

// Recovery owns missing-window membership and layout hints only. It never replays the
// world, chooses a visible workspace, changes monitor placement, or focuses a window.
@MainActor private var recoveryRecords: [OpaqueWindowId: WindowRecoveryRecord] = [:]
@MainActor private var recoveredContainers: [ObjectIdentifier: TilingContainer] = [:]

private enum RecoveryAnchor {
    case window(OpaqueWindowId, weight: CGFloat)
    // Keep source identities alive while hints refer to them. ObjectIdentifier alone
    // would become ambiguous if a deallocated container's address were reused.
    case container(TilingContainer, weight: CGFloat)

    @MainActor init?(_ node: TreeNode) {
        guard let parent = node.parent as? TilingContainer else { return nil }
        let weight = node.getWeight(parent.orientation)
        if let window = node as? Window {
            self = .window(window.windowId, weight: weight)
        } else if let container = node as? TilingContainer {
            self = .container(container, weight: weight)
        } else {
            return nil
        }
    }

    var weight: CGFloat {
        switch self {
            case .window(_, let weight), .container(_, let weight): weight
        }
    }

    @MainActor func matches(_ node: TreeNode) -> Bool {
        switch self {
            case .window(let id, _): (node as? Window)?.windowId == id
            case .container(let original, _):
                node === original || recoveredContainers[ObjectIdentifier(original)] === node
        }
    }
}

private struct RecoveryContainer {
    let original: TilingContainer
    let orientation: Orientation
    let layout: Layout
    let weight: CGFloat
    let index: Int
    let siblings: [RecoveryAnchor]
    let children: [RecoveryAnchor]

    @MainActor init(_ container: TilingContainer) {
        original = container
        orientation = container.orientation
        layout = container.layout
        children = container.children.compactMap(RecoveryAnchor.init)
        index = container.ownIndex(in: .all) ?? 0
        if let parent = container.parent as? TilingContainer {
            weight = container.getWeight(parent.orientation)
            siblings = parent.children.compactMap(RecoveryAnchor.init)
        } else {
            weight = 1
            siblings = []
        }
    }
}

private struct WindowRecoveryRecord {
    let workspaceName: String
    let appPid: Int32
    let parentKind: WindowParentCases.Kind
    let layoutReason: LayoutReason
    let weight: CGFloat
    var path: [RecoveryContainer]?
    var siblings: [RecoveryAnchor]
    let index: Int
    var isPending: Bool

    @MainActor init?(_ window: Window, pending: Bool) {
        guard let workspace = window.nodeWorkspace, let parent = window.windowParentCases else { return nil }
        workspaceName = workspace.name
        appPid = window.app.pid
        parentKind = parent.kind
        layoutReason = window.layoutReason
        isPending = pending
        index = window.ownIndex(in: .all) ?? 0
        if let tilingParent = window.parent as? TilingContainer {
            weight = window.getWeight(tilingParent.orientation)
            path = window.parents.reversed().compactMap { $0 as? TilingContainer }.map(RecoveryContainer.init)
            siblings = tilingParent.children.compactMap(RecoveryAnchor.init)
        } else {
            weight = WEIGHT_AUTO
            path = nil
            siblings = []
        }
    }

    mutating func invalidateLayoutHints() {
        path = nil
        siblings = []
    }
}

@MainActor private func captureWindowRecovery(_ window: Window, pending: Bool) {
    if let macApp = window.app as? MacApp, macApp.nsApp.isTerminated { return }
    if var existing = recoveryRecords[window.windowId] {
        // Later disappearance batches and overlapping system events must not overwrite
        // membership captured before temporary fallback or AX unavailability.
        existing.isPending = existing.isPending || pending
        recoveryRecords[window.windowId] = existing
    } else if let record = WindowRecoveryRecord(window, pending: pending) {
        recoveryRecords[window.windowId] = record
    }
}

@MainActor func captureWindowRecoveryBeforeSystemTransition(_ windows: [Window]) {
    for window in windows where window.lifeStatus.isInhabited {
        captureWindowRecovery(window, pending: false)
    }
}

@MainActor func cacheWindowsBeforeDisappearance(_ windows: [Window]) {
    for window in windows {
        if config.crossWorkspaceFloatingWindows && window.isFloatingForRecovery &&
            !isWindowProtectedForRecovery(window.windowId)
        {
            forgetClosedWindowRecovery(windowId: window.windowId)
        } else {
            captureWindowRecovery(window, pending: true)
        }
    }
}

// Kept for explicit snapshots and existing regression fixtures. Production disappearance
// captures only the affected windows through cacheWindowsBeforeDisappearance.
@MainActor func cacheClosedWindowIfNeeded() {
    for workspace in Workspace.all {
        for window in workspace.allLeafWindowsRecursive {
            captureWindowRecovery(window, pending: true)
        }
    }
}

@MainActor func isWindowInClosedWindowsCache(_ windowId: OpaqueWindowId) -> Bool {
    recoveryRecords[windowId] != nil
}

@MainActor func hasProtectedWindowRecoveryCapture(_ window: Window, workspace: Workspace) -> Bool {
    isWindowProtectedForRecovery(window.windowId) && recoveryRecords[window.windowId]?.workspaceName == workspace.name
}

@MainActor func isTilingContainerNeededForRecovery(_ container: TilingContainer) -> Bool {
    recoveryRecords.contains { id, record in
        record.isPending && isWindowProtectedForRecovery(id) && record.path?.contains { frame in
            frame.original === container || recoveredContainers[ObjectIdentifier(frame.original)] === container
        } == true
    }
}

@MainActor private func insertionIndex(
    siblings: [RecoveryAnchor],
    originalIndex: Int,
    in parent: TilingContainer,
    excluding node: TreeNode,
) -> Int {
    let children = parent.children.filter { $0 !== node }
    // Find a surviving following sibling, then a preceding sibling. Insert just the
    // returning node; never reposition another live child to replay an old index.
    for anchor in siblings.dropFirst(originalIndex + 1) {
        if let index = children.firstIndex(where: { anchor.matches($0) }) { return index }
    }
    for anchor in siblings.prefix(originalIndex).reversed() {
        if let index = children.firstIndex(where: { anchor.matches($0) }) { return index + 1 }
    }
    return children.count
}

@MainActor private func layoutHintsFit(_ path: [RecoveryContainer], root: TilingContainer, returning window: Window) -> Bool {
    var parent = root
    for (index, frame) in path.enumerated() {
        let existing: TilingContainer
        if index == 0 {
            existing = root
        } else if frame.original.parent === parent {
            existing = frame.original
        } else if let recovered = recoveredContainers[ObjectIdentifier(frame.original)], recovered.parent === parent {
            existing = recovered
        } else {
            break
        }
        // New live children constitute a changed layout even without a layout callback.
        // Validate the complete existing path before mutating its style or weights.
        if existing.children.contains(where: { child in
            child !== window && child.allInhabitedLeafWindowsRecursive.isEmpty == false &&
                !frame.children.contains(where: { $0.matches(child) })
        }) { return false }
        parent = existing
    }
    return true
}

@MainActor private func restoreSiblingWeights(_ anchors: [RecoveryAnchor], in parent: TilingContainer) {
    guard parent.layout == .tiles else { return }
    for anchor in anchors {
        if let child = parent.children.first(where: { anchor.matches($0) }) {
            child.setWeight(parent.orientation, anchor.weight)
        }
    }
}

@MainActor private func recoveryParent(
    for window: Window,
    record: WindowRecoveryRecord,
    workspace: Workspace,
) -> (parent: TilingContainer, usesLayoutHints: Bool) {
    let root = workspace.rootTilingContainer
    guard let path = record.path, let originalRoot = path.first else { return (root, false) }
    let hasOtherWindows = root.allLeafWindowsRecursive.contains { $0 !== window }
    if hasOtherWindows && (root.orientation != originalRoot.orientation || root.layout != originalRoot.layout) {
        return (root, false)
    }
    guard layoutHintsFit(path, root: root, returning: window) else { return (root, false) }
    if !hasOtherWindows {
        root.restoreRecoveryLayout(orientation: originalRoot.orientation, layout: originalRoot.layout)
    }
    recoveredContainers[ObjectIdentifier(originalRoot.original)] = root
    restoreSiblingWeights(originalRoot.children, in: root)
    var parent = root
    for frame in path.dropFirst() {
        let key = ObjectIdentifier(frame.original)
        let container: TilingContainer
        if frame.original.parent === parent {
            container = frame.original
            container.restoreRecoveryLayout(orientation: frame.orientation, layout: frame.layout)
        } else if let recovered = recoveredContainers[key], recovered.parent === parent {
            container = recovered
            container.restoreRecoveryLayout(orientation: frame.orientation, layout: frame.layout)
        } else {
            let index = insertionIndex(siblings: frame.siblings, originalIndex: frame.index, in: parent, excluding: frame.original)
            if frame.original.parent == nil && frame.original.children.isEmpty {
                container = frame.original
                container.restoreRecoveryLayout(orientation: frame.orientation, layout: frame.layout)
                container.bind(to: parent, adaptiveWeight: frame.weight, index: index)
            } else {
                container = TilingContainer(parent: parent, adaptiveWeight: frame.weight, frame.orientation, frame.layout, index: index)
            }
        }
        recoveredContainers[key] = container
        restoreSiblingWeights(frame.children, in: container)
        parent = container
    }
    return (parent, true)
}

@MainActor private func releaseUnusedContainerReferences() {
    guard !recoveredContainers.isEmpty else { return }
    var retained: Set<ObjectIdentifier> = []
    for record in recoveryRecords.values {
        for frame in record.path ?? [] {
            retained.insert(ObjectIdentifier(frame.original))
            for case .container(let container, _) in frame.siblings + frame.children { retained.insert(ObjectIdentifier(container)) }
        }
        for case .container(let container, _) in record.siblings { retained.insert(ObjectIdentifier(container)) }
    }
    recoveredContainers = recoveredContainers.filter { retained.contains($0.key) }
}

@MainActor func windowRecoveryWorkspace(windowId: OpaqueWindowId, appPid: Int32) -> Workspace? {
    guard let record = recoveryRecords[windowId], record.appPid == appPid else { return nil }
    return Workspace.get(byName: record.workspaceName)
}

// Preserve the existing fixture API. Production registration uses the synchronous entry
// so cancellation cannot leave a published window awaiting its original membership.
@MainActor func restoreClosedWindowsCacheIfNeeded(newlyDetectedWindow window: Window) async throws -> Bool {
    restoreClosedWindowIfNeeded(window)
}

@MainActor func restoreClosedWindowIfNeeded(_ window: Window) -> Bool {
    guard let record = recoveryRecords[window.windowId], record.appPid == window.app.pid else { return false }
    let workspace = Workspace.get(byName: record.workspaceName)
    window.layoutReason = record.layoutReason
    switch record.parentKind {
        case .tilingContainer:
            let destination = recoveryParent(for: window, record: record, workspace: workspace)
            let index = destination.usesLayoutHints
                ? insertionIndex(siblings: record.siblings, originalIndex: record.index, in: destination.parent, excluding: window)
                : INDEX_BIND_LAST
            window.bind(to: destination.parent, adaptiveWeight: destination.usesLayoutHints ? record.weight : WEIGHT_AUTO, index: index)
        case .floatingWindowsContainer:
            window.bindAsFloatingWindow(to: workspace)
            if isWindowProtectedForRecovery(window.windowId) {
                retainRecoveredFloatingMembership(window, workspace: workspace)
            }
        case .macosFullscreenWindowsContainer:
            window.bind(to: workspace.macOsNativeFullscreenWindowsContainer, adaptiveWeight: WEIGHT_AUTO, index: INDEX_BIND_LAST)
        case .macosHiddenAppsWindowsContainer:
            window.bind(to: workspace.macOsNativeHiddenAppsWindowsContainer, adaptiveWeight: WEIGHT_AUTO, index: INDEX_BIND_LAST)
        case .macosMinimizedWindowsContainer:
            window.bind(to: macosMinimizedWindowsContainer, adaptiveWeight: WEIGHT_AUTO, index: INDEX_BIND_LAST)
        case .macosPopupWindowsContainer:
            window.bind(to: macosPopupWindowsContainer, adaptiveWeight: WEIGHT_AUTO, index: INDEX_BIND_LAST)
    }
    recoveryRecords.removeValue(forKey: window.windowId)
    releaseUnusedContainerReferences()
    return true
}

@MainActor func discardLiveRecoveryCapturesForWorkspaceSwitch() {
    recoveryRecords = recoveryRecords.filter { id, record in record.isPending || Window.get(byId: id) == nil }
    releaseUnusedContainerReferences()
}

@MainActor func invalidateClosedWindowLayoutCache() {
    recoveryRecords = recoveryRecords.filter { id, _ in Window.get(byId: id) == nil }
    for id in Array(recoveryRecords.keys) { recoveryRecords[id]?.invalidateLayoutHints() }
    recoveredContainers = [:]
}

@MainActor private func invalidateLayoutHints(in workspaceNames: Set<String>) {
    for id in Array(recoveryRecords.keys) where workspaceNames.contains(recoveryRecords[id].orDie().workspaceName) {
        recoveryRecords[id]?.invalidateLayoutHints()
    }
    releaseUnusedContainerReferences()
}

@MainActor func forgetClosedWindowRecovery(windowId: OpaqueWindowId) {
    forgetProtectedFloatingWindowRecovery(windowId: windowId)
    var workspaces: Set<String> = []
    if let record = recoveryRecords.removeValue(forKey: windowId), record.parentKind == .tilingContainer {
        workspaces.insert(record.workspaceName)
    }
    if let window = Window.get(byId: windowId), window.parent is TilingContainer, let workspace = window.nodeWorkspace {
        workspaces.insert(workspace.name)
    }
    invalidateLayoutHints(in: workspaces)
}

@MainActor func forgetClosedWindowRecovery(appPid: Int32) {
    forgetProtectedFloatingWindowRecovery(appPid: appPid)
    var affected = Set(recoveryRecords.values.filter { $0.appPid == appPid && $0.parentKind == .tilingContainer }.map(\.workspaceName))
    for workspace in Workspace.all where workspace.allLeafWindowsRecursive.contains(where: { $0.app.pid == appPid && $0.parent is TilingContainer }) {
        affected.insert(workspace.name)
    }
    recoveryRecords = recoveryRecords.filter { $0.value.appPid != appPid }
    invalidateLayoutHints(in: affected)
}

@MainActor func discardRecoveryRecordForAliveWindow(_ windowId: OpaqueWindowId, preserveFloatingMembership: Bool) {
    guard !isWindowRecoverySuspended, let record = recoveryRecords.removeValue(forKey: windowId) else { return }
    if preserveFloatingMembership,
       record.parentKind == .floatingWindowsContainer,
       let window = Window.get(byId: windowId),
       window.isFloating,
       let workspace = window.nodeWorkspace,
       workspace.name == record.workspaceName
    {
        // Some windows survive AX discovery throughout the transition. Their source
        // workspace can still become temporarily invisible during monitor fallback.
        retainRecoveredFloatingMembership(window, workspace: workspace)
    }
    releaseUnusedContainerReferences()
}

@MainActor func resetClosedWindowsCache() {
    resetProtectedFloatingWindowRecovery()
    recoveryRecords = [:]
    recoveredContainers = [:]
}
