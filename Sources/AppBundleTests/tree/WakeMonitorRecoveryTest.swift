@testable import AppBundle
import Common
import CoreFoundation
import Testing

@MainActor
@Suite(.serializedGlobally)
struct WakeMonitorRecoveryTest {
    init() { setUpWorkspacesForTests() }

    @Test func recreatedWorkspacesRecoverExternalPlacementWithStaggeredWindows() async throws {
        let external = RecoveryMonitor()
        reconcileMonitors([mainMonitorInfo, external])
        defer {
            resetClosedWindowsCache()
            reconcileMonitors([mainMonitorInfo])
        }
        let first = Workspace.get(byName: "wake-first")
        let second = Workspace.get(byName: "wake-second")
        #expect(external.bindWorkspace(first))
        #expect(external.bindWorkspace(second))
        recordExplicitWorkspaceMonitorMove(first)
        recordExplicitWorkspaceMonitorMove(second)
        let firstWindow = TestWindow.new(id: 1, parent: first.rootTilingContainer)
        let secondWindow = TestWindow.new(id: 2, parent: second.rootTilingContainer)
        let focused = globalFocus.workspace
        cacheClosedWindowIfNeeded()
        firstWindow.unbindFromParent()
        secondWindow.unbindFromParent()
        Workspace.garbageCollectUnusedWorkspaces()
        #expect(first.parent == nil)
        #expect(second.parent == nil)
        reconcileMonitors([mainMonitorInfo])
        reconcileMonitors([mainMonitorInfo, external])

        secondWindow.bind(to: focused.rootTilingContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        #expect(try await restoreClosedWindowsCacheIfNeeded(newlyDetectedWindow: secondWindow))
        firstWindow.bind(to: focused.rootTilingContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        #expect(try await restoreClosedWindowsCacheIfNeeded(newlyDetectedWindow: firstWindow))

        #expect(firstWindow.nodeWorkspace?.name == first.name)
        #expect(secondWindow.nodeWorkspace?.name == second.name)
        #expect(firstWindow.nodeWorkspace?.workspaceMonitorInfo.physicalDisplayId == external.physicalDisplayId)
        #expect(secondWindow.nodeWorkspace?.workspaceMonitorInfo.physicalDisplayId == external.physicalDisplayId)
        #expect(mainMonitorInfo.visibleWorkspace === focused)
    }

    @Test func layoutCallbackAndDisplaySwitchPreserveDelayedWindowRecovery() async throws {
        let external = RecoveryMonitor()
        reconcileMonitors([mainMonitorInfo, external])
        defer {
            resetClosedWindowsCache()
            reconcileMonitors([mainMonitorInfo])
        }
        let first = Workspace.get(byName: "callback-monitor-first")
        let second = Workspace.get(byName: "callback-monitor-second")
        #expect(external.bindWorkspace(first))
        #expect(external.bindWorkspace(second))
        recordExplicitWorkspaceMonitorMove(first)
        recordExplicitWorkspaceMonitorMove(second)
        let firstWindow = TestWindow.new(id: 1, parent: first.rootTilingContainer)
        let secondWindow = TestWindow.new(id: 2, parent: second.rootTilingContainer)
        let mainWorkspace = globalFocus.workspace
        cacheClosedWindowIfNeeded()
        firstWindow.unbindFromParent()
        secondWindow.unbindFromParent()
        reconcileMonitors([mainMonitorInfo])
        firstWindow.bind(to: mainWorkspace.rootTilingContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        #expect(try await restoreClosedWindowsCacheIfNeeded(newlyDetectedWindow: firstWindow))

        let detected = TestWindow.new(id: 3, parent: mainWorkspace.rootTilingContainer)
        config.onWindowDetected = [WindowDetectedCallback(
            matcher: .command(.empty), rawRun: parseCommand("layout floating").cmdOrDie,
        )]
        await runOnWindowDetected(ifConventional: detected)
        #expect(detected.isFloating)
        reconcileMonitors([mainMonitorInfo, external])
        let externalWorkspace = Workspace.get(byName: first.name)
        #expect(externalWorkspace.focusWorkspace())

        secondWindow.bind(to: externalWorkspace.rootTilingContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        #expect(try await restoreClosedWindowsCacheIfNeeded(newlyDetectedWindow: secondWindow))

        #expect(firstWindow.nodeWorkspace?.name == first.name)
        #expect(secondWindow.nodeWorkspace?.name == second.name)
        #expect(firstWindow.nodeWorkspace?.workspaceMonitorInfo.physicalDisplayId == external.physicalDisplayId)
        #expect(secondWindow.nodeWorkspace?.workspaceMonitorInfo.physicalDisplayId == external.physicalDisplayId)
        #expect(mainMonitorInfo.visibleWorkspace === mainWorkspace)
        #expect(external.visibleWorkspace === externalWorkspace)
    }

    @Test func staleWindowSnapshotDoesNotUndoNewMonitorPlacement() async throws {
        let external = RecoveryMonitor()
        reconcileMonitors([mainMonitorInfo, external])
        defer {
            resetClosedWindowsCache()
            reconcileMonitors([mainMonitorInfo])
        }
        let workspace = Workspace.get(byName: "new-placement")
        #expect(external.bindWorkspace(workspace))
        recordExplicitWorkspaceMonitorMove(workspace)
        let window = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        cacheClosedWindowIfNeeded()
        #expect(mainMonitorInfo.bindWorkspace(workspace))
        recordExplicitWorkspaceMonitorMove(workspace)

        #expect(try await restoreClosedWindowsCacheIfNeeded(newlyDetectedWindow: window))

        #expect(window.nodeWorkspace === workspace)
        #expect(workspace.workspaceMonitorInfo.physicalDisplayId == mainMonitorInfo.physicalDisplayId)
    }

    @Test func floatingWindowStaysOnItsWorkspaceDuringTemporaryMonitorLoss() {
        config.crossWorkspaceFloatingWindows = true
        let external = RecoveryMonitor()
        reconcileMonitors([mainMonitorInfo, external])
        defer { reconcileMonitors([mainMonitorInfo]) }
        let workspace = Workspace.get(byName: "floating-wake")
        #expect(external.bindWorkspace(workspace))
        recordExplicitWorkspaceMonitorMove(workspace)
        let window = TestWindow.new(id: 1, parent: workspace.floatingWindowsContainer)

        reconcileMonitors([mainMonitorInfo])
        #expect(isWorkspaceAwaitingDisplay(workspace))
        #expect(!shouldRelocateFloatingWindowAcrossWorkspaces(
            window, workspace: workspace, awaitingDisplay: isWorkspaceAwaitingDisplay(workspace),
        ))
        reconcileMonitors([mainMonitorInfo, external])

        #expect(window.nodeWorkspace === workspace)
        #expect(workspace.workspaceMonitorInfo.physicalDisplayId == external.physicalDisplayId)
    }

    @Test func displayDisconnectionProtectsFloatingRecoveryMembership() async throws {
        config.crossWorkspaceFloatingWindows = true
        let external = RecoveryMonitor()
        reconcileMonitors([mainMonitorInfo, external])
        defer {
            resetClosedWindowsCache()
            reconcileMonitors([mainMonitorInfo])
        }
        let workspace = Workspace.get(byName: "display-floating-recovery")
        #expect(external.bindWorkspace(workspace))
        recordExplicitWorkspaceMonitorMove(workspace)
        let beforeDisconnect = TestWindow.new(id: 39, parent: workspace.floatingWindowsContainer)

        reconcileMonitors([mainMonitorInfo])
        #expect(isFloatingWindowProtectedForRecovery(beforeDisconnect.windowId))
        cacheWindowsBeforeDisappearance([beforeDisconnect])
        beforeDisconnect.unbindFromParent()
        reconcileMonitors([mainMonitorInfo, external])
        let returned = TestWindow.new(id: 39, parent: globalFocus.workspace.floatingWindowsContainer)
        #expect(try await restoreClosedWindowsCacheIfNeeded(newlyDetectedWindow: returned))

        #expect(returned.nodeWorkspace === workspace)
        #expect(returned.isFloating)
        #expect(workspace.workspaceMonitorInfo.physicalDisplayId == external.physicalDisplayId)
        finishFloatingWindowRecovery(returned.windowId)
        #expect(!isFloatingWindowProtectedForRecovery(returned.windowId))
    }

    @Test func hiddenFloatingWindowReactivationDoesNotFocusItsOldMonitor() {
        config.crossWorkspaceFloatingWindows = true
        let external = RecoveryMonitor()
        reconcileMonitors([mainMonitorInfo, external])
        defer {
            resetClosedWindowsCache()
            reconcileMonitors([mainMonitorInfo])
        }
        let current = globalFocus.workspace
        let original = Workspace.get(byName: "hidden-external")
        #expect(external.setVisibleWorkspace(original))
        let window = TestWindow.new(id: 39, parent: original.macOsNativeHiddenAppsWindowsContainer)
        window.layoutReason = .macos(prevParentKind: .floatingWindowsContainer)
        updateFocusCache(nil)

        updateFocusCache(window)

        #expect(window.isFloating)
        #expect(window.nodeWorkspace === current)
        #expect(globalFocus.workspace === current)
        #expect(mainMonitorInfo.visibleWorkspace === current)
        #expect(external.visibleWorkspace === original)
    }

    @Test func forceAssignmentWinsOverRememberedPlacementWhenWorkspaceIsRecreated() {
        let external = RecoveryMonitor()
        reconcileMonitors([mainMonitorInfo, external])
        defer { reconcileMonitors([mainMonitorInfo]) }
        let workspace = Workspace.get(byName: "force-wake")
        #expect(external.bindWorkspace(workspace))
        Workspace.garbageCollectUnusedWorkspaces()
        #expect(workspace.parent == nil)
        config.workspaceToMonitorForceAssignment = [workspace.name: [.main]]

        let recreated = Workspace.get(byName: workspace.name)

        #expect(recreated !== workspace)
        #expect(recreated.workspaceMonitorInfo.physicalDisplayId == mainMonitorInfo.physicalDisplayId)
    }
}

private struct RecoveryMonitor: MonitorInfo {
    let physicalDisplayId = "wake-recovery-test-external"
    let monitorAppKitNsScreenScreensId = 2
    let name = "Wake Recovery External"
    let rect = Rect(topLeftX: 1920, topLeftY: 0, width: 2560, height: 1440)
    var visibleRect: Rect { rect }
    var width: CGFloat { rect.width }
    var height: CGFloat { rect.height }
    let isMain = false
}
