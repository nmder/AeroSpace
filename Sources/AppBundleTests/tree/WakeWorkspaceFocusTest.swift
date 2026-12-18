@testable import AppBundle
import Common
import CoreFoundation
import Testing

@MainActor
@Suite(.serializedGlobally)
struct WakeWorkspaceFocusTest {
    init() {
        setUpWorkspacesForTests()
        updateFocusCache(nil)
    }

    @Test(arguments: [true, false], [true, false])
    func emptyBuiltinSelectionSurvivesLockPhaseMissingNativeReport(_ timedOut: Bool, _ differentApp: Bool) {
        let fixture = WakeWorkspaceFocusFixture(occupiedSelection: false)
        defer { fixture.cleanUp() }
        updateFocusCache(fixture.previousWindow)
        #expect(fixture.selected.focusWorkspace())
        #expect(globalFocus.windowOrNil == nil)
        // An unchanged native A report normally preserves intentionally empty B.
        updateFocusCache(fixture.previousWindow)
        #expect(mainMonitorInfo.visibleWorkspace === fixture.selected)

        fixture.beginSuspension()
        updateFocusCache(nil, appPid: differentApp ? 1001 : fixture.previousWindow.app.pid, timedOut: timedOut)
        #expect(mainMonitorInfo.visibleWorkspace === fixture.selected)
        #expect(globalFocus.workspace === fixture.selected)
        fixture.endAllButScreenLock()
        #expect(isWindowRecoverySuspended)
        endFloatingWindowSleepRecovery(reason: .screenLocked)
        #expect(!isWindowRecoverySuspended)
        // No monitor disconnected and no new native window was selected: this is A again.
        reconcileMonitors([mainMonitorInfo, fixture.external])
        updateFocusCache(fixture.previousWindow)

        #expect(mainMonitorInfo.visibleWorkspace === fixture.selected)
        #expect(globalFocus.workspace === fixture.selected)
        #expect(globalFocus.windowOrNil == nil)
        fixture.expectUnchangedPlacements()
        fixture.expectLaterFocusChangesAreAccepted()
    }

    @Test(arguments: [true, false])
    func occupiedBuiltinSelectionSurvivesNativeFallbackWhileStillLocked(_ focusExternal: Bool) async throws {
        let fixture = WakeWorkspaceFocusFixture(occupiedSelection: true)
        defer { fixture.cleanUp() }
        updateFocusCache(fixture.previousWindow)
        #expect(fixture.selected.focusWorkspace())
        updateFocusCache(fixture.selectedWindow)
        if focusExternal { updateFocusCache(fixture.externalWindow) }
        let selectedGlobalFocus = globalFocus
        #expect(mainMonitorInfo.visibleWorkspace === fixture.selected)
        #expect(selectedGlobalFocus.workspace === (focusExternal ? fixture.externalWorkspace : fixture.selected))

        fixture.beginSuspension()
        fixture.endAllButScreenLock()
        #expect(isWindowRecoverySuspended)
        // A stale/fallback report arrives after display/system/session wake, before unlock.
        updateFocusCache(fixture.previousWindow)
        updateFocusCache(nil, appPid: 1001)
        updateFocusCache(nil, appPid: 1001, timedOut: true)
        #expect(isLastObservedNativeFocus(fixture.previousWindow))

        #expect(mainMonitorInfo.visibleWorkspace === fixture.selected)
        #expect(globalFocus == selectedGlobalFocus)
        #expect(fixture.external.visibleWorkspace === fixture.externalWorkspace)
        fixture.expectUnchangedPlacements()
        endFloatingWindowSleepRecovery(reason: .screenLocked)
        #expect(!isWindowRecoverySuspended)
        // A was already observed while locked. Repeating it after full unlock must
        // not select A, even when the current logical selection is external E.
        updateFocusCache(fixture.previousWindow)
        #expect(mainMonitorInfo.visibleWorkspace === fixture.selected)
        #expect(globalFocus == selectedGlobalFocus)
        try await synchronizeNativeFocusAfterWake()
        #expect(TestApp.shared.focusedWindow === selectedGlobalFocus.windowOrNil)
        #expect(isLastObservedNativeFocus(fixture.previousWindow)) // A request is not an observation.
        updateFocusCache(fixture.previousWindow)
        #expect(globalFocus == selectedGlobalFocus)
        #expect(mainMonitorInfo.visibleWorkspace === fixture.selected)
        fixture.expectLaterFocusChangesAreAccepted()
    }

