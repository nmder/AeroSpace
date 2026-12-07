@testable import AppBundle
import Common
import CoreFoundation
import Testing

@MainActor
@Suite(.serializedGlobally)
struct WakeMonitorRecoveryTest {
    init() { setUpWorkspacesForTests() }

    @Test func alternatingKnownExternalDisplaysRecoversExternalPlacements() {
        let firstDisplay = RecoveryMonitor()
        let secondDisplay = RecoveryMonitor(physicalDisplayId: "wake-recovery-second-external", monitorAppKitNsScreenScreensId: 3,
                                           rect: Rect(topLeftX: 4480, topLeftY: 0, width: 2560, height: 1440))
        // Both displays have already been seen, so connect-time defaults must not replay.
        reconcileMonitors([mainMonitorInfo, secondDisplay])
        reconcileMonitors([mainMonitorInfo, firstDisplay])
        defer {
            reconcileMonitors([mainMonitorInfo])
            resetClosedWindowsCache()
        }
        let externalWorkspace = Workspace.get(byName: "alternate-external")
        let builtinWorkspace = Workspace.get(byName: "alternate-builtin")
        #expect(firstDisplay.bindWorkspace(externalWorkspace))
        recordExplicitWorkspaceMonitorMove(externalWorkspace)
        recordExplicitWorkspaceMonitorMove(builtinWorkspace)
        let window = TestWindow.new(id: 1, parent: externalWorkspace.rootTilingContainer)
        _ = TestWindow.new(id: 2, parent: builtinWorkspace.rootTilingContainer)

        for display in [secondDisplay, firstDisplay, secondDisplay] {
            reconcileMonitors([mainMonitorInfo])
            #expect(isWorkspaceAwaitingDisplay(externalWorkspace))
            reconcileMonitors([mainMonitorInfo, display])

            #expect(window.nodeWorkspace === externalWorkspace)
            #expect(externalWorkspace.workspaceMonitorInfo.physicalDisplayId == display.physicalDisplayId)
            #expect(builtinWorkspace.workspaceMonitorInfo.physicalDisplayId == mainMonitorInfo.physicalDisplayId)
            #expect(!isWorkspaceAwaitingDisplay(externalWorkspace))
        }
        // A temporary replacement must not overwrite the preferred physical display.
        reconcileMonitors([mainMonitorInfo, firstDisplay, secondDisplay])
        #expect(externalWorkspace.workspaceMonitorInfo.physicalDisplayId == firstDisplay.physicalDisplayId)
    }

    @Test func directSwapAtSameCoordinatesUsesReplacementPhysicalIdentity() {
        let preferred = RecoveryMonitor()
        let replacement = RecoveryMonitor(physicalDisplayId: "wake-recovery-same-position")
        reconcileMonitors([mainMonitorInfo, replacement])
        reconcileMonitors([mainMonitorInfo, preferred])
        defer {
            reconcileMonitors([mainMonitorInfo])
            resetClosedWindowsCache()
        }
        let workspace = Workspace.get(byName: "replacement-same-position")
        #expect(preferred.bindWorkspace(workspace))
        recordExplicitWorkspaceMonitorMove(workspace)
        _ = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)

        reconcileMonitors([mainMonitorInfo, replacement])

