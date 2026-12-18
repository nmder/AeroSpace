@testable import AppBundle
import Common
import CoreFoundation
import Testing

@MainActor
@Suite(.serializedGlobally)
struct WakeVisibleWorkspaceRecoveryTest {
    init() {
        setUpWorkspacesForTests()
        updateFocusCache(nil)
    }

    @Test func collectedBuiltinVisibleWorkspaceReturnsBeforeItsWindowWithoutSelectingWorkspace1() throws {
        let fixture = WakeVisibleWorkspaceRecoveryFixture()
        defer { fixture.cleanUp() }
        fixture.omitBuiltinAndDisappearWindow(collectWorkspace: true)

        let visibleBeforeWindowReturns = fixture.reconnectBeforeWindowReturns()
        // No workspace command, Cmd-Tab, or changed native focus report occurs here.
        // Reconcile must recreate the remembered name before visibility can allocate "1".
        #expect(visibleBeforeWindowReturns.name == fixture.builtinWorkspace.name)
        #expect(visibleBeforeWindowReturns.isEffectivelyEmpty)
        let returned = try fixture.returnBuiltinWindow()
        let recovered = try #require(returned.nodeWorkspace)

        #expect(recovered.name == fixture.builtinWorkspace.name)
        #expect(recovered !== fixture.builtinWorkspace)
        #expect(recovered.workspaceMonitorInfo.physicalDisplayId == mainMonitorInfo.physicalDisplayId)
        #expect(mainMonitorInfo.visibleWorkspace === recovered)
        fixture.expectExternalStillAuthoritative()
    }

    @Test func retainedBuiltinVisibleWorkspaceReturnsBeforeItsWindowWithoutFallback() throws {
        let fixture = WakeVisibleWorkspaceRecoveryFixture()
        defer { fixture.cleanUp() }
        fixture.omitBuiltinAndDisappearWindow(collectWorkspace: false)

        let visibleBeforeWindowReturns = fixture.reconnectBeforeWindowReturns()
        #expect(visibleBeforeWindowReturns === fixture.builtinWorkspace)
        let returned = try fixture.returnBuiltinWindow()

        #expect(returned.nodeWorkspace === fixture.builtinWorkspace)
        #expect(mainMonitorInfo.visibleWorkspace === fixture.builtinWorkspace)
        #expect(!Workspace.all.contains { $0.name == "1" })
        fixture.expectExternalStillAuthoritative()
    }

    @Test func explicitWorkspaceChoiceAfterReconnectSurvivesDelayedWindowReturn() throws {
        let fixture = WakeVisibleWorkspaceRecoveryFixture()
        defer { fixture.cleanUp() }
        fixture.omitBuiltinAndDisappearWindow(collectWorkspace: true)
        _ = fixture.reconnectBeforeWindowReturns()
        let chosen = Workspace.get(byName: "wake-visible-user-choice")
        #expect(chosen.focusWorkspace())

        let returned = try fixture.returnBuiltinWindow()

        #expect(returned.nodeWorkspace?.name == fixture.builtinWorkspace.name)
        #expect(returned.nodeWorkspace?.workspaceMonitorInfo.physicalDisplayId == mainMonitorInfo.physicalDisplayId)
        #expect(mainMonitorInfo.visibleWorkspace === chosen)
        #expect(globalFocus.workspace === chosen)
        #expect(globalFocus.windowOrNil == nil)
        #expect(fixture.external.visibleWorkspace === fixture.externalWorkspace)
    }

