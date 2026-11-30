@testable import AppBundle
import Testing

@MainActor
@Suite(.serializedGlobally)
struct CrossWorkspaceFloatingRecoveryTest {
    init() { setUpWorkspacesForTests() }

    @Test func temporaryDisplayLossDoesNotTriggerFloatingWorkspaceFollow() {
        config.crossWorkspaceFloatingWindows = true
        let original = Workspace.get(byName: "original")
        let window = TestWindow.new(id: 1, parent: original.floatingWindowsContainer)
        var history = MonitorPlacementHistory()
        _ = history.reconcile(availableDisplayIds: ["main", "external"])
        history.observe(workspace: original.name, displayId: "external")
        _ = history.reconcile(availableDisplayIds: ["main"])

        #expect(!shouldRelocateFloatingWindowAcrossWorkspaces(
            window, workspace: original, awaitingDisplay: history.isAwaitingDisplay(workspace: original.name),
        ))
        #expect(window.nodeWorkspace === original)
    }

    @Test func deliberateWorkspaceSwitchStillAllowsFloatingFollow() {
        config.crossWorkspaceFloatingWindows = true
        let original = Workspace.get(byName: "original")
        let window = TestWindow.new(id: 1, parent: original.floatingWindowsContainer)
        #expect(!original.isVisible)

        #expect(shouldRelocateFloatingWindowAcrossWorkspaces(window, workspace: original, awaitingDisplay: false))
    }

    @Test func invisibleAXWindowDoesNotFollowFocusedWorkspace() {
        config.crossWorkspaceFloatingWindows = true
        let original = Workspace.get(byName: "original")
        let window = TestWindow.new(id: 1, parent: original.floatingWindowsContainer)
        window.lifeStatus = .invisible

        #expect(!shouldRelocateFloatingWindowAcrossWorkspaces(window, workspace: original, awaitingDisplay: false))
        #expect(window.nodeWorkspace === original)
    }
}