    @Test func missedUnlockFailsOpenWithoutReleasingMembershipReasons() {
        let fixture = WakeWorkspaceFocusFixture(occupiedSelection: true)
        defer { fixture.cleanUp() }
        updateFocusCache(fixture.previousWindow)
        #expect(fixture.selected.focusWorkspace())
        beginFloatingWindowSleepRecovery([fixture.previousWindow], reason: .screenLocked)
        // Long password entry and foreign-PID AX failures must not spend the grace.
        updateFocusCache(nil, appPid: 1001, now: 100)
        updateFocusCache(nil, appPid: 1001, timedOut: true, now: 10000)
        #expect(isLastObservedNativeFocus(fixture.previousWindow))
        updateFocusCache(fixture.previousWindow, now: 20000)
        #expect(globalFocus.workspace === fixture.selected)
        // Duplicates and overlapping sources cannot extend the original deadline.
        beginFloatingWindowSleepRecovery([], reason: .screenLocked)
        beginFloatingWindowSleepRecovery([], reason: .displaySleep)
        endFloatingWindowSleepRecovery(reason: .displaySleep)
        endFloatingWindowSleepRecovery(reason: .displaySleep)
        updateFocusCache(fixture.previousWindow, now: 20001.9)
        #expect(globalFocus.workspace === fixture.selected)
        updateFocusCache(fixture.previousWindow, now: 20002)
        #expect(globalFocus.windowOrNil === fixture.previousWindow)
        #expect(isWindowRecoverySuspended)
        #expect(!wakeFocusRecovery.isProtecting)
        #expect(!wakeFocusRecovery.needsSynchronization)
        fixture.expectLaterFocusChangesAreAccepted()
        endFloatingWindowSleepRecovery(reason: .screenLocked)
        #expect(!wakeFocusRecovery.needsSynchronization)
    }

    @Test func preSleepNativeReportsDoNotSpendPartialResumeGrace() {
        let fixture = WakeWorkspaceFocusFixture(occupiedSelection: true)
        defer { fixture.cleanUp() }
        #expect(fixture.selected.focusWorkspace())
        fixture.beginSuspension()
        updateFocusCache(fixture.selectedWindow, now: 100)
        updateFocusCache(fixture.selectedWindow, now: 10000)
        #expect(wakeFocusRecovery.isProtecting)
        // Only display wake has arrived; system/session/lock remain suspended.
        endFloatingWindowSleepRecovery(reason: .displaySleep, now: 15000)
        #expect(isWindowRecoverySuspended)
        updateFocusCache(nil, appPid: 1001, now: 20000)
        updateFocusCache(nil, appPid: 1001, timedOut: true, now: 30000)
        updateFocusCache(fixture.previousWindow, now: 40000)
        #expect(wakeFocusRecovery.isProtecting)
        #expect(globalFocus.workspace === fixture.selected)
        fixture.endAllButScreenLock() // Later/duplicate resume edges cannot renew grace.
        updateFocusCache(fixture.previousWindow, now: 40001.9)
        #expect(globalFocus.workspace === fixture.selected)
        updateFocusCache(fixture.previousWindow, now: 40002)
        #expect(globalFocus.windowOrNil === fixture.previousWindow)
        #expect(isWindowRecoverySuspended)
    }

    @Test(arguments: [WindowRecoverySuspensionReason.systemSleep, .displaySleep])
    func laterPhysicalCycleRearmsDespiteStaleLockMembership(_ reason: WindowRecoverySuspensionReason) {
        let fixture = WakeWorkspaceFocusFixture(occupiedSelection: true)
        defer { fixture.cleanUp() }
        #expect(fixture.selected.focusWorkspace())
        beginFloatingWindowSleepRecovery([], reason: .screenLocked)
        updateFocusCache(fixture.previousWindow, now: 100)
        updateFocusCache(fixture.previousWindow, now: 102)
        #expect(!wakeFocusRecovery.isProtecting)
        #expect(isWindowRecoverySuspended)
        // Automatic selection is not deliberate input and must not end the next episode.
        #expect(fixture.selectedWindow!.focusWindow(preserveRecoveredFloatingMembership: true))
        beginFloatingWindowSleepRecovery([], reason: reason)
        beginFloatingWindowSleepRecovery([], reason: reason) // Duplicate suspend.
        updateFocusCache(fixture.selectedWindow, now: 200)
        updateFocusCache(fixture.selectedWindow, now: 10000)
        #expect(wakeFocusRecovery.isProtecting)
        endFloatingWindowSleepRecovery(reason: reason, now: 20000)
        updateFocusCache(nil, appPid: 1001, now: 30000)
        updateFocusCache(fixture.previousWindow, now: 40000)
        beginFloatingWindowSleepRecovery([], reason: .screenLocked) // Duplicate stale lock.
        endFloatingWindowSleepRecovery(reason: reason, now: 40001) // Duplicate wake.
        updateFocusCache(fixture.previousWindow, now: 40002)
        #expect(!wakeFocusRecovery.isProtecting)
        #expect(globalFocus.windowOrNil === fixture.previousWindow)
        #expect(isWindowRecoverySuspended)
    }