    @Test func explicitMonitorMoveAfterReconnectOverridesOldWindowPlacement() throws {
        let fixture = WakeVisibleWorkspaceRecoveryFixture()
        defer { fixture.cleanUp() }
        fixture.omitBuiltinAndDisappearWindow(collectWorkspace: true)
        _ = fixture.reconnectBeforeWindowReturns()
        let recreated = Workspace.get(byName: fixture.builtinWorkspace.name)
        #expect(fixture.external.bindWorkspace(recreated))
        recordExplicitWorkspaceMonitorMove(recreated)
        let builtinVisibleAfterMove = mainMonitorInfo.visibleWorkspace

        let returned = try fixture.returnBuiltinWindow()
        reconcileMonitors([mainMonitorInfo, fixture.external])

        #expect(returned.nodeWorkspace === recreated)
        #expect(recreated.workspaceMonitorInfo.physicalDisplayId == fixture.external.physicalDisplayId)
        #expect(mainMonitorInfo.visibleWorkspace === builtinVisibleAfterMove)
        fixture.expectExternalStillAuthoritative()
    }

    @Test func forceAssignmentAfterReconnectOverridesRememberedManualPlacement() throws {
        let fixture = WakeVisibleWorkspaceRecoveryFixture()
        defer { fixture.cleanUp() }
        fixture.omitBuiltinAndDisappearWindow(collectWorkspace: true)
        let visibleAfterReconnect = fixture.reconnectBeforeWindowReturns()
        let recreated = Workspace.get(byName: fixture.builtinWorkspace.name)
        #expect(fixture.external.bindWorkspace(recreated))
        recordExplicitWorkspaceMonitorMove(recreated)
        #expect(recreated.workspaceMonitorInfo.physicalDisplayId == fixture.external.physicalDisplayId)
        config.workspaceToMonitorForceAssignment = [recreated.name: [.main]]
        Workspace.forceAssignWorkspaces()

        let returned = try fixture.returnBuiltinWindow()

        #expect(returned.nodeWorkspace === recreated)
        #expect(recreated.forceAssignedMonitorInfo?.physicalDisplayId == mainMonitorInfo.physicalDisplayId)
        #expect(recreated.workspaceMonitorInfo.physicalDisplayId == mainMonitorInfo.physicalDisplayId)
        #expect(mainMonitorInfo.visibleWorkspace === visibleAfterReconnect)
        fixture.expectExternalStillAuthoritative()
    }
}

@MainActor
private struct WakeVisibleWorkspaceRecoveryFixture {
    let external = WakeVisibleWorkspaceRecoveryMonitor()
    let builtinWorkspace: Workspace
    let externalWorkspace: Workspace
    let builtinWindow: TestWindow
    let externalWindow: TestWindow

    init() {
        reconcileMonitors([mainMonitorInfo, external])
        builtinWorkspace = Workspace.get(byName: "wake-visible-B")
        externalWorkspace = Workspace.get(byName: "wake-visible-external")
        #expect(mainMonitorInfo.setVisibleWorkspace(builtinWorkspace))
        #expect(external.setVisibleWorkspace(externalWorkspace))
        recordExplicitWorkspaceMonitorMove(builtinWorkspace)
        recordExplicitWorkspaceMonitorMove(externalWorkspace)
        builtinWindow = TestWindow.new(id: 1, parent: builtinWorkspace.rootTilingContainer)
        externalWindow = TestWindow.new(id: 2, parent: externalWorkspace.rootTilingContainer)
        // B is occupied and visible on the built-in; focus legitimately belongs to the external.
        updateFocusCache(externalWindow)
        Workspace.garbageCollectUnusedWorkspaces()
        #expect(mainMonitorInfo.isBuiltIn)
        #expect(mainMonitorInfo.visibleWorkspace === builtinWorkspace)
        #expect(!builtinWorkspace.isEffectivelyEmpty)
        #expect(!Workspace.all.contains { $0.name == "1" })
        expectExternalStillAuthoritative()
    }

