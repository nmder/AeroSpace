import Common

@MainActor private var lastKnownNativeFocusedWindowId: OpaqueWindowId? = nil

/// The data should flow (from nativeFocused to focused) and
///                      (from nativeFocused to lastKnownNativeFocusedWindowId)
/// Alternative names: takeFocusFromMacOs, syncFocusFromMacOs
@MainActor func updateFocusCache(_ nativeFocused: Window?) {
    if nativeFocused?.parent is MacosPopupWindowsContainer {
        return
    }
    let resumedFloatingWindow = nativeFocused.map { resumeFloatingWindowBeforeNativeFocus($0, on: globalFocus.workspace) } ?? false
    if resumedFloatingWindow || nativeFocused?.windowId != lastKnownNativeFocusedWindowId {
        _ = nativeFocused?.focusWindow(preserveRecoveredFloatingMembership: true)
        lastKnownNativeFocusedWindowId = nativeFocused?.windowId
    }
    if let macWindow = nativeFocused as? MacWindow {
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
