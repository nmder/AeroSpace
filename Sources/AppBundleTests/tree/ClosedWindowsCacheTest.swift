@testable import AppBundle
import Common
import Testing

@MainActor
@Suite(.serializedGlobally)
struct ClosedWindowsCacheTest {
    init() {
        setUpWorkspacesForTests()
        resetClosedWindowsCache()
    }

    @Test func testCacheDistinguishesRediscoveredFloatingWindowFromNewWindow() {
        defer { resetClosedWindowsCache() }
        let workspace = globalFocus.workspace
        let tiledWindow = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        let floatingWindow = TestWindow.new(id: 2, parent: workspace.floatingWindowsContainer)
        cacheClosedWindowIfNeeded()

        // Temporary AX unavailability detaches windows, but their IDs must remain cached.
        tiledWindow.unbindFromParent()
        floatingWindow.unbindFromParent()
        #expect(isWindowInClosedWindowsCache(tiledWindow.windowId))
        #expect(isWindowInClosedWindowsCache(floatingWindow.windowId))

        let newFloatingWindow = TestWindow.new(id: 3, parent: workspace.floatingWindowsContainer)
        #expect(!isWindowInClosedWindowsCache(newFloatingWindow.windowId))
        #expect(isWindowInClosedWindowsCache(tiledWindow.windowId))

        resetClosedWindowsCache()
        #expect(!isWindowInClosedWindowsCache(tiledWindow.windowId))
        #expect(!isWindowInClosedWindowsCache(floatingWindow.windowId))
    }

    @Test func testRediscoveryRestoresMembershipWithoutSwitchingVisibleWorkspace() async throws {
        defer { resetClosedWindowsCache() }
        let original = Workspace.get(byName: "original")
        let window = TestWindow.new(id: 1, parent: original.rootTilingContainer)
        #expect(original.focusWorkspace())
        cacheClosedWindowIfNeeded()

        let current = Workspace.get(byName: "current")
        #expect(current.focusWorkspace())
        // Simulate rediscovery initially binding an old window to the focused workspace.
        window.bind(to: current.rootTilingContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)

        let restored = try await restoreClosedWindowsCacheIfNeeded(newlyDetectedWindow: window)

        #expect(restored)
        #expect(window.nodeWorkspace === original)
        #expect(mainMonitorInfo.visibleWorkspace === current)
        #expect(globalFocus.workspace === current)
    }