        #expect(workspace.workspaceMonitorInfo.physicalDisplayId == replacement.physicalDisplayId)
        #expect(!isWorkspaceAwaitingDisplay(workspace))
    }

    @Test func ambiguousReplacementWaitsUntilOnlyOneExternalRemains() {
        let preferred = RecoveryMonitor()
        let second = RecoveryMonitor(physicalDisplayId: "wake-recovery-ambiguous-second")
        let third = RecoveryMonitor(physicalDisplayId: "wake-recovery-ambiguous-third", monitorAppKitNsScreenScreensId: 3,
                                    rect: Rect(topLeftX: 4480, topLeftY: 0, width: 2560, height: 1440))
        reconcileMonitors([mainMonitorInfo, second, third])
        reconcileMonitors([mainMonitorInfo, preferred])
        defer {
            reconcileMonitors([mainMonitorInfo])
            resetClosedWindowsCache()
        }
        let workspace = Workspace.get(byName: "replacement-ambiguous")
        #expect(preferred.bindWorkspace(workspace))
        recordExplicitWorkspaceMonitorMove(workspace)
        _ = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        reconcileMonitors([mainMonitorInfo])
        reconcileMonitors([mainMonitorInfo, second, third])

        #expect(workspace.workspaceMonitorInfo.physicalDisplayId == mainMonitorInfo.physicalDisplayId)
        #expect(isWorkspaceAwaitingDisplay(workspace))
        reconcileMonitors([mainMonitorInfo, second])
        #expect(workspace.workspaceMonitorInfo.physicalDisplayId == second.physicalDisplayId)
        #expect(!isWorkspaceAwaitingDisplay(workspace))
    }

    @Test func replacementDisplayAlsoReceivesRecreatedWorkspace() async throws {
        let originalDisplay = RecoveryMonitor()
        let replacement = RecoveryMonitor(physicalDisplayId: "wake-recovery-recreated-replacement")
        reconcileMonitors([mainMonitorInfo, replacement])
        reconcileMonitors([mainMonitorInfo, originalDisplay])
        defer {
            reconcileMonitors([mainMonitorInfo])
            resetClosedWindowsCache()
        }
        let original = Workspace.get(byName: "replacement-recreated")
        #expect(originalDisplay.bindWorkspace(original))
        recordExplicitWorkspaceMonitorMove(original)
        let window = TestWindow.new(id: 1, parent: original.rootTilingContainer)
        cacheWindowsBeforeDisappearance([window])
        window.unbindFromParent()
        Workspace.garbageCollectUnusedWorkspaces()
        #expect(original.parent == nil)
        reconcileMonitors([mainMonitorInfo])
        reconcileMonitors([mainMonitorInfo, replacement])
        window.bind(to: globalFocus.workspace.rootTilingContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)

        #expect(try await restoreClosedWindowsCacheIfNeeded(newlyDetectedWindow: window))
        #expect(window.nodeWorkspace?.name == original.name)
        #expect(window.nodeWorkspace?.workspaceMonitorInfo.physicalDisplayId == replacement.physicalDisplayId)
    }

    @Test func explicitBuiltinMoveWhileWaitingForReplacementRemainsAuthoritative() {
        let originalDisplay = RecoveryMonitor()
        let replacement = RecoveryMonitor(physicalDisplayId: "wake-recovery-manual-replacement")
        reconcileMonitors([mainMonitorInfo, replacement])
        reconcileMonitors([mainMonitorInfo, originalDisplay])
        defer {
            reconcileMonitors([mainMonitorInfo])
            resetClosedWindowsCache()
        }
        let workspace = Workspace.get(byName: "replacement-explicit-builtin")
        #expect(originalDisplay.bindWorkspace(workspace))
        recordExplicitWorkspaceMonitorMove(workspace)
        _ = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        reconcileMonitors([mainMonitorInfo])
        #expect(mainMonitorInfo.bindWorkspace(workspace))
        recordExplicitWorkspaceMonitorMove(workspace)

        reconcileMonitors([mainMonitorInfo, replacement])
        #expect(workspace.workspaceMonitorInfo.physicalDisplayId == mainMonitorInfo.physicalDisplayId)
        reconcileMonitors([mainMonitorInfo, originalDisplay])
        #expect(workspace.workspaceMonitorInfo.physicalDisplayId == mainMonitorInfo.physicalDisplayId)
    }

    @Test func replacementDisplayAllowsIntentionalFloatingFollow() {
        config.crossWorkspaceFloatingWindows = true
        let originalDisplay = RecoveryMonitor()
        let replacement = RecoveryMonitor(physicalDisplayId: "wake-recovery-floating-replacement")
        reconcileMonitors([mainMonitorInfo, replacement])
        reconcileMonitors([mainMonitorInfo, originalDisplay])
        defer {
            reconcileMonitors([mainMonitorInfo])
            resetClosedWindowsCache()
        }
        let workspace = Workspace.get(byName: "replacement-floating")
        #expect(originalDisplay.bindWorkspace(workspace))
        recordExplicitWorkspaceMonitorMove(workspace)
        let window = TestWindow.new(id: 1, parent: workspace.floatingWindowsContainer)
        reconcileMonitors([mainMonitorInfo])
        reconcileMonitors([mainMonitorInfo, replacement])
        finishFloatingWindowRecovery(window.windowId)
        #expect(Workspace.get(byName: "replacement-deliberate-switch").focusWorkspace())

        #expect(shouldRelocateFloatingWindowAcrossWorkspaces(window, workspace: workspace,
                                                            awaitingDisplay: isWorkspaceAwaitingDisplay(workspace)))
    }

    @Test func replacementRestoresItsOwnLastVisibleWorkspace() {
        let preferred = RecoveryMonitor()
        let replacement = RecoveryMonitor(physicalDisplayId: "wake-recovery-visible-replacement")
        reconcileMonitors([mainMonitorInfo, replacement])
        reconcileMonitors([mainMonitorInfo, preferred])
        defer {
            reconcileMonitors([mainMonitorInfo])
            resetClosedWindowsCache()
        }
        let first = Workspace.get(byName: "replacement-visible-first")
        let second = Workspace.get(byName: "replacement-visible-second")
        for (index, workspace) in [first, second].enumerated() {
            #expect(preferred.bindWorkspace(workspace))
            recordExplicitWorkspaceMonitorMove(workspace)
            _ = TestWindow.new(id: OpaqueWindowId(UInt64(index + 1)), parent: workspace.rootTilingContainer)
        }
        reconcileMonitors([mainMonitorInfo])
        reconcileMonitors([mainMonitorInfo, replacement])
        #expect(replacement.setVisibleWorkspace(first))
        reconcileMonitors([mainMonitorInfo])
        reconcileMonitors([mainMonitorInfo, replacement])

        #expect(replacement.visibleWorkspace === first)
        #expect(first.workspaceMonitorInfo.physicalDisplayId == replacement.physicalDisplayId)
        #expect(second.workspaceMonitorInfo.physicalDisplayId == replacement.physicalDisplayId)
    }

    @Test func externalMainDisplayCanReplaceMissingExternal() {
        let preferred = RecoveryMonitor()
        let builtin = RecoveryMonitor(physicalDisplayId: mainMonitorInfo.physicalDisplayId,
                                      monitorAppKitNsScreenScreensId: 1, rect: mainMonitorInfo.rect, isBuiltIn: true)
        let replacement = RecoveryMonitor(physicalDisplayId: "wake-recovery-external-main", isMain: true)
        reconcileMonitors([builtin, replacement])
        reconcileMonitors([builtin, preferred])
        defer {
            reconcileMonitors([mainMonitorInfo])
            resetClosedWindowsCache()
        }
        let workspace = Workspace.get(byName: "replacement-external-main")
        #expect(preferred.bindWorkspace(workspace))
        recordExplicitWorkspaceMonitorMove(workspace)
        _ = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        reconcileMonitors([builtin])
        reconcileMonitors([builtin, replacement])

        #expect(workspace.workspaceMonitorInfo.physicalDisplayId == replacement.physicalDisplayId)
        #expect(workspace.workspaceMonitorInfo.isMain)
        #expect(!workspace.workspaceMonitorInfo.isBuiltIn)
    }

    @Test func forceAssignmentWinsOverReplacementDisplay() {
        let preferred = RecoveryMonitor()
        let replacement = RecoveryMonitor(physicalDisplayId: "wake-recovery-force-replacement")
        reconcileMonitors([mainMonitorInfo, replacement])
        reconcileMonitors([mainMonitorInfo, preferred])
        defer {
            reconcileMonitors([mainMonitorInfo])
            resetClosedWindowsCache()
        }
        let workspace = Workspace.get(byName: "replacement-force-builtin")
        #expect(preferred.bindWorkspace(workspace))
        recordExplicitWorkspaceMonitorMove(workspace)
        _ = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        config.workspaceToMonitorForceAssignment = [workspace.name: [.main]]
        reconcileMonitors([mainMonitorInfo])
        reconcileMonitors([mainMonitorInfo, replacement])

        #expect(workspace.workspaceMonitorInfo.physicalDisplayId == mainMonitorInfo.physicalDisplayId)
    }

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
    var physicalDisplayId = "wake-recovery-test-external"
    var monitorAppKitNsScreenScreensId = 2
    let name = "Wake Recovery External"
    var rect = Rect(topLeftX: 1920, topLeftY: 0, width: 2560, height: 1440)
    var visibleRect: Rect { rect }
    var width: CGFloat { rect.width }
    var height: CGFloat { rect.height }
    var isMain = false
    var isBuiltIn = false
}
