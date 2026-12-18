@testable import AppBundle
import Common
import Testing

@MainActor
@Suite(.serializedGlobally)
struct WakeNativeFocusSynchronizationTest {
    init() {
        setUpWorkspacesForTests()
        updateFocusCache(nil)
    }

    @Test func normalReleaseSynchronizesCurrentSelectionExactlyOnceWithoutRecordingSuccess() async throws {
        let fixture = WakeNativeFocusFixture()
        defer { resetClosedWindowsCache() }
        fixture.protectAndObserveFallback()
        try await synchronizeNativeFocusAfterWake()
        #expect(fixture.target.nativeFocusCount == 0)
        endFloatingWindowSleepRecovery(reason: .screenLocked, now: 101)
        updateFocusCache(fixture.fallback)
        try await synchronizeNativeFocusAfterWake()
        try await synchronizeNativeFocusAfterWake()
        #expect(fixture.target.nativeFocusCount == 1)
        #expect(globalFocus.windowOrNil === fixture.target)
        #expect(isLastObservedNativeFocus(fixture.fallback))
        updateFocusCache(fixture.fallback)
        #expect(globalFocus.windowOrNil === fixture.target)
        updateFocusCache(fixture.target)
        #expect(isLastObservedNativeFocus(fixture.target))
    }

    @Test func emptySelectionDoesNotRequestNativeFocus() async throws {
        let fixture = WakeNativeFocusFixture()
        defer { resetClosedWindowsCache() }
        fixture.protectAndObserveFallback()
        endFloatingWindowSleepRecovery(reason: .screenLocked, now: 101)
        let empty = Workspace.get(byName: "wake-sync-empty")
        #expect(empty.focusWorkspace())
        try await synchronizeNativeFocusAfterWake()
        #expect(fixture.target.nativeFocusCount == 0)
        #expect(fixture.fallback.nativeFocusCount == 0)
        #expect(globalFocus.workspace === empty)
        #expect(globalFocus.windowOrNil == nil)
    }

    @Test func latestExplicitSelectionIsUsedInsteadOfPreSleepSelection() async throws {
        let fixture = WakeNativeFocusFixture()
        defer { resetClosedWindowsCache() }
        fixture.protectAndObserveFallback()
        endFloatingWindowSleepRecovery(reason: .screenLocked, now: 101)
        let newest = WakeNativeFocusWindow(id: 203, workspace: globalFocus.workspace)
        let revisionBefore = explicitWakeFocusSelectionRevision
        #expect(newest.focusWindow())
        synchronizeNativeFocusAfterSession(focusBefore: fixture.target, explicitSelectionRevisionBefore: revisionBefore)
        try await synchronizeNativeFocusAfterWake()
        #expect(newest.nativeFocusCount == 1)
        #expect(fixture.target.nativeFocusCount == 0)
        #expect(isLastObservedNativeFocus(fixture.fallback))
    }

    @Test(arguments: [false, true])
    func laterNativeOrWindowlessAppSelectionCancelsCorrection(_ windowless: Bool) async throws {
        let fixture = WakeNativeFocusFixture()
        defer { resetClosedWindowsCache() }
        fixture.protectAndObserveFallback()
        endFloatingWindowSleepRecovery(reason: .screenLocked, now: 101)
        let newest = WakeNativeFocusWindow(id: 203, workspace: fixture.fallback.nodeWorkspace!)
        updateFocusCache(windowless ? nil : newest, appPid: windowless ? 1001 : nil)
        try await synchronizeNativeFocusAfterWake()
        #expect(fixture.target.nativeFocusCount == 0)
        if windowless {
            updateFocusCache(fixture.fallback)
            #expect(globalFocus.windowOrNil === fixture.fallback)
        } else {
            #expect(globalFocus.windowOrNil === newest)
        }
    }

