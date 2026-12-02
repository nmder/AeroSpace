@testable import AppBundle
import Common
import Testing

@MainActor
@Suite(.serializedGlobally)
struct NativeTabSwapTest {
    init() { setUpWorkspacesForTests() }

    private var fingerprints: [UInt32: AxNativeTabGroupFingerprint] {
        let fingerprint = AxNativeTabGroupFingerprint(axSubrole: "AXStandardWindow", hasCloseButton: true, hasFullscreenButton: true, hasMinimizeButton: true)
        return [101: fingerprint, 102: fingerprint]
    }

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
            previousFingerprints: fingerprints, currentFingerprints: fingerprints,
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
            previousFingerprints: fingerprints, currentFingerprints: fingerprints,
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
            previousFingerprints: fingerprints, currentFingerprints: fingerprints,
        )

        #expect(pruned == 101)
        #expect(mapping.forward[1] == 102)
        #expect(current[101] == nil)
    }

    @Test(arguments: [
        AxNativeTabGroupFingerprint(axSubrole: "AXDialog", hasCloseButton: true, hasFullscreenButton: true, hasMinimizeButton: true),
        AxNativeTabGroupFingerprint(axSubrole: "AXStandardWindow", hasCloseButton: false, hasFullscreenButton: true, hasMinimizeButton: true),
        AxNativeTabGroupFingerprint(axSubrole: "AXStandardWindow", hasCloseButton: true, hasFullscreenButton: false, hasMinimizeButton: true),
        AxNativeTabGroupFingerprint(axSubrole: "AXStandardWindow", hasCloseButton: true, hasFullscreenButton: true, hasMinimizeButton: false),
    ])
    func mismatchedFingerprintKeepsIndependentIdentity(_ fingerprint: AxNativeTabGroupFingerprint) {
        var mapping = BiDictionary<OpaqueWindowId, UInt32>()
        mapping.put(1, 101)
        var current: [UInt32: WindowLifeStatus] = [101: .invisible, 102: .alive]
        let pruned = applyNativeTabSwapIfNeeded(
            previous: [101: .alive], current: &current, mapping: &mapping, workspaceNames: [1: "first"],
            previousFingerprints: fingerprints, currentFingerprints: [102: fingerprint],
        )
        #expect(pruned == nil)
        #expect(mapping.forward[1] == 101)
        #expect(current[101] == .invisible)
        #expect(current[102] == .alive)
    }

    @Test(arguments: [true, false])
    func missingFingerprintDoesNotMergeWindows(_ missingPrevious: Bool) {
        var mapping = BiDictionary<OpaqueWindowId, UInt32>()
        mapping.put(1, 101)
        var current: [UInt32: WindowLifeStatus] = [101: .invisible, 102: .alive]
        let pruned = applyNativeTabSwapIfNeeded(
            previous: [101: .alive], current: &current, mapping: &mapping, workspaceNames: [1: "first"],
            previousFingerprints: missingPrevious ? [:] : fingerprints,
            currentFingerprints: missingPrevious ? fingerprints : [:],
        )
        #expect(pruned == nil)
        #expect(mapping.forward[1] == 101)
        #expect(current[101] == .invisible)
    }

    @Test func knownWindowsOnSameWorkspaceDoNotLoseIndependentIdentities() {
        var mapping = BiDictionary<OpaqueWindowId, UInt32>()
        mapping.put(1, 101)
        mapping.put(2, 102)
        var current: [UInt32: WindowLifeStatus] = [101: .invisible, 102: .alive]

        let pruned = applyNativeTabSwapIfNeeded(
            previous: [101: .alive, 102: .invisible], current: &current, mapping: &mapping,
            workspaceNames: [1: "first", 2: "first"],
            previousFingerprints: fingerprints, currentFingerprints: fingerprints,
        )

        #expect(pruned == nil)
        #expect(mapping.forward[1] == 101)
        #expect(mapping.forward[2] == 102)
    }
}