    @Test(arguments: ["end", "nil", "same-owner-timeout", "foreign-owner-timeout"])
    func failOpenRebasesNextUsableReportEvenWhenCachedIdentityIsUnchanged(_ expiry: String) {
        let fixture = WakeWorkspaceFocusFixture(occupiedSelection: true)
        defer { fixture.cleanUp() }
        #expect(fixture.selected.focusWorkspace())
        beginFloatingWindowSleepRecovery([], reason: .screenLocked)
        updateFocusCache(fixture.previousWindow, now: 100)
        switch expiry {
            case "end": endFloatingWindowSleepRecovery(reason: .screenLocked, now: 102)
            case "nil": updateFocusCache(nil, appPid: fixture.previousWindow.app.pid, now: 102)
            case "same-owner-timeout": updateFocusCache(nil, appPid: fixture.previousWindow.app.pid, timedOut: true, now: 102)
            case "foreign-owner-timeout": updateFocusCache(nil, appPid: 1001, timedOut: true, now: 102)
            default: Issue.record("Unexpected expiry \(expiry)")
        }
        updateFocusCache(nil, appPid: fixture.previousWindow.app.pid, timedOut: true, now: 103)
        #expect(!wakeFocusRecovery.isProtecting)
        #expect(!wakeFocusRecovery.needsSynchronization)
        updateFocusCache(fixture.previousWindow, now: 104)
        #expect(globalFocus.windowOrNil === fixture.previousWindow)
        #expect(mainMonitorInfo.visibleWorkspace === fixture.previous)
    }

    @Test(arguments: [false, true])
    func deliberateSameSelectionSupersedesFocusProtectionWithoutReleasingMembership(_ workspaceSelection: Bool) {
        let fixture = WakeWorkspaceFocusFixture(occupiedSelection: true)
        defer { fixture.cleanUp() }
        #expect(fixture.selected.focusWorkspace())
        beginFloatingWindowSleepRecovery([], reason: .screenLocked)
        updateFocusCache(fixture.previousWindow, now: 100)
        if workspaceSelection {
            #expect(fixture.selected.focusWorkspace())
        } else {
            #expect(fixture.selectedWindow!.focusWindow())
        }
        #expect(!wakeFocusRecovery.isProtecting)
        #expect(isWindowRecoverySuspended)
        updateFocusCache(fixture.previousWindow, now: 102)
        #expect(globalFocus.windowOrNil === fixture.selectedWindow)
    }

    @Test func automaticAndUnsuccessfulFocusDoNotSupersedeProtection() {
        let fixture = WakeWorkspaceFocusFixture(occupiedSelection: true)
        defer { fixture.cleanUp() }
        #expect(fixture.selected.focusWorkspace())
        beginFloatingWindowSleepRecovery([], reason: .screenLocked)
        updateFocusCache(fixture.previousWindow, now: 100)
        #expect(fixture.selectedWindow!.focusWindow(preserveRecoveredFloatingMembership: true))
        #expect(wakeFocusRecovery.isProtecting)
        let minimized = TestWindow.new(id: 4, parent: macosMinimizedWindowsContainer)
        #expect(!minimized.focusWindow())
        #expect(wakeFocusRecovery.isProtecting)
        #expect(isWindowRecoverySuspended)
    }

    @Test func protectedNativeReportDoesNotResumeFloatingMembership() {
        let fixture = WakeWorkspaceFocusFixture(occupiedSelection: true)
        defer { fixture.cleanUp() }
        config.crossWorkspaceFloatingWindows = true
        let window = fixture.previousWindow
        window.layoutReason = .macos(prevParentKind: .floatingWindowsContainer)
        window.bind(to: fixture.previous.macOsNativeHiddenAppsWindowsContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        #expect(fixture.selected.focusWorkspace())
        beginFloatingWindowSleepRecovery([window])
        updateFocusCache(window, now: 100)
        #expect(window.nodeWorkspace === fixture.previous)
        #expect(window.layoutReason == .macos(prevParentKind: .floatingWindowsContainer))
        #expect(globalFocus.workspace === fixture.selected)
        #expect(isLastObservedNativeFocus(window))
    }
}

@MainActor
private struct WakeWorkspaceFocusFixture {
    let external = WakeWorkspaceFocusMonitor()
    let previous: Workspace
    let selected: Workspace
    let externalWorkspace: Workspace
    let previousWindow: TestWindow
    let selectedWindow: TestWindow?
    let externalWindow: TestWindow