    @Test func detectedWindowLayoutCallbackPreservesStillMissingWindowMembership() async throws {
        defer { resetClosedWindowsCache() }
        let firstWorkspace = Workspace.get(byName: "callback-first")
        let secondWorkspace = Workspace.get(byName: "callback-second")
        let focused = globalFocus.workspace
        let first = TestWindow.new(id: 1, parent: firstWorkspace.rootTilingContainer)
        let second = TestWindow.new(id: 2, parent: secondWorkspace.rootTilingContainer)
        cacheClosedWindowIfNeeded()
        first.unbindFromParent()
        second.unbindFromParent()
        first.bind(to: focused.rootTilingContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        #expect(try await restoreClosedWindowsCacheIfNeeded(newlyDetectedWindow: first))

        let detected = TestWindow.new(id: 3, parent: focused.rootTilingContainer)
        config.onWindowDetected = [
            WindowDetectedCallback(
                matcher: .command(.empty),
                rawRun: parseCommand("layout floating").cmdOrDie,
            ),
        ]
        await runOnWindowDetected(ifConventional: detected)
        #expect(detected.isFloating)

        second.bind(to: focused.rootTilingContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        #expect(try await restoreClosedWindowsCacheIfNeeded(newlyDetectedWindow: second))
        #expect(first.nodeWorkspace?.name == firstWorkspace.name)
        #expect(second.nodeWorkspace?.name == secondWorkspace.name)
        #expect(mainMonitorInfo.visibleWorkspace === focused)
    }

    @Test func explicitMoveOfLiveWindowPreservesRecoveryForMissingPeer() async throws {
        defer { resetClosedWindowsCache() }
        let original = Workspace.get(byName: "live-original")
        let missingOrigin = Workspace.get(byName: "missing-original")
        let live = TestWindow.new(id: 1, parent: original.rootTilingContainer)
        let missing = TestWindow.new(id: 2, parent: missingOrigin.rootTilingContainer)
        cacheClosedWindowIfNeeded()
        missing.unbindFromParent()

        let result = await parseCommand("move-node-to-workspace --window-id 1 manual-target").cmdOrDie
            .run(.defaultEnv, .emptyStdin)
        #expect(result.exitCode.rawValue == 0)
        #expect(!isWindowInClosedWindowsCache(live.windowId))
        #expect(isWindowInClosedWindowsCache(missing.windowId))
        invalidateClosedWindowLayoutCache()
        #expect(isWindowInClosedWindowsCache(missing.windowId))

        missing.bind(to: globalFocus.workspace.rootTilingContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        #expect(try await restoreClosedWindowsCacheIfNeeded(newlyDetectedWindow: missing))
        #expect(missing.nodeWorkspace?.name == missingOrigin.name)
        #expect(live.nodeWorkspace?.name == "manual-target")
    }

    @Test func forgettingExplicitlyClosedWindowKeepsMissingPeerRecovery() async throws {
        defer { resetClosedWindowsCache() }
        let original = Workspace.get(byName: "close-origin")
        let closed = TestWindow.new(id: 1, parent: original.rootTilingContainer)
        let missing = TestWindow.new(id: 2, parent: original.rootTilingContainer)
        cacheClosedWindowIfNeeded()
        closed.unbindFromParent()
        missing.unbindFromParent()

        forgetClosedWindowRecovery(windowId: closed.windowId)

        #expect(!isWindowInClosedWindowsCache(closed.windowId))
        #expect(isWindowInClosedWindowsCache(missing.windowId))
        missing.bind(to: globalFocus.workspace.rootTilingContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        #expect(try await restoreClosedWindowsCacheIfNeeded(newlyDetectedWindow: missing))
        #expect(missing.nodeWorkspace?.name == original.name)
    }

    @Test func forgettingTerminatedAppKeepsRecoveryForOtherApps() async throws {
        defer { resetClosedWindowsCache() }
        let original = Workspace.get(byName: "app-exit-origin")
        let terminated = TestWindow.new(id: 1, parent: original.rootTilingContainer)
        let survivor = Window(
            id: 2, OtherRecoveryTestApp(), lastFloatingSize: nil,
            parent: original.rootTilingContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST,
        )
        cacheClosedWindowIfNeeded()
        terminated.unbindFromParent()
        survivor.unbindFromParent()

        forgetClosedWindowRecovery(appPid: TestApp.shared.pid)
        invalidateClosedWindowLayoutCache()

        #expect(!isWindowInClosedWindowsCache(terminated.windowId))
        #expect(isWindowInClosedWindowsCache(survivor.windowId))
        survivor.bind(to: globalFocus.workspace.rootTilingContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        #expect(try await restoreClosedWindowsCacheIfNeeded(newlyDetectedWindow: survivor))
        #expect(survivor.nodeWorkspace?.name == original.name)
    }

    @Test func staggeredRediscoveryKeepsWindowsOnSeparateWorkspaces() async throws {
        defer { resetClosedWindowsCache() }
        let firstWorkspace = Workspace.get(byName: "first")
        let secondWorkspace = Workspace.get(byName: "second")
        let first = TestWindow.new(id: 1, parent: firstWorkspace.rootTilingContainer)
        let second = TestWindow.new(id: 2, parent: secondWorkspace.rootTilingContainer)
        let focused = globalFocus.workspace
        cacheClosedWindowIfNeeded()
        first.unbindFromParent()
        cacheClosedWindowIfNeeded()
        second.unbindFromParent()

        second.bind(to: focused.rootTilingContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        #expect(try await restoreClosedWindowsCacheIfNeeded(newlyDetectedWindow: second))
        #expect(second.nodeWorkspace === secondWorkspace)

        first.bind(to: focused.rootTilingContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        #expect(try await restoreClosedWindowsCacheIfNeeded(newlyDetectedWindow: first))
        #expect(first.nodeWorkspace === firstWorkspace)
        #expect(second.nodeWorkspace === secondWorkspace)
        #expect(mainMonitorInfo.visibleWorkspace === focused)
    }

    @Test func testSuccessiveDisappearanceBatchesPreserveEarlierWindows() {
        defer { resetClosedWindowsCache() }
        let firstWorkspace = Workspace.get(byName: "first")
        let secondWorkspace = Workspace.get(byName: "second")
        let firstWindow = TestWindow.new(id: 1, parent: firstWorkspace.rootTilingContainer)
        let secondWindow = TestWindow.new(id: 2, parent: secondWorkspace.floatingWindowsContainer)
        cacheClosedWindowIfNeeded()

        // AX can report disappearance across successive refreshes. Taking the second
        // snapshot must not forget the window detached by the first refresh.
        firstWindow.unbindFromParent()
        cacheClosedWindowIfNeeded()
        secondWindow.unbindFromParent()

        #expect(isWindowInClosedWindowsCache(firstWindow.windowId))
        #expect(isWindowInClosedWindowsCache(secondWindow.windowId))
    }
}

private final class OtherRecoveryTestApp: AbstractApp {
    let pid: Int32 = 999
    let rawAppBundleId: String? = "recovery-test-other-app"
    let name: String? = "Recovery test other app"
    let execPath: String? = nil
    let bundlePath: String? = nil

    @MainActor func getFocusedWindow(_ cm: CancellationMode) async throws -> Window? { nil }
}
