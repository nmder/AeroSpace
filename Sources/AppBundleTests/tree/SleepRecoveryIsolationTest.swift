@testable import AppBundle
import AppKit
import Common
import Testing

@MainActor
@Suite(.serializedGlobally)
struct SleepRecoveryIsolationTest {
    init() {
        setUpWorkspacesForTests()
        resetClosedWindowsCache()
    }

    @Test func returningWindowDoesNotReplayUnrelatedLiveWindowPlacement() async throws {
        defer { resetClosedWindowsCache() }
        let original = Workspace.get(byName: "isolation-original")
        let destination = Workspace.get(byName: "isolation-destination")
        let recoveryWorkspace = Workspace.get(byName: "isolation-recovery")
        let live = TestWindow.new(id: 1, parent: original.floatingWindowsContainer)
        let returning = TestWindow.new(id: 2, parent: recoveryWorkspace.rootTilingContainer)
        let unrelatedRoot = destination.rootTilingContainer
        cacheClosedWindowIfNeeded()
        returning.unbindFromParent()
        // A normal floating-follow relocation does not execute a layout command.
        live.bindAsFloatingWindow(to: destination)
        returning.bind(to: globalFocus.workspace.rootTilingContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)

        #expect(try await restoreClosedWindowsCacheIfNeeded(newlyDetectedWindow: returning))

        #expect(returning.nodeWorkspace === recoveryWorkspace)
        #expect(live.nodeWorkspace === destination)
        #expect(destination.rootTilingContainer === unrelatedRoot)
    }

    @Test func recoveryConsumesOnlyTheReturningWindowRecord() async throws {
        defer { resetClosedWindowsCache() }
        let workspace = Workspace.get(byName: "consume-once")
        let first = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        let second = TestWindow.new(id: 2, parent: workspace.rootTilingContainer)
        cacheClosedWindowIfNeeded()
        first.unbindFromParent()
        second.unbindFromParent()
        first.bind(to: globalFocus.workspace.rootTilingContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)

        #expect(try await restoreClosedWindowsCacheIfNeeded(newlyDetectedWindow: first))

        #expect(!isWindowInClosedWindowsCache(first.windowId))
        #expect(isWindowInClosedWindowsCache(second.windowId))
        #expect(try await !restoreClosedWindowsCacheIfNeeded(newlyDetectedWindow: first))
    }

