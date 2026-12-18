import Common
import Foundation

@MainActor private var lastKnownNativeFocusedWindowId: OpaqueWindowId? = nil
@MainActor private weak var lastKnownNativeFocusedWindow: Window? = nil

/// The data should flow (from nativeFocused to focused) and
///                      (from nativeFocused to lastKnownNativeFocusedWindowId)
/// Alternative names: takeFocusFromMacOs, syncFocusFromMacOs
@MainActor func updateFocusCache(
    _ nativeFocused: Window?,
    appPid: Int32? = nil,
    timedOut: Bool = false,
    now: TimeInterval = ProcessInfo.processInfo.systemUptime,
) {
    let isPopup = nativeFocused?.parent is MacosPopupWindowsContainer
    let wasProtecting = wakeFocusRecovery.isProtecting
    let isUsableNativeFocus = nativeFocused != nil && !timedOut && !isPopup && nativeFocused?.app.isHidden == false
    if wakeFocusRecovery.observe(usable: isUsableNativeFocus, now: now) {
        // Missing AX reports cannot erase identity during sleep/password entry.
        // Successful reports are observations only, not logical focus or membership.
        if isUsableNativeFocus, let nativeFocused { recordNativeFocusedWindow(nativeFocused) }
        return
    }
    if wasProtecting { cancelWakeFocusSynchronization() }
    if isPopup {
        // Popups are excluded from logical/cache focus, but must retain native
        // foreground authority over any pending or already queued wake correction.
        cancelWakeFocusSynchronization()
        return
    }
    if !timedOut, nativeFocused?.windowId != lastKnownNativeFocusedWindowId {
        // A new post-unlock native selection is authoritative, not wake replay.
        cancelWakeFocusSynchronization()
    }
    if timedOut {
        // An observed app change invalidates its predecessor's cached native ID.
        // Keep the weak selected-window identity so a pending hide survives normalization.
        if let appPid, let lastKnownNativeFocusedWindow, appPid != lastKnownNativeFocusedWindow.app.pid {
            cancelWakeFocusSynchronization()
            lastKnownNativeFocusedWindowId = nil
        }
        return
    }
    let focus = globalFocus
    // Normalization can move the raw selected window outside its workspace, and
    // a protected successor report may already have replaced the weak native reference.
    let hideCandidates = [focus.windowOrNil, lastKnownNativeFocusedWindow].compactMap { $0 } +
        macosMinimizedWindowsContainer.allLeafWindowsRecursive
    let hidingFloatingWindow = hideCandidates.first { window in
        window.isFloatingForRecovery && window.lifeStatus != .dead &&
            window.app.isHidden && isSelectedFocusWindow(window, on: focus.workspace) &&
            (window.nodeWorkspace == nil || window.nodeWorkspace === focus.workspace)
    }
    if let hidingFloatingWindow {
        // Keep the selected identity through missing/stale reports from the hiding app.
        // A different foreground app completes the handoff even when it has no window.
        if let nativeFocused {
            guard !nativeFocused.app.isHidden else { return }
        } else {
            guard let appPid, appPid != hidingFloatingWindow.app.pid else { return }
        }
        let replacement: Window?
        if let nativeFocused, nativeFocused.nodeWorkspace === focus.workspace && nativeFocused.isVisibleFocusCandidate {
            replacement = nativeFocused
        } else {
            replacement = mostRecentWindow(in: focus.workspace, matching: { $0.isVisibleFocusCandidate })
        }
        if setFocus(to: LiveFocus(windowOrNil: replacement, workspace: focus.workspace)) {
            wakeFocusRecovery.completeNativeRebase()
        }
        // Remember the native report even when keeping an empty destination workspace.
        // Repeated reports of that same window then preserve ordinary empty-monitor focus.
        recordNativeFocusedWindow(nativeFocused)
        if replacement !== nativeFocused { replacement?.nativeFocus() }
        return
    }
    // Cmd-H has priority over fail-open rebasing: stale hidden reports must not
    // resume membership, and a valid hide successor completes the rebase above.
    if wakeFocusRecovery.needsNativeRebase, let nativeFocused {
        // A stale report from a still-hidden app is not a foreground handoff.
        guard !nativeFocused.app.isHidden else { return }
        _ = resumeFloatingWindowBeforeNativeFocus(nativeFocused, on: globalFocus.workspace)
        if nativeFocused.focusWindow(preserveRecoveredFloatingMembership: true) {
            wakeFocusRecovery.completeNativeRebase()
        }
        recordNativeFocusedWindow(nativeFocused)
        return
    }
    // A missing AX window from the same app must not erase an intentional empty
    // selection. A different windowless foreground app is an actual app transition.
    if nativeFocused == nil, focus.windowOrNil == nil,
       let lastKnownNativeFocusedWindow, lastKnownNativeFocusedWindow.lifeStatus.isInhabited,
       appPid == lastKnownNativeFocusedWindow.app.pid, !lastKnownNativeFocusedWindow.app.isHidden { return }
    let resumedFloatingWindow = nativeFocused.map { resumeFloatingWindowBeforeNativeFocus($0, on: globalFocus.workspace) } ?? false
    if resumedFloatingWindow || nativeFocused?.windowId != lastKnownNativeFocusedWindowId {
        _ = nativeFocused?.focusWindow(preserveRecoveredFloatingMembership: true)
    }
    recordNativeFocusedWindow(nativeFocused)
}

@MainActor func isLastObservedNativeFocus(_ window: Window) -> Bool {
    lastKnownNativeFocusedWindowId == window.windowId
}

@MainActor private func recordNativeFocusedWindow(_ window: Window?) {
    lastKnownNativeFocusedWindowId = window?.windowId
    lastKnownNativeFocusedWindow = window
    if let macWindow = window as? MacWindow {
        macWindow.macApp.lastFocusedNativeWindowOpaqueId = macWindow.windowId
    }
}

@MainActor func resumeFloatingWindowBeforeNativeFocus(_ window: Window, on workspace: Workspace) -> Bool {
    guard config.crossWorkspaceFloatingWindows,
          window.layoutReason == .macos(prevParentKind: .floatingWindowsContainer)
    else { return false }
    switch window.windowParentCases {
        case .macosHiddenAppsWindowsContainer, .macosMinimizedWindowsContainer:
            // Capture the destination before focusWindow() can reveal the old workspace.
            window.layoutReason = .standard
            window.bindAsFloatingWindow(to: workspace)
            forgetClosedWindowRecovery(windowId: window.windowId)
            return true
        default:
            return false
    }
}
