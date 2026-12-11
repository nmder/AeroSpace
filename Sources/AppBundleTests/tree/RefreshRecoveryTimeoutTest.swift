@testable import AppBundle
import Common
import Testing

@MainActor
@Suite(.serializedGlobally)
struct RefreshRecoveryTimeoutTest {
    init() {
        setUpWorkspacesForTests()
        config.crossWorkspaceFloatingWindows = true
    }

    @Test(arguments: [true, false])
    func refreshTimeoutPreservesFloatingRecoveryWhileSuccessfulDisappearanceDiscardsIt(_ timedOut: Bool) {
        defer { resetClosedWindowsCache() }
        let window = TestWindow.new(id: 1, parent: globalFocus.workspace.floatingWindowsContainer)
        cacheClosedWindowIfNeeded()
        #expect(isWindowInClosedWindowsCache(window.windowId))

        let disappeared = [window].filter {
            isWindowMissingFromRefresh($0.windowId, aliveWindowIds: [], appRefreshTimedOut: timedOut)
        }
        cacheWindowsBeforeDisappearance(disappeared)

        #expect(disappeared.isEmpty == timedOut)
        #expect(isWindowInClosedWindowsCache(window.windowId) == timedOut)
    }

    @Test func reportedAliveWindowIsNotADisappearance() {
        let window = TestWindow.new(id: 1, parent: globalFocus.workspace.rootTilingContainer)

        #expect(!isWindowMissingFromRefresh(window.windowId, aliveWindowIds: [window.windowId], appRefreshTimedOut: false))
    }
}