    @Test func nestedLayoutAndSiblingWeightsSurviveReverseReturnAndNormalization() async throws {
        defer { resetClosedWindowsCache() }
        config.enableNormalizationFlattenContainers = true
        let workspace = Workspace.get(byName: "nested-recovery")
        let root = workspace.rootTilingContainer
        let nested = TilingContainer(parent: root, adaptiveWeight: 4, .v, .accordion, index: INDEX_BIND_LAST)
        let first = TestWindow.new(id: 1, parent: nested, adaptiveWeight: 2)
        let second = TestWindow.new(id: 2, parent: nested, adaptiveWeight: 3)
        let third = TestWindow.new(id: 3, parent: root, adaptiveWeight: 5)
        beginFloatingWindowSleepRecovery([first, second, third])
        cacheWindowsBeforeDisappearance([first, second, third])
        first.unbindFromParent()
        second.unbindFromParent()
        third.unbindFromParent()
        // Reconstruct even if a previously normalized empty ancestor was already detached.
        nested.unbindFromParent()
        workspace.normalizeContainers()
        endFloatingWindowSleepRecovery()

        for window in [second, third, first] {
            window.bind(to: globalFocus.workspace.rootTilingContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
            #expect(try await restoreClosedWindowsCacheIfNeeded(newlyDetectedWindow: window))
            finishFloatingWindowRecovery(window.windowId)
            workspace.normalizeContainers()
        }

        #expect(workspace.rootTilingContainer === root)
        #expect(root.orientation == .h)
        #expect(root.children.count == 2)
        let restoredNested = root.children.first as? TilingContainer
        #expect(restoredNested?.orientation == .v)
        #expect(restoredNested?.layout == .accordion)
        #expect(restoredNested?.children.compactMap { ($0 as? Window)?.windowId } == [first.windowId, second.windowId])
        #expect(first.parent === restoredNested)
        #expect(second.parent === restoredNested)
        #expect(third.parent === root)
        #expect(first.getWeight(.v) == 2)
        #expect(second.getWeight(.v) == 3)
        #expect(restoredNested?.getWeight(.h) == 4)
        #expect(third.getWeight(.h) == 5)
    }

    @Test func missingBranchDoesNotReserveEmptySpaceAndReturnsToOriginalGeometry() async throws {
        defer { resetClosedWindowsCache() }
        config.enableNormalizationFlattenContainers = true
        config.enableNormalizationOppositeOrientationForNestedContainers = true
        let workspace = Workspace.get(byName: "recovery-geometry")
        let root = workspace.rootTilingContainer
        let live = RecoveryLayoutWindow(id: 1, TestApp.shared, lastFloatingSize: nil, parent: root, adaptiveWeight: 500, index: INDEX_BIND_LAST)
        let nested = TilingContainer(parent: root, adaptiveWeight: 500, .v, .tiles, index: INDEX_BIND_LAST)
        let first = RecoveryLayoutWindow(id: 2, TestApp.shared, lastFloatingSize: nil, parent: nested, adaptiveWeight: 500, index: INDEX_BIND_LAST)
        let second = RecoveryLayoutWindow(id: 3, TestApp.shared, lastFloatingSize: nil, parent: nested, adaptiveWeight: 500, index: INDEX_BIND_LAST)
        workspace.normalizeContainers()
        try await workspace.layoutWorkspace()
        let originalLive = geometry(live.lastAppliedLayoutPhysicalRect)
        let originalFirst = geometry(first.lastAppliedLayoutPhysicalRect)
        let originalSecond = geometry(second.lastAppliedLayoutPhysicalRect)
        beginFloatingWindowSleepRecovery([live, first, second])
        cacheWindowsBeforeDisappearance([first, second])
        first.unbindFromParent()
        second.unbindFromParent()
        endFloatingWindowSleepRecovery()
        finishFloatingWindowRecovery(live.windowId)
        workspace.normalizeContainers()
        try await workspace.layoutWorkspace()

        #expect(live.lastAppliedLayoutPhysicalRect?.width == root.lastAppliedLayoutPhysicalRect?.width)

        for window in [second, first] {
            window.bind(to: globalFocus.workspace.rootTilingContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
            #expect(restoreClosedWindowIfNeeded(window))
            finishFloatingWindowRecovery(window.windowId)
            workspace.normalizeContainers()
            try await workspace.layoutWorkspace()
        }
        #expect(geometry(live.lastAppliedLayoutPhysicalRect) == originalLive)
        #expect(geometry(first.lastAppliedLayoutPhysicalRect) == originalFirst)
        #expect(geometry(second.lastAppliedLayoutPhysicalRect) == originalSecond)
    }

    @Test func closingUnrelatedFloatPreservesPendingTiledLayoutHints() {
        defer { resetClosedWindowsCache() }
        let workspace = Workspace.get(byName: "close-float-layout")
        let nested = TilingContainer(parent: workspace.rootTilingContainer, adaptiveWeight: 1, .v, .tiles, index: INDEX_BIND_LAST)
        let missing = TestWindow.new(id: 1, parent: nested)
        let floating = TestWindow.new(id: 2, parent: workspace.floatingWindowsContainer)
        beginFloatingWindowSleepRecovery([missing, floating])
        cacheWindowsBeforeDisappearance([missing])
        missing.unbindFromParent()
        endFloatingWindowSleepRecovery()
        forgetClosedWindowRecovery(windowId: floating.windowId)

        #expect(isTilingContainerNeededForRecovery(nested))
        #expect(isWindowInClosedWindowsCache(missing.windowId))
    }

    @Test func explicitLayoutChangeWinsWhileAnotherWindowIsStillMissing() async throws {
        defer { resetClosedWindowsCache() }
        let workspace = Workspace.get(byName: "recovery-layout")
        let root = workspace.rootTilingContainer
        let missing = TestWindow.new(id: 1, parent: root)
        let live = TestWindow.new(id: 2, parent: root)
        beginFloatingWindowSleepRecovery([missing, live])
        cacheWindowsBeforeDisappearance([missing])
        missing.unbindFromParent()
        endFloatingWindowSleepRecovery()

        let result = await parseCommand("layout --root --workspace recovery-layout v_accordion").cmdOrDie.run(.defaultEnv, .emptyStdin)
        #expect(result.exitCode.rawValue == 0)
        missing.bind(to: globalFocus.workspace.rootTilingContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        #expect(try await restoreClosedWindowsCacheIfNeeded(newlyDetectedWindow: missing))

        #expect(workspace.rootTilingContainer === root)
        #expect(root.orientation == .v)
        #expect(root.layout == .accordion)
        #expect(live.parent === root)
        #expect(missing.nodeWorkspace === workspace)
    }

    @Test func transitionCaptureSurvivesLaterFallbackBeforeDisappearance() async throws {
        defer { resetClosedWindowsCache() }
        config.crossWorkspaceFloatingWindows = true
        let original = Workspace.get(byName: "transition-original")
        let temporary = globalFocus.workspace
        let window = TestWindow.new(id: 1, parent: original.floatingWindowsContainer)
        beginFloatingWindowSleepRecovery([window])
        window.bindAsFloatingWindow(to: temporary)
        // A second event must retain the capture made before fallback.
        beginFloatingWindowSleepRecovery([window], reason: .displaySleep)
        cacheWindowsBeforeDisappearance([window])
        window.unbindFromParent()
        endFloatingWindowSleepRecovery(reason: .displaySleep)
        endFloatingWindowSleepRecovery(reason: .systemSleep)
        window.bindAsFloatingWindow(to: temporary)

        #expect(try await restoreClosedWindowsCacheIfNeeded(newlyDetectedWindow: window))
        #expect(window.nodeWorkspace === original)
    }

    @Test func floatingFollowDoesNotImmediatelyUndoSleepRestoration() async throws {
        defer { resetClosedWindowsCache() }
        config.crossWorkspaceFloatingWindows = true
        let original = Workspace.get(byName: "floating-sleep-origin")
        let current = globalFocus.workspace
        let window = TestWindow.new(id: 1, parent: original.floatingWindowsContainer)
        beginFloatingWindowSleepRecovery([window])
        cacheWindowsBeforeDisappearance([window])
        window.unbindFromParent()
        endFloatingWindowSleepRecovery()
        window.bindAsFloatingWindow(to: current)
        #expect(try await restoreClosedWindowsCacheIfNeeded(newlyDetectedWindow: window))
        finishFloatingWindowRecovery(window.windowId)

        #expect(!shouldRelocateFloatingWindowAcrossWorkspaces(window, workspace: original, awaitingDisplay: false))
        #expect(window.nodeWorkspace === original)
        #expect(mainMonitorInfo.visibleWorkspace === current)

        // A subsequent deliberate workspace switch restores the normal follow behavior.
        #expect(Workspace.get(byName: "deliberate-next").focusWorkspace())
        #expect(shouldRelocateFloatingWindowAcrossWorkspaces(window, workspace: original, awaitingDisplay: false))
    }

    @Test func nativeFocusSynchronizationPreservesSurvivingFloatingMembership() {
        defer { resetClosedWindowsCache() }
        config.crossWorkspaceFloatingWindows = true
        let original = Workspace.get(byName: "surviving-float")
        let window = TestWindow.new(id: 1, parent: original.floatingWindowsContainer)
        beginFloatingWindowSleepRecovery([window])
        #expect(!shouldRelocateFloatingWindowAcrossWorkspaces(window, workspace: original, awaitingDisplay: false))
        endFloatingWindowSleepRecovery()
        // The window stayed in AX discovery, but monitor fallback hid its workspace.
        finishFloatingWindowRecovery(window.windowId)
        let nativeFocused = TestWindow.new(id: 2, parent: Workspace.get(byName: "native-focus").rootTilingContainer)
        updateFocusCache(nativeFocused)
        #expect(!shouldRelocateFloatingWindowAcrossWorkspaces(window, workspace: original, awaitingDisplay: false))

        let userFocused = TestWindow.new(id: 3, parent: Workspace.get(byName: "user-focus").rootTilingContainer)
        #expect(userFocused.focusWindow())
        #expect(shouldRelocateFloatingWindowAcrossWorkspaces(window, workspace: original, awaitingDisplay: false))
    }

    @Test func intentionalFloatingFollowBeforeDisappearanceOverridesTransitionCapture() async throws {
        defer { resetClosedWindowsCache() }
        config.crossWorkspaceFloatingWindows = true
        let original = Workspace.get(byName: "before-intent")
        let destination = Workspace.get(byName: "after-intent")
        let window = TestWindow.new(id: 1, parent: original.floatingWindowsContainer)
        beginFloatingWindowSleepRecovery([window])
        #expect(destination.focusWorkspace())
        window.bindAsFloatingWindow(to: destination)
        cacheWindowsBeforeDisappearance([window])
        window.unbindFromParent()
        endFloatingWindowSleepRecovery()
        window.bindAsFloatingWindow(to: globalFocus.workspace)

        #expect(restoreClosedWindowIfNeeded(window))
        #expect(window.nodeWorkspace === destination)
    }

    @Test func aNewLiveChildMakesOldLayoutHintsObsolete() {
        defer { resetClosedWindowsCache() }
        let workspace = Workspace.get(byName: "new-live-child")
        let root = workspace.rootTilingContainer
        let live = TestWindow.new(id: 1, parent: root, adaptiveWeight: 5)
        let nested = TilingContainer(parent: root, adaptiveWeight: 5, .v, .tiles, index: INDEX_BIND_LAST)
        let missing = TestWindow.new(id: 2, parent: nested)
        beginFloatingWindowSleepRecovery([missing])
        cacheWindowsBeforeDisappearance([missing])
        missing.unbindFromParent()
        endFloatingWindowSleepRecovery()
        let newLive = TestWindow.new(id: 3, parent: root, adaptiveWeight: 7)
        live.setWeight(.h, 9)
        missing.bind(to: globalFocus.workspace.rootTilingContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)

        #expect(restoreClosedWindowIfNeeded(missing))
        #expect(workspace.rootTilingContainer === root)
        #expect(live.parent === root)
        #expect(newLive.parent === root)
        #expect(live.getWeight(.h) == 9)
        #expect(newLive.getWeight(.h) == 7)
        #expect(missing.parent === root)
    }

    @Test func terminatingAppWithUncachedLiveTilesInvalidatesAffectedHints() {
        defer { resetClosedWindowsCache() }
        let workspace = Workspace.get(byName: "app-exit-layout")
        let nested = TilingContainer(parent: workspace.rootTilingContainer, adaptiveWeight: 1, .v, .tiles, index: INDEX_BIND_LAST)
        let missing = TestWindow.new(id: 1, parent: nested)
        let otherApp = SleepRecoveryOtherApp()
        _ = RecoveryLayoutWindow(id: 2, otherApp, lastFloatingSize: nil, parent: workspace.rootTilingContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        beginFloatingWindowSleepRecovery([missing])
        cacheWindowsBeforeDisappearance([missing])
        missing.unbindFromParent()
        #expect(isTilingContainerNeededForRecovery(nested))

        forgetClosedWindowRecovery(appPid: otherApp.pid)

        #expect(!isTilingContainerNeededForRecovery(nested))
        #expect(isWindowInClosedWindowsCache(missing.windowId))
    }

    @Test func repeatedSuspensionNotificationIsIdempotent() {
        defer { resetClosedWindowsCache() }
        let window = TestWindow.new(id: 1, parent: globalFocus.workspace.rootTilingContainer)
        beginFloatingWindowSleepRecovery([window], reason: .systemSleep)
        beginFloatingWindowSleepRecovery([window], reason: .systemSleep)
        endFloatingWindowSleepRecovery(reason: .systemSleep)
        finishFloatingWindowRecovery(window.windowId)

        #expect(!isWindowProtectedForRecovery(window.windowId))
        #expect(!isWindowInClosedWindowsCache(window.windowId))
    }

    @Test func displayWakeAndSystemWakeDoNotReleaseLockedSession() {
        defer { resetClosedWindowsCache() }
        let window = TestWindow.new(id: 1, parent: globalFocus.workspace.rootTilingContainer)
        beginFloatingWindowSleepRecovery([window], reason: .systemSleep)
        beginFloatingWindowSleepRecovery([window], reason: .displaySleep)
        beginFloatingWindowSleepRecovery([window], reason: .screenLocked)
        endFloatingWindowSleepRecovery(reason: .displaySleep)
        finishFloatingWindowRecovery(window.windowId)
        #expect(isWindowProtectedForRecovery(window.windowId))
        endFloatingWindowSleepRecovery(reason: .systemSleep)
        finishFloatingWindowRecovery(window.windowId)
        #expect(isWindowProtectedForRecovery(window.windowId))
        endFloatingWindowSleepRecovery(reason: .screenLocked)
        finishFloatingWindowRecovery(window.windowId)
        #expect(!isWindowProtectedForRecovery(window.windowId))
    }

    @Test func userSessionActivationDoesNotImplyScreenUnlock() {
        defer { resetClosedWindowsCache() }
        let window = TestWindow.new(id: 1, parent: globalFocus.workspace.floatingWindowsContainer)
        beginFloatingWindowSleepRecovery([window], reason: .sessionInactive)
        beginFloatingWindowSleepRecovery([window], reason: .screenLocked)
        endFloatingWindowSleepRecovery(reason: .sessionInactive)
        finishFloatingWindowRecovery(window.windowId)
        #expect(isWindowProtectedForRecovery(window.windowId))
        endFloatingWindowSleepRecovery(reason: .screenLocked)
        finishFloatingWindowRecovery(window.windowId)
        #expect(!isWindowProtectedForRecovery(window.windowId))
    }

    @Test func resumeOfOneSystemConditionDoesNotReleaseAnotherCondition() {
        defer { resetClosedWindowsCache() }
        let window = TestWindow.new(id: 1, parent: globalFocus.workspace.floatingWindowsContainer)
        beginFloatingWindowSleepRecovery([window], reason: .systemSleep)
        beginFloatingWindowSleepRecovery([window], reason: .sessionInactive)
        // didWake alone must not release a window while this user session is inactive.
        endFloatingWindowSleepRecovery(reason: .systemSleep)
        finishFloatingWindowRecovery(window.windowId)
        #expect(isFloatingWindowProtectedForRecovery(window.windowId))

        endFloatingWindowSleepRecovery(reason: .sessionInactive)
        finishFloatingWindowRecovery(window.windowId)
        #expect(!isFloatingWindowProtectedForRecovery(window.windowId))
    }
}

private func geometry(_ rect: Rect?) -> [CGFloat]? {
    rect.map { [$0.topLeftX, $0.topLeftY, $0.width, $0.height] }
}

private final class RecoveryLayoutWindow: Window {
    override func setAxFrame(_: Point?, _: CGSize?) {}
}

private final class SleepRecoveryOtherApp: AbstractApp {
    let pid: Int32 = 999
    let rawAppBundleId: String? = "sleep-recovery-other-app"
    let name: String? = "Sleep recovery other app"
    let execPath: String? = nil
    let bundlePath: String? = nil

    @MainActor func getFocusedWindow(_ cm: CancellationMode) async throws -> Window? { nil }
}