    @Test(arguments: ["hidden", "minimized", "model-minimized", "dead", "invisible", "moved", "unbound", "layout", "selection", "native", "new-suspension"])
    func ineligibleOrChangedTargetDuringNativeCheckIsNotRestored(_ change: String) async throws {
        let fixture = WakeNativeFocusFixture()
        defer { resetClosedWindowsCache() }
        fixture.protectAndObserveFallback()
        endFloatingWindowSleepRecovery(reason: .screenLocked, now: 101)
        let target = fixture.target
        target.beforeMinimizedCheck = {
            switch change {
                case "hidden": target.testApp.isHidden = true
                case "minimized": target.minimized = true
                case "model-minimized": target.bind(to: macosMinimizedWindowsContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
                case "dead": target.lifeStatus = .dead
                case "invisible": target.lifeStatus = .invisible
                case "moved": target.bind(to: fixture.fallback.nodeWorkspace!.rootTilingContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
                case "unbound": target.unbindFromParent()
                case "layout": target.layoutReason = .macos(prevParentKind: .floatingWindowsContainer)
                case "selection": #expect(fixture.fallback.focusWindow())
                case "native": updateFocusCache(nil, appPid: 1001)
                case "new-suspension": beginFloatingWindowSleepRecovery([], reason: .screenLocked)
                default: Issue.record("Unexpected change \(change)")
            }
        }
        try await synchronizeNativeFocusAfterWake()
        #expect(target.nativeFocusCount == 0)
        try await synchronizeNativeFocusAfterWake()
        #expect(target.nativeFocusCount == 0)
    }

    @Test(arguments: ["hidden", "minimized", "dead", "invisible", "layout"])
    func alreadyIneligibleTargetIsNotRestored(_ change: String) async throws {
        let fixture = WakeNativeFocusFixture()
        defer { resetClosedWindowsCache() }
        fixture.protectAndObserveFallback()
        endFloatingWindowSleepRecovery(reason: .screenLocked, now: 101)
        switch change {
            case "hidden": fixture.target.testApp.isHidden = true
            case "minimized": fixture.target.minimized = true
            case "dead": fixture.target.lifeStatus = .dead
            case "invisible": fixture.target.lifeStatus = .invisible
            case "layout": fixture.target.layoutReason = .macos(prevParentKind: .floatingWindowsContainer)
            default: Issue.record("Unexpected change \(change)")
        }
        try await synchronizeNativeFocusAfterWake()
        #expect(fixture.target.nativeFocusCount == 0)
    }

    @Test func failOpenDoesNotQueueStaleCorrectionOrClearMembershipReasons() async throws {
        let fixture = WakeNativeFocusFixture()
        defer { resetClosedWindowsCache() }
        fixture.protectAndObserveFallback()
        updateFocusCache(fixture.fallback, now: 102)
        #expect(isWindowRecoverySuspended)
        #expect(!wakeFocusRecovery.isProtecting)
        #expect(globalFocus.windowOrNil === fixture.fallback)
        endFloatingWindowSleepRecovery(reason: .screenLocked, now: 101)
        try await synchronizeNativeFocusAfterWake()
        #expect(fixture.target.nativeFocusCount == 0)
        #expect(fixture.fallback.nativeFocusCount == 0)
    }

    @Test(arguments: [false, true])
    func hiddenFallbackAtExpiryDefersRebaseUntilItsAppIsVisible(_ normalizedFloating: Bool) {
        let fixture = WakeNativeFocusFixture()
        defer { resetClosedWindowsCache() }
        config.crossWorkspaceFloatingWindows = true
        let selectedWorkspace = fixture.target.nodeWorkspace!
        let fallbackWorkspace = fixture.fallback.nodeWorkspace!
        #expect(fixture.target.app.pid != fixture.fallback.app.pid)
        fixture.protectAndObserveFallback()
        fixture.fallback.testApp.isHidden = true
        if normalizedFloating {
            fixture.fallback.layoutReason = .macos(prevParentKind: .floatingWindowsContainer)
            fixture.fallback.bind(to: fallbackWorkspace.macOsNativeHiddenAppsWindowsContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        }
        let fallbackParent = fixture.fallback.parent

        // A is cached, but B (in a different, visible app) is the raw selection.
        #expect(isSelectedFocusWindow(fixture.target, on: selectedWorkspace))
        for now: Double in [102, 103] {
            updateFocusCache(fixture.fallback, now: now)
            #expect(!wakeFocusRecovery.isProtecting)
            #expect(wakeFocusRecovery.needsNativeRebase)
            #expect(globalFocus.windowOrNil === fixture.target)
            #expect(globalFocus.workspace === selectedWorkspace)
            #expect(fixture.fallback.parent === fallbackParent)
            #expect(fixture.fallback.testApp.isHidden)
            #expect(!fixture.target.testApp.isHidden)
            if normalizedFloating {
                #expect(fixture.fallback.layoutReason == .macos(prevParentKind: .floatingWindowsContainer))
            }
        }

        // The same cached identity becomes authoritative only after a real unhide.
        fixture.fallback.testApp.isHidden = false
        updateFocusCache(fixture.fallback, now: 104)
        #expect(!wakeFocusRecovery.needsNativeRebase)
        #expect(globalFocus.windowOrNil === fixture.fallback)
        #expect(globalFocus.workspace === (normalizedFloating ? selectedWorkspace : fallbackWorkspace))
        if normalizedFloating {
            #expect(fixture.fallback.parent === selectedWorkspace.floatingWindowsContainer)
            #expect(fixture.fallback.layoutReason == .standard)
        }
    }

    @Test func hiddenProtectedReportsNeitherStartGraceNorReplaceVisibleCachedIdentity() {
        let fixture = WakeNativeFocusFixture()
        defer { resetClosedWindowsCache() }
        updateFocusCache(fixture.target)
        #expect(fixture.target.app.pid != fixture.fallback.app.pid)
        beginFloatingWindowSleepRecovery([fixture.target, fixture.fallback], reason: .screenLocked)
        fixture.fallback.testApp.isHidden = true
        for now: Double in [100, 10000] {
            updateFocusCache(fixture.fallback, now: now)
            #expect(wakeFocusRecovery.isProtecting)
            #expect(isLastObservedNativeFocus(fixture.target))
            #expect(globalFocus.windowOrNil === fixture.target)
        }

        fixture.fallback.testApp.isHidden = false
        updateFocusCache(fixture.fallback, now: 20000)
        #expect(wakeFocusRecovery.isProtecting)
        #expect(isLastObservedNativeFocus(fixture.fallback))
        updateFocusCache(fixture.fallback, now: 20001.9)
        #expect(wakeFocusRecovery.isProtecting)
        updateFocusCache(fixture.fallback, now: 20002)
        #expect(!wakeFocusRecovery.isProtecting)
        #expect(globalFocus.windowOrNil === fixture.fallback)
    }

    @Test(arguments: ["selection", "moved", "minimized", "hidden", "dead", "workspace-hidden", "native", "new-suspension"])
    func changedTargetCancelsAlreadyQueuedNativeWork(_ change: String) async throws {
        let fixture = WakeNativeFocusFixture()
        defer { resetClosedWindowsCache() }
        fixture.protectAndObserveFallback()
        endFloatingWindowSleepRecovery(reason: .screenLocked, now: 101)
        let target = fixture.target
        target.queueNativeFocus = true
        try await synchronizeNativeFocusAfterWake()
        #expect(target.nativeFocusWasQueued)
        #expect(target.nativeFocusCount == 0)
        switch change {
            case "selection": #expect(fixture.fallback.focusWindow())
            case "moved": target.bind(to: fixture.fallback.nodeWorkspace!.rootTilingContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
            case "minimized": target.minimized = true
            case "hidden": target.testApp.isHidden = true
            case "dead": target.lifeStatus = .dead
            case "workspace-hidden": #expect(mainMonitorInfo.setVisibleWorkspace(fixture.fallback.nodeWorkspace!))
            case "native": updateFocusCache(nil, appPid: 1001)
            case "new-suspension": beginFloatingWindowSleepRecovery([], reason: .screenLocked)
            default: Issue.record("Unexpected change \(change)")
        }
        target.flushNativeFocus()
        #expect(target.nativeFocusCount == 0)
        try await synchronizeNativeFocusAfterWake()
        #expect(target.nativeFocusCount == 0)
    }

    @Test(arguments: [false, true], [false, true])
    func deliberateSelectionActivatesNativelyEvenWhenLogicallyUnchanged(_ sameSelection: Bool, _ workspaceSelection: Bool) async throws {
        let fixture = WakeNativeFocusFixture()
        defer { resetClosedWindowsCache() }
        fixture.protectAndObserveFallback()
        let target = sameSelection ? fixture.target : WakeNativeFocusWindow(id: 203, workspace: globalFocus.workspace)
        let revisionBefore = explicitWakeFocusSelectionRevision
        target.markAsMostRecentChild()
        if workspaceSelection {
            #expect(target.nodeWorkspace!.focusWorkspace())
        } else {
            #expect(target.focusWindow())
        }
        #expect(!wakeFocusRecovery.isProtecting)
        #expect(isWindowRecoverySuspended)
        synchronizeNativeFocusAfterSession(focusBefore: fixture.target, explicitSelectionRevisionBefore: revisionBefore)
        try await synchronizeNativeFocusAfterWake()
        #expect(target.nativeFocusCount == 1)
        #expect(isLastObservedNativeFocus(fixture.fallback))
        updateFocusCache(fixture.fallback, now: 102)
        #expect(globalFocus.windowOrNil === target)
        synchronizeNativeFocusAfterSession(focusBefore: target, explicitSelectionRevisionBefore: explicitWakeFocusSelectionRevision)
        #expect(target.nativeFocusCount == 1)
    }

    @Test(arguments: [false, true])
    func currentResolvedSelectionIsSynchronizedWhenStoredIdentityDiffers(_ storedEmpty: Bool) async throws {
        let fixture = WakeNativeFocusFixture()
        defer { resetClosedWindowsCache() }
        let workspace = globalFocus.workspace
        if storedEmpty { #expect(setFocus(to: LiveFocus(windowOrNil: nil, workspace: workspace))) }
        fixture.target.unbindFromParent()
        let replacement = WakeNativeFocusWindow(id: 203, workspace: workspace)
        fixture.protectAndObserveFallback(expectedSelection: replacement)
        endFloatingWindowSleepRecovery(reason: .screenLocked, now: 101)
        #expect(globalFocus.windowOrNil === replacement)
        #expect(!isSelectedFocusWindow(replacement, on: workspace))
        try await synchronizeNativeFocusAfterWake()
        #expect(replacement.nativeFocusCount == 1)
        #expect(fixture.target.nativeFocusCount == 0)
        #expect(isLastObservedNativeFocus(fixture.fallback))
    }

    @Test(arguments: [false, true], [false, true])
    func popupOrForeignOwnerTimeoutCancelsPendingAndQueuedRecovery(_ popupReport: Bool, _ alreadyQueued: Bool) async throws {
        let fixture = WakeNativeFocusFixture()
        defer { resetClosedWindowsCache() }
        fixture.protectAndObserveFallback()
        endFloatingWindowSleepRecovery(reason: .screenLocked, now: 101)
        fixture.target.queueNativeFocus = true
        if alreadyQueued {
            try await synchronizeNativeFocusAfterWake()
            #expect(fixture.target.nativeFocusWasQueued)
        }
        if popupReport {
            let popup = TestWindow.new(id: 204, parent: macosPopupWindowsContainer)
            updateFocusCache(popup)
            #expect(isLastObservedNativeFocus(fixture.fallback))
        } else {
            updateFocusCache(nil, appPid: 1001, timedOut: true)
        }
        try await synchronizeNativeFocusAfterWake()
        fixture.target.flushNativeFocus()
        #expect(fixture.target.nativeFocusCount == 0)
        #expect(!wakeFocusRecovery.needsSynchronization)
        #expect(globalFocus.windowOrNil === fixture.target)
    }

    @Test func sameOwnerTimeoutDoesNotCancelNormalRecovery() async throws {
        let fixture = WakeNativeFocusFixture()
        defer { resetClosedWindowsCache() }
        fixture.protectAndObserveFallback()
        endFloatingWindowSleepRecovery(reason: .screenLocked, now: 101)
        updateFocusCache(nil, appPid: fixture.fallback.app.pid, timedOut: true)
        try await synchronizeNativeFocusAfterWake()
        #expect(fixture.target.nativeFocusCount == 1)
    }

    @Test(arguments: ["eligibility", "set-main", "first-raise", "activate"], [false, true])
    func backendCancellationAfterBlockingStepStopsRemainingNativeActions(_ blockedStep: String, _ cancelRecoveryJob: Bool) throws {
        let job = RunLoopJob(.cancellable)
        let recoveryJob = RunLoopJob(.cancellable)
        let canceledJob = cancelRecoveryJob ? recoveryJob : job
        var actions: [String] = []
        var raiseCount = 0
        do {
            try performNonRestoringNativeFocus(
                job: job,
                recoveryJob: recoveryJob,
                isEligible: {
                    if blockedStep == "eligibility" { canceledJob.cancel() }
                    return true
                },
                setMain: {
                    actions.append("set-main")
                    if blockedStep == "set-main" { canceledJob.cancel() }
                },
                raise: {
                    raiseCount += 1
                    actions.append(raiseCount == 1 ? "first-raise" : "final-raise")
                    if blockedStep == "first-raise" { canceledJob.cancel() }
                },
                activate: {
                    actions.append("activate")
                    if blockedStep == "activate" { canceledJob.cancel() }
                },
            )
            Issue.record("Expected cancellation after \(blockedStep)")
        } catch is CancellationError {
            // Expected: queued work must stop at the first boundary after cancellation.
        }
        switch blockedStep {
            case "eligibility": #expect(actions.isEmpty)
            case "set-main": #expect(actions == ["set-main"])
            case "first-raise": #expect(actions == ["set-main", "first-raise"])
            case "activate": #expect(actions == ["set-main", "first-raise", "activate"])
            default: Issue.record("Unexpected step \(blockedStep)")
        }
    }

    @Test(arguments: [false, true])
    func backendFreshEligibilityGuardsActivationAndFinalRaise(_ becomesIneligible: Bool) throws {
        let job = RunLoopJob(.cancellable)
        let recoveryJob = RunLoopJob(.cancellable)
        var eligible = true
        var actions: [String] = []
        try performNonRestoringNativeFocus(
            job: job,
            recoveryJob: recoveryJob,
            isEligible: { eligible },
            setMain: { actions.append("set-main") },
            raise: {
                actions.append("raise")
                if becomesIneligible { eligible = false }
            },
            activate: { actions.append("activate") },
        )
        #expect(actions == (becomesIneligible ? ["set-main", "raise"] : ["set-main", "raise", "activate", "raise"]))
    }

    @Test func matchingObservationNeedsNoCorrection() async throws {
        let fixture = WakeNativeFocusFixture()
        defer { resetClosedWindowsCache() }
        fixture.protectAndObserveFallback()
        updateFocusCache(fixture.target, now: 101)
        endFloatingWindowSleepRecovery(reason: .screenLocked, now: 101)
        try await synchronizeNativeFocusAfterWake()
        #expect(fixture.target.nativeFocusCount == 0)
    }
}

@MainActor
private struct WakeNativeFocusFixture {
    let target: WakeNativeFocusWindow
    let fallback: WakeNativeFocusWindow

    init() {
        let previous = Workspace.get(byName: "wake-sync-A")
        let selected = Workspace.get(byName: "wake-sync-B")
        fallback = WakeNativeFocusWindow(id: 201, workspace: previous)
        target = WakeNativeFocusWindow(id: 202, workspace: selected, appPid: 2002)
        updateFocusCache(fallback)
        #expect(target.focusWindow())
    }

    func protectAndObserveFallback(expectedSelection: Window? = nil) {
        beginFloatingWindowSleepRecovery([target, fallback], reason: .screenLocked)
        updateFocusCache(fallback, now: 100)
        #expect(globalFocus.windowOrNil === (expectedSelection ?? target))
        #expect(isLastObservedNativeFocus(fallback))
    }
}

private final class WakeNativeFocusApp: AbstractApp {
    let pid: Int32
    let rawAppBundleId: String? = "wake-sync-app"
    let name: String? = "Wake Sync App"
    let execPath: String? = nil
    let bundlePath: String? = nil
    var isHidden = false

    init(pid: Int32) { self.pid = pid }

    @MainActor func getFocusedWindow(_ cm: CancellationMode) async throws -> Window? { nil }
}

private final class WakeNativeFocusWindow: Window {
    let testApp: WakeNativeFocusApp
    var minimized = false
    var nativeFocusCount = 0
    var queueNativeFocus = false
    var nativeFocusWasQueued = false
    var beforeMinimizedCheck: (@MainActor () -> Void)?

    @MainActor init(id: OpaqueWindowId, workspace: Workspace, appPid: Int32 = 2001) {
        testApp = WakeNativeFocusApp(pid: appPid)
        super.init(id: id, testApp, lastFloatingSize: nil, parent: workspace.rootTilingContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
    }

    @MainActor override func nativeFocus() {
        if queueNativeFocus { nativeFocusWasQueued = true } else { nativeFocusCount += 1 }
    }

    @MainActor func flushNativeFocus() {
        guard nativeFocusWasQueued else { return }
        nativeFocusWasQueued = false
        // Model the backend's final job cancellation and fresh native-state checks.
        guard wakeFocusSynchronizationJob?.isCancelled == false, !minimized, !testApp.isHidden else { return }
        nativeFocusCount += 1
    }

    @MainActor override func isMacosMinimized(_ cm: CancellationMode) async throws -> Bool {
        await Task.yield() // Simulate a queued AX query while selection/state changes.
        beforeMinimizedCheck?()
        return minimized
    }
}
