import Common

@MainActor func normalizeLayoutReason() async throws {
    for workspace in Workspace.all {
        let windows: [Window] = workspace.allLeafWindowsRecursive
        try await _normalizeLayoutReason(workspace: workspace, windows: windows)
    }
    try await _normalizeLayoutReason(workspace: globalFocus.workspace, windows: macosMinimizedWindowsContainer.children.filterIsInstance(of: Window.self))
    try await validateStillPopups()
}

@MainActor private func validateStillPopups() async throws {
    for node in macosPopupWindowsContainer.children {
        let popup = (node as! MacWindow)
        let windowLevel = try await popup.getWindowLevel(.cancellable)
        if try await popup.isWindowHeuristic(windowLevel, .cancellable) == .succ(true) {
            if case .succ = try await popup.relayoutWindow(on: globalFocus.workspace, .cancellable) {
                await runOnWindowDetected(ifConventional: popup)
            }
        }
    }
}

@MainActor private func _normalizeLayoutReason(workspace: Workspace, windows: [Window]) async throws {
    let cm = CancellationMode.cancellable
    let states = try await windows.mapConcurrentlyOnMain(cm) { try await $0.getMacosWindowNativeState(cm) }
    for (window, state) in zip(windows, states) {
        let isMacosFullscreen = state == .nativeFullscreen
        let isMacosMinimized = state == .nativeMinimized
        let isMacosWindowOfHiddenApp = !isMacosFullscreen && !isMacosMinimized &&
            !config.automaticallyUnhideMacosHiddenApps && window.macAppUnsafe.nsApp.isHidden
        switch window.layoutReason {
            case .standard:
                guard let parent = window.windowParentCases else { continue }
                switch true {
                    case isMacosFullscreen:
                        window.layoutReason = .macos(prevParentKind: parent.kind)
                        window.bind(to: workspace.macOsNativeFullscreenWindowsContainer, adaptiveWeight: WEIGHT_DOESNT_MATTER, index: INDEX_BIND_LAST)
                    case isMacosMinimized:
                        window.layoutReason = .macos(prevParentKind: parent.kind)
                        window.bind(to: macosMinimizedWindowsContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
                    case isMacosWindowOfHiddenApp:
                        window.layoutReason = .macos(prevParentKind: parent.kind)
                        if !config.crossWorkspaceFloatingWindows || !window.isFloating {
                            window.bind(to: workspace.macOsNativeHiddenAppsWindowsContainer, adaptiveWeight: WEIGHT_DOESNT_MATTER, index: INDEX_BIND_LAST)
                        } else {
                            window.bind(to: macosMinimizedWindowsContainer, adaptiveWeight: WEIGHT_DOESNT_MATTER, index: INDEX_BIND_LAST)
                        }
                    default:
                        if shouldRelocateFloatingWindowAcrossWorkspaces(
                            window,
                            workspace: workspace,
                            awaitingDisplay: isWorkspaceAwaitingDisplay(workspace),
                        ) {
                            guard let windowRect = try await window.getAxRect(.cancellable) else { continue }
                            let targetWorkspace = globalFocus.workspace
                            window.setAxFrame(
                                floatingWindowTargetTopLeft(
                                    windowRect: windowRect,
                                    sourceMonitorRect: workspace.workspaceMonitorInfo.visibleRect,
                                    targetMonitorRect: targetWorkspace.workspaceMonitorInfo.visibleRect,
                                ),
                                nil,
                            )
                            window.bindAsFloatingWindow(to: targetWorkspace)
                        }
                }
            case .macos(let prevParentKind):
                if !isMacosFullscreen && !isMacosMinimized && !isMacosWindowOfHiddenApp {
                    try await exitMacOsNativeUnconventionalState(window: window, prevParentKind: prevParentKind, workspace: workspace, .cancellable)
                }
        }
    }
}

@MainActor func shouldRelocateFloatingWindowAcrossWorkspaces(
    _ window: Window,
    workspace: Workspace,
    awaitingDisplay: Bool,
) -> Bool {
    let preserveRecovery = shouldPreserveRecoveredFloatingMembership(window, workspace: workspace)
    return config.crossWorkspaceFloatingWindows && window.isFloating && window.lifeStatus.isInhabited &&
        !workspace.isVisible && !awaitingDisplay && !preserveRecovery
}

@MainActor func exitMacOsNativeUnconventionalState(
    window: Window,
    prevParentKind: WindowParentCases.Kind,
    workspace: Workspace,
    _ cm: CancellationMode,
) async throws {
    window.layoutReason = .standard
    var relayoutResult: ResOrTimeout<Void> = .succ(())
    switch prevParentKind {
        case .floatingWindowsContainer:
            window.bindAsFloatingWindow(to: workspace)
            _ = window.focusWindow(preserveRecoveredFloatingMembership: true)
        case .tilingContainer:
            relayoutResult = try await window.relayoutWindow(on: workspace, cm, forceTile: true)
        case .macosPopupWindowsContainer: // Since the window was minimized/fullscreened it was mistakenly detected as popup. Relayout the window
            relayoutResult = try await window.relayoutWindow(on: workspace, cm)
        case .macosMinimizedWindowsContainer, .macosFullscreenWindowsContainer, .macosHiddenAppsWindowsContainer: // wtf case, should never be possible. But If encounter it, let's just re-layout window
            relayoutResult = try await window.relayoutWindow(on: workspace, cm)
    }
    if case .timeout = relayoutResult {
        window.layoutReason = .macos(prevParentKind: prevParentKind)
    }
}