    func omitBuiltinAndDisappearWindow(collectWorkspace: Bool) {
        for reason: WindowRecoverySuspensionReason in [.systemSleep, .displaySleep, .sessionInactive, .screenLocked] {
            beginFloatingWindowSleepRecovery([builtinWindow, externalWindow], reason: reason)
        }
        #expect(isWindowRecoverySuspended)
        cacheWindowsBeforeDisappearance([builtinWindow])
        builtinWindow.unbindFromParent()
        TestApp.shared.windows.removeAll { $0 === builtinWindow }
        // Neither physical display is unplugged. Only this transient enumeration omits the built-in.
        reconcileMonitors([external])
        #expect(Monitor.all.map { $0.info.physicalDisplayId } == [external.physicalDisplayId])
        #expect(isWorkspaceAwaitingDisplay(builtinWorkspace))
        #expect(builtinWorkspace.isEffectivelyEmpty)
        #expect(!builtinWorkspace.isVisible)
        #expect(globalFocus.workspace !== builtinWorkspace)
        expectExternalStillAuthoritative()

        if collectWorkspace {
            Workspace.garbageCollectUnusedWorkspaces()
            #expect(builtinWorkspace.parent == nil)
            #expect(!Workspace.all.contains { $0.name == builtinWorkspace.name })
        } else {
            #expect(Workspace.all.contains { $0 === builtinWorkspace })
        }
        #expect(isWindowInClosedWindowsCache(builtinWindow.windowId))
        #expect(!Workspace.all.contains { $0.name == "1" })
    }

    func reconnectBeforeWindowReturns() -> Workspace {
        for reason: WindowRecoverySuspensionReason in [.displaySleep, .systemSleep, .sessionInactive] {
            endFloatingWindowSleepRecovery(reason: reason)
        }
        #expect(isWindowRecoverySuspended) // Display wake is not screen unlock.
        reconcileMonitors([mainMonitorInfo, external])
        #expect(Set(Monitor.all.map { $0.info.physicalDisplayId }) == [mainMonitorInfo.physicalDisplayId, external.physicalDisplayId])
        #expect(builtinWindow.nodeWorkspace == nil)
        #expect(!TestApp.shared.windows.contains { $0.windowId == builtinWindow.windowId })
        #expect(!Workspace.all.contains { $0.name == "1" })
        // This is the first visibility read after reconnect, just as layout needs a visible workspace.
        let visible = mainMonitorInfo.visibleWorkspace
        if visible.name == "1" {
            #expect(visible.isEffectivelyEmpty)
            #expect(globalFocus.workspace !== visible)
        }
        endFloatingWindowSleepRecovery(reason: .screenLocked)
        #expect(!isWindowRecoverySuspended)
        updateFocusCache(externalWindow) // Same AX report, not a user focus change.
        expectExternalStillAuthoritative()
        return visible
    }

    func returnBuiltinWindow() throws -> TestWindow {
        let returned = TestWindow.new(id: builtinWindow.windowId, parent: externalWorkspace.rootTilingContainer)
        try #require(restoreClosedWindowIfNeeded(returned))
        #expect(!isWindowInClosedWindowsCache(returned.windowId))
        return returned
    }

    func expectExternalStillAuthoritative() {
        #expect(external.visibleWorkspace === externalWorkspace)
        #expect(externalWorkspace.workspaceMonitorInfo.physicalDisplayId == external.physicalDisplayId)
        #expect(externalWindow.nodeWorkspace === externalWorkspace)
        #expect(globalFocus.workspace === externalWorkspace)
        #expect(globalFocus.windowOrNil === externalWindow)
    }

    func cleanUp() {
        resetClosedWindowsCache()
        reconcileMonitors([mainMonitorInfo])
        updateFocusCache(nil)
    }
}

private struct WakeVisibleWorkspaceRecoveryMonitor: MonitorInfo {
    let physicalDisplayId = "wake-visible-recovery-external"
    let monitorAppKitNsScreenScreensId = 2
    let name = "Wake Visible Workspace Recovery External"
    let rect = Rect(topLeftX: 1920, topLeftY: 0, width: 2560, height: 1440)
    var visibleRect: Rect { rect }
    var width: CGFloat { rect.width }
    var height: CGFloat { rect.height }
    let isMain = false
    let isBuiltIn = false
}
