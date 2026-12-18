import AppKit
import Common

enum EffectiveLeaf {
    case window(Window)
    case emptyWorkspace(Workspace)
}
extension LiveFocus {
    var asLeaf: EffectiveLeaf {
        if let windowOrNil { .window(windowOrNil) } else { .emptyWorkspace(workspace) }
    }
}

/// This object should be only passed around but never memorized
/// Alternative name: ResolvedFocus
struct LiveFocus: AeroAny, Equatable {
    let windowOrNil: Window?
    var workspace: Workspace

    @MainActor fileprivate var frozen: FrozenFocus {
        return FrozenFocus(
            windowId: windowOrNil?.windowId,
            workspaceName: workspace.name,
            monitorId_oneBased: workspace.workspaceMonitorInfo.monitorId_oneBased ?? 0,
            physicalDisplayId: workspace.workspaceMonitorInfo.physicalDisplayId,
        )
    }
}

/// "old", "captured", "frozen in time" Focus
/// It's safe to keep a hard reference to this object.
/// Unlike in LiveFocus, information inside FrozenFocus isn't guaranteed to be self-consistent.
/// window - workspace - monitor relation could change since the moment object was created
private struct FrozenFocus: AeroAny, Equatable, Sendable {
    let windowId: OpaqueWindowId?
    let workspaceName: String
    // monitorId is not part of the focus. We keep it here only for 'on-focused-monitor-changed' to work
    let monitorId_oneBased: Int
    let physicalDisplayId: String

    @MainActor var live: LiveFocus { // Important: don't access focus.monitorId here. monitorId is not part of the focus. Always prefer workspace
        let window: Window? = windowId.flatMap { Window.get(byId: $0) }
        let workspace = Workspace.get(byName: workspaceName)

        let workspaceFocus = workspace.toLiveFocus(visibleWindowsOnly: windowId == nil)
        let windowFocus = window?.toLiveFocusOrNil() ?? workspaceFocus

        return workspaceFocus.workspace != windowFocus.workspace
            ? workspaceFocus // If window and workspace become separated prefer workspace
            : windowFocus
    }
}

@MainActor private var _focus: FrozenFocus = {
    let monitor = mainMonitorInfo
    return FrozenFocus(
        windowId: nil,
        workspaceName: monitor.visibleWorkspace.name,
        monitorId_oneBased: monitor.monitorId_oneBased ?? 0,
        physicalDisplayId: monitor.physicalDisplayId,
    )
}()

/// Global focus.
/// Commands must be cautious about accessing this property directly. There are legitimate cases.
/// But, in general, commands must firstly check --window-id, --workspace, AEROSPACE_WINDOW_ID env and
/// AEROSPACE_WORKSPACE env before accessing the global focus.
@MainActor var globalFocus: LiveFocus { _focus.live }

/// Hiding can make the selected window unfocusable before native focus reports its successor.
/// Check the stored selection so a workspace fallback does not erase that transition.
@MainActor func isSelectedFocusWindow(_ window: Window, on workspace: Workspace) -> Bool {
    _focus.windowId == window.windowId && _focus.workspaceName == workspace.name
}

@MainActor func setFocus(to newFocus: LiveFocus) -> Bool {
    if _focus == newFocus.frozen { return true }
    invalidateWakeFocusSynchronization()
    let oldFocus = globalFocus
    // Normalize mruWindow when focus away from a workspace
    if oldFocus.workspace != newFocus.workspace {
        oldFocus.windowOrNil?.markAsMostRecentChild()
    }

    _focus = newFocus.frozen
    let status = newFocus.workspace.workspaceMonitorInfo.setVisibleWorkspace(newFocus.workspace)

    newFocus.windowOrNil?.markAsMostRecentChild()
    return status
}
extension Window {
    @MainActor var isVisibleFocusCandidate: Bool {
        lifeStatus.isInhabited && layoutReason == .standard &&
            (isFloating || parent is TilingContainer) && !app.isHidden &&
            (app as? MacApp)?.nsApp.isTerminated != true
    }

    @MainActor func focusWindow(preserveRecoveredFloatingMembership: Bool = false) -> Bool {
        if let focus = toLiveFocusOrNil() {
            if !preserveRecoveredFloatingMembership { supersedeWakeFocusRecoveryForExplicitSelection() }
            if !preserveRecoveredFloatingMembership && focus.workspace != globalFocus.workspace {
                releaseRecoveredFloatingMembershipOnWorkspaceSwitch()
            }
            return setFocus(to: focus)
        } else {
            // todo We should also exit-native-hidden/unminimize[/exit-native-fullscreen?] window if we want to fix ID-B6E178F2
            //      and retry to focus the window. Otherwise, it's not possible to focus minimized/hidden windows
            return false
        }
    }

    @MainActor func toLiveFocusOrNil() -> LiveFocus? { visualWorkspace.map { LiveFocus(windowOrNil: self, workspace: $0) } }
}
extension Workspace {
    @MainActor func focusWorkspace() -> Bool {
        supersedeWakeFocusRecoveryForExplicitSelection()
        if self != globalFocus.workspace { releaseRecoveredFloatingMembershipOnWorkspaceSwitch() }
        return setFocus(to: toLiveFocus())
    }

    @MainActor func toLiveFocus(visibleWindowsOnly: Bool = false) -> LiveFocus {
        // A stored empty selection must not resolve back to a hidden or unconventional window.
        // Explicit workspace/window focus retains its existing native-window behavior.
        let window = visibleWindowsOnly
            ? mostRecentWindow(in: self, matching: { $0.isVisibleFocusCandidate })
            : mostRecentWindowRecursive
        return LiveFocus(windowOrNil: window, workspace: self)
    }
}

