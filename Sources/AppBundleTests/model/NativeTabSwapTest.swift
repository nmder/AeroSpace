@testable import AppBundle
import Common
import Testing

@MainActor
@Suite(.serializedGlobally)
struct NativeTabSwapTest {
    init() { setUpWorkspacesForTests() }

    @Test func switchingBetweenAppWindowsOnDifferentWorkspacesKeepsBothIdentities() {
        let firstWorkspace = Workspace.get(byName: "first")
        let secondWorkspace = Workspace.get(byName: "second")
        let firstWindow = TestWindow.new(id: 1, parent: firstWorkspace.rootTilingContainer)
        let secondWindow = TestWindow.new(id: 2, parent: secondWorkspace.rootTilingContainer)
        var mapping = BiDictionary<OpaqueWindowId, UInt32>()
        mapping.put(firstWindow.windowId, 101)
        mapping.put(secondWindow.windowId, 102)
        var current: [UInt32: WindowLifeStatus] = [101: .invisible, 102: .alive]

        let pruned = applyNativeTabSwapIfNeeded(
            previous: [101: .alive, 102: .invisible], current: &current, mapping: &mapping,
            workspaceNames: [firstWindow.windowId: firstWorkspace.name, secondWindow.windowId: secondWorkspace.name],
        )

        #expect(pruned == nil)
        #expect(mapping.forward[firstWindow.windowId] == 101)
        #expect(mapping.forward[secondWindow.windowId] == 102)
        #expect(firstWindow.nodeWorkspace === firstWorkspace)
        #expect(secondWindow.nodeWorkspace === secondWorkspace)
        #expect(current[101] == .invisible)
    }

    @Test func disappearingAXWindowIsNotMistakenForATabSwap() {
        var mapping = BiDictionary<OpaqueWindowId, UInt32>()
        mapping.put(1, 101)
        var current: [UInt32: WindowLifeStatus] = [102: .alive]

        let pruned = applyNativeTabSwapIfNeeded(
            previous: [101: .alive], current: &current, mapping: &mapping, workspaceNames: [1: "first"],
        )

        #expect(pruned == nil)
        #expect(mapping.forward[1] == 101)
    }

    @Test func newTabInSameGroupInheritsItsWorkspaceIdentity() {
        var mapping = BiDictionary<OpaqueWindowId, UInt32>()
        mapping.put(1, 101)
        var current: [UInt32: WindowLifeStatus] = [101: .invisible, 102: .alive]

        let pruned = applyNativeTabSwapIfNeeded(
            previous: [101: .alive], current: &current, mapping: &mapping, workspaceNames: [1: "first"],
        )

        #expect(pruned == 101)
        #expect(mapping.forward[1] == 102)
        #expect(current[101] == nil)
    }

    @Test func knownWindowsOnSameWorkspaceDoNotLoseIndependentIdentities() {
        var mapping = BiDictionary<OpaqueWindowId, UInt32>()
        mapping.put(1, 101)
        mapping.put(2, 102)
        var current: [UInt32: WindowLifeStatus] = [101: .invisible, 102: .alive]

        let pruned = applyNativeTabSwapIfNeeded(
            previous: [101: .alive, 102: .invisible], current: &current, mapping: &mapping,
            workspaceNames: [1: "first", 2: "first"],
        )

        #expect(pruned == nil)
        #expect(mapping.forward[1] == 101)
        #expect(mapping.forward[2] == 102)
    }
}
