import Common

enum WindowRecoverySuspensionReason: Hashable {
    case systemSleep
    case displaySleep
    case sessionInactive
    case screenLocked
}

// Physical system transitions protect a cohort of existing window identities. Each
// suspension source ends independently; display wake cannot end session-lock recovery.
@MainActor private var protectedWindowOwners: [OpaqueWindowId: Int32] = [:]
@MainActor private var suspensionReasons: Set<WindowRecoverySuspensionReason> = []

private struct RecoveredFloatingMembership {
    let workspaceName: String
    let appPid: Int32
}

@MainActor private var recoveredFloatingMemberships: [OpaqueWindowId: RecoveredFloatingMembership] = [:]

@MainActor var isWindowRecoverySuspended: Bool { !suspensionReasons.isEmpty }

extension Window {
    var isFloatingForRecovery: Bool {
        isFloating || layoutReason == .macos(prevParentKind: .floatingWindowsContainer)
    }
}

@MainActor func beginFloatingWindowSleepRecovery(
    _ windows: [Window],
    reason: WindowRecoverySuspensionReason = .systemSleep,
) {
    suspensionReasons.insert(reason)
    protectFloatingWindowsForSystemTransition(windows)
}

@MainActor func endFloatingWindowSleepRecovery(reason: WindowRecoverySuspensionReason = .systemSleep) {
    suspensionReasons.remove(reason)
}

@MainActor func protectFloatingWindowsForSystemTransition(_ windows: [Window]) {
    let eligible = windows.filter { $0.lifeStatus.isInhabited && $0.nodeWorkspace != nil }
    // Capture membership and layout before monitor fallback, AX disappearance, or callbacks.
    // Existing pending records retain the original capture across overlapping transitions.
    captureWindowRecoveryBeforeSystemTransition(eligible)
    for window in eligible {
        protectedWindowOwners[window.windowId] = window.app.pid
    }
}

@MainActor func isWindowProtectedForRecovery(_ windowId: OpaqueWindowId) -> Bool {
    protectedWindowOwners[windowId] != nil
}

@MainActor func isFloatingWindowProtectedForRecovery(_ windowId: OpaqueWindowId) -> Bool {
    isWindowProtectedForRecovery(windowId)
}

@MainActor func finishFloatingWindowRecovery(_ windowId: OpaqueWindowId) {
    guard !isWindowRecoverySuspended else { return }
    discardRecoveryRecordForAliveWindow(windowId, preserveFloatingMembership: isWindowProtectedForRecovery(windowId))
    protectedWindowOwners.removeValue(forKey: windowId)
}

@MainActor func retainRecoveredFloatingMembership(_ window: Window, workspace: Workspace) {
    recoveredFloatingMemberships[window.windowId] = RecoveredFloatingMembership(workspaceName: workspace.name, appPid: window.app.pid)
}

@MainActor func shouldPreserveRecoveredFloatingMembership(_ window: Window, workspace: Workspace) -> Bool {
    if hasProtectedWindowRecoveryCapture(window, workspace: workspace) { return true }
    guard let membership = recoveredFloatingMemberships[window.windowId] else { return false }
    if window.app.pid != membership.appPid || workspace.name != membership.workspaceName ||
        !window.isFloatingForRecovery || workspace.isVisible
    {
        recoveredFloatingMemberships.removeValue(forKey: window.windowId)
        return false
    }
    return true
}

@MainActor func releaseRecoveredFloatingMembershipOnWorkspaceSwitch() {
    recoveredFloatingMemberships = [:]
    // A deliberate switch may make live floating windows follow. If those windows
    // disappear later, capture their new membership rather than their pre-switch one.
    discardLiveRecoveryCapturesForWorkspaceSwitch()
}

@MainActor func forgetProtectedFloatingWindowRecovery(windowId: OpaqueWindowId) {
    protectedWindowOwners.removeValue(forKey: windowId)
    recoveredFloatingMemberships.removeValue(forKey: windowId)
}

@MainActor func forgetProtectedFloatingWindowRecovery(appPid: Int32) {
    protectedWindowOwners = protectedWindowOwners.filter { $0.value != appPid }
    recoveredFloatingMemberships = recoveredFloatingMemberships.filter { $0.value.appPid != appPid }
}

@MainActor func resetProtectedFloatingWindowRecovery() {
    suspensionReasons = []
    protectedWindowOwners = [:]
    recoveredFloatingMemberships = [:]
}