/// Resolve MRU order while skipping ineligible windows, retaining the ordinary child-order fallback.
@MainActor func mostRecentWindow(in node: TreeNode, matching predicate: (Window) -> Bool) -> Window? {
    if let window = node as? Window { return predicate(window) ? window : nil }
    let recentChildren = Array(node._mruChildren)
    for child in recentChildren {
        if let window = mostRecentWindow(in: child, matching: predicate) { return window }
    }
    for child in node.children where !recentChildren.contains(child) {
        if let window = mostRecentWindow(in: child, matching: predicate) { return window }
    }
    return nil
}

@MainActor private var _lastKnownFocus: FrozenFocus = _focus

// Used by workspace-back-and-forth
@MainActor var _prevFocusedWorkspaceName: String? = nil {
    didSet {
        prevFocusedWorkspaceDate = .now
    }
}
@MainActor var prevFocusedWorkspaceDate: Date = .distantPast
@MainActor var prevFocusedWorkspace: Workspace? { _prevFocusedWorkspaceName.map { Workspace.get(byName: $0) } }

// Used by focus-back-and-forth
@MainActor private var _prevFocus: FrozenFocus? = nil
@MainActor var prevFocus: LiveFocus? { _prevFocus?.live.takeIf { $0 != globalFocus } }

@MainActor private var onFocusChangedRecursionGuard = false
// Should be called in refreshSession
@MainActor func checkOnFocusChangedCallbacks_nonCancellable() async {
    if refreshSessionEvent?.isStartup == true {
        return
    }
    let focus = globalFocus
    let frozenFocus = focus.frozen
    var hasFocusChanged = false
    var hasFocusedWorkspaceChanged = false
    let previousPhysicalDisplayId = _lastKnownFocus.physicalDisplayId
    if frozenFocus != _lastKnownFocus {
        _prevFocus = _lastKnownFocus
        hasFocusChanged = true
    }
    if frozenFocus.workspaceName != _lastKnownFocus.workspaceName {
        _prevFocusedWorkspaceName = _lastKnownFocus.workspaceName
        hasFocusedWorkspaceChanged = true
    }
    _lastKnownFocus = frozenFocus

    if onFocusChangedRecursionGuard { return }
    onFocusChangedRecursionGuard = true
    defer { onFocusChangedRecursionGuard = false }
    if hasFocusChanged {
        _ = await onFocusChanged(.defaultEnv, CmdIoImpl.emptyStdinIgnoringOut, focus)
    }
    if let _prevFocusedWorkspaceName, hasFocusedWorkspaceChanged {
        onWorkspaceChanged(_prevFocusedWorkspaceName, frozenFocus.workspaceName, focus)
    }
    _ = await onFocusedMonitorChangedIfNeeded(
        previousDisplayId: previousPhysicalDisplayId,
        currentDisplayId: frozenFocus.physicalDisplayId,
        .defaultEnv,
        CmdIoImpl.emptyStdinIgnoringOut,
        focus,
    )
}

@MainActor func onFocusedMonitorChangedIfNeeded(
    previousDisplayId: String,
    currentDisplayId: String,
    _ env: CmdEnv,
    _ io: CmdIo,
    _ focus: LiveFocus,
) async -> Int32ExitCode {
    // Display sequence numbers may be reassigned by macOS after sleep/fullscreen.
    // Mouse-follow callbacks must track the physical display, not its current index.
    guard previousDisplayId != currentDisplayId else { return Int32ExitCode(rawValue: EXIT_CODE_ZERO) }
    return await onFocusedMonitorChanged(env, io, focus)
}

@MainActor func onFocusedMonitorChanged(_ env: CmdEnv, _ io: CmdIo, _ focus: LiveFocus) async -> Int32ExitCode {
    broadcastEvent(.focusedMonitorChanged(
        workspace: focus.workspace.name,
        monitorId_oneBased: focus.workspace.workspaceMonitorInfo.monitorId_oneBased ?? 0,
    ))
    return await config.onFocusedMonitorChanged.run(env.withFocus(focus), io)
}

@MainActor func onFocusChanged(_ env: CmdEnv, _ io: CmdIo, _ focus: LiveFocus) async -> Int32ExitCode {
    broadcastEvent(.focusChanged(
        windowId: focus.windowOrNil?.windowId,
        workspace: focus.workspace.name,
    ))
    return await config.onFocusChanged.run(env.withFocus(focus), io)
}

@MainActor private func onWorkspaceChanged(_ oldWorkspace: String, _ newWorkspace: String, _ focus: LiveFocus) {
    broadcastEvent(.workspaceChanged(
        workspace: newWorkspace,
        prevWorkspace: oldWorkspace,
    ))
    if let exec = config.execOnWorkspaceChange.first {
        let process = Process()
        process.executableURL = URL(filePath: exec)
        process.arguments = Array(config.execOnWorkspaceChange.dropFirst())
        var environment = config.execConfig.envVariables
        environment[AEROSPACE_FOCUSED_WORKSPACE] = newWorkspace
        environment[AEROSPACE_PREV_WORKSPACE] = oldWorkspace
        switch focus.asLeaf {
            case .emptyWorkspace(let w):
                environment[AEROSPACE_WORKSPACE] = w.name
                environment[AEROSPACE_WINDOW_ID] = nil
            case .window(let w):
                environment[AEROSPACE_WORKSPACE] = nil
                environment[AEROSPACE_WINDOW_ID] = w.windowId.description
        }
        process.environment = environment
        _ = Result { try process.run() }
    }
}