    init(occupiedSelection: Bool) {
        reconcileMonitors([mainMonitorInfo, external])
        previous = Workspace.get(byName: "wake-focus-A")
        selected = Workspace.get(byName: "wake-focus-B")
        externalWorkspace = Workspace.get(byName: "wake-focus-external")
        #expect(mainMonitorInfo.bindWorkspace(previous))
        #expect(mainMonitorInfo.bindWorkspace(selected))
        #expect(external.setVisibleWorkspace(externalWorkspace))
        for workspace in [previous, selected, externalWorkspace] { recordExplicitWorkspaceMonitorMove(workspace) }
        previousWindow = TestWindow.new(id: 1, parent: previous.rootTilingContainer)
        selectedWindow = occupiedSelection ? TestWindow.new(id: 2, parent: selected.rootTilingContainer) : nil
        externalWindow = TestWindow.new(id: 3, parent: externalWorkspace.rootTilingContainer)
    }

    func beginSuspension() {
        let windows = [previousWindow, selectedWindow, externalWindow].compactMap { $0 }
        for reason: WindowRecoverySuspensionReason in [.systemSleep, .displaySleep, .sessionInactive, .screenLocked] {
            beginFloatingWindowSleepRecovery(windows, reason: reason)
        }
        #expect(isWindowRecoverySuspended)
    }

    func endAllButScreenLock() {
        for reason: WindowRecoverySuspensionReason in [.displaySleep, .systemSleep, .sessionInactive] {
            endFloatingWindowSleepRecovery(reason: reason)
            #expect(isWindowRecoverySuspended)
        }
    }

    func expectUnchangedPlacements() {
        #expect(previousWindow.nodeWorkspace === previous)
        #expect(previousWindow.parent === previous.rootTilingContainer)
        #expect(selectedWindow == nil || selectedWindow?.nodeWorkspace === selected)
        #expect(selectedWindow == nil || selectedWindow?.parent === selected.rootTilingContainer)
        #expect(externalWindow.nodeWorkspace === externalWorkspace)
        #expect(externalWindow.parent === externalWorkspace.rootTilingContainer)
        #expect(previous.workspaceMonitorInfo.physicalDisplayId == mainMonitorInfo.physicalDisplayId)
        #expect(selected.workspaceMonitorInfo.physicalDisplayId == mainMonitorInfo.physicalDisplayId)
        #expect(externalWorkspace.workspaceMonitorInfo.physicalDisplayId == external.physicalDisplayId)
        #expect(external.visibleWorkspace === externalWorkspace)
        #expect(Set(Monitor.all.map { $0.info.physicalDisplayId }) == [mainMonitorInfo.physicalDisplayId, external.physicalDisplayId])
    }

    func expectLaterFocusChangesAreAccepted() {
        // Do not turn this regression into a permanent freeze of B or native app changes.
        #expect(selected.focusWorkspace())
        #expect(previousWindow.focusWindow())
        #expect(mainMonitorInfo.visibleWorkspace === previous)
        #expect(selected.focusWorkspace())
        updateFocusCache(externalWindow)
        #expect(globalFocus.windowOrNil === externalWindow)
        #expect(mainMonitorInfo.visibleWorkspace === selected)
        updateFocusCache(previousWindow)
        #expect(globalFocus.windowOrNil === previousWindow)
        #expect(mainMonitorInfo.visibleWorkspace === previous)
        #expect(selected.focusWorkspace())
        // Outside suspension a different windowless foreground app remains an app change.
        updateFocusCache(nil, appPid: 1001)
        updateFocusCache(previousWindow)
        #expect(globalFocus.windowOrNil === previousWindow)
        #expect(mainMonitorInfo.visibleWorkspace === previous)
        expectUnchangedPlacements()
    }

    func cleanUp() {
        resetClosedWindowsCache()
        reconcileMonitors([mainMonitorInfo])
        updateFocusCache(nil)
    }
}

private struct WakeWorkspaceFocusMonitor: MonitorInfo {
    let physicalDisplayId = "wake-workspace-focus-external"
    let monitorAppKitNsScreenScreensId = 2
    let name = "Wake Workspace Focus External"
    let rect = Rect(topLeftX: 1920, topLeftY: 0, width: 2560, height: 1440)
    var visibleRect: Rect { rect }
    var width: CGFloat { rect.width }
    var height: CGFloat { rect.height }
    let isMain = false
    let isBuiltIn = false
}
