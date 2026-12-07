@testable import AppBundle
import Testing

struct MonitorPlacementHistoryTest {
    @Test func geometryAndOrderRefreshesDoNotCreateNewDisplays() {
        var history = MonitorPlacementHistory()
        #expect(history.reconcile(availableDisplayIds: ["main", "external"]) == ["main", "external"])
        history.observe(workspace: "work", displayId: "external")
        // UUID sets do not change when coordinates, dimensions, or NSScreen order change.
        #expect(history.reconcile(availableDisplayIds: ["external", "main"]).isEmpty)
        #expect(history.workspaceDisplayIds["work"] == "external")
    }

    @Test func sleepFallbackDoesNotReplaceRememberedPlacement() {
        var history = MonitorPlacementHistory()
        _ = history.reconcile(availableDisplayIds: ["main", "external"])
        history.observe(workspace: "work", displayId: "external")
        _ = history.reconcile(availableDisplayIds: ["main"])
        history.observe(workspace: "work", displayId: "main")

        #expect(history.workspaceDisplayIds["work"] == "external")
        #expect(history.reconcile(availableDisplayIds: ["main", "external"]).isEmpty)
        #expect(history.workspaceDisplayIds["work"] == "external")
    }

    @Test func explicitMoveWhileDisplayIsMissingWinsOnReconnect() {
        var history = MonitorPlacementHistory()
        _ = history.reconcile(availableDisplayIds: ["main", "external"])
        history.observe(workspace: "work", displayId: "external")
        _ = history.reconcile(availableDisplayIds: ["main"])
        history.recordExplicitMove(workspace: "work", displayId: "main")
        #expect(history.reconcile(availableDisplayIds: ["main", "external"]).isEmpty)
        #expect(history.workspaceDisplayIds["work"] == "main")
    }

    @Test func manualPlacementBetweenSleepCyclesIsRemembered() {
        var history = MonitorPlacementHistory()
        _ = history.reconcile(availableDisplayIds: ["main", "external"])
        history.observe(workspace: "work", displayId: "main")
        history.recordExplicitMove(workspace: "work", displayId: "external")
        _ = history.reconcile(availableDisplayIds: ["main"])
        history.observe(workspace: "work", displayId: "main")
        _ = history.reconcile(availableDisplayIds: ["main", "external"])
        #expect(history.workspaceDisplayIds["work"] == "external")
    }

    @Test func knownReplacementDoesNotBecomeANewConnectionOrOverwritePreference() {
        var history = MonitorPlacementHistory()
        _ = history.reconcile(availableDisplayIds: ["builtin", "first", "second"], externalDisplayIds: ["first", "second"])
        history.recordExplicitMove(workspace: "work", displayId: "first")
        _ = history.reconcile(availableDisplayIds: ["builtin"], externalDisplayIds: [])
        #expect(history.isAwaitingDisplay(workspace: "work"))

        #expect(history.reconcile(availableDisplayIds: ["builtin", "second"], externalDisplayIds: ["second"]).isEmpty)
        #expect(history.resolvedDisplayId(workspace: "work") == "second")
        #expect(!history.isAwaitingDisplay(workspace: "work"))
        history.observe(workspace: "work", displayId: "second")
        #expect(history.workspaceDisplayIds["work"] == "first")

        _ = history.reconcile(availableDisplayIds: ["builtin", "first", "second"], externalDisplayIds: ["first", "second"])
        #expect(history.resolvedDisplayId(workspace: "work") == "first")
    }

    @Test func aMissingBuiltinDisplayIsNeverReplacedByAnExternal() {
        var history = MonitorPlacementHistory()
        _ = history.reconcile(availableDisplayIds: ["builtin", "external"], externalDisplayIds: ["external"])
        history.recordExplicitMove(workspace: "local", displayId: "builtin")
        _ = history.reconcile(availableDisplayIds: ["external"], externalDisplayIds: ["external"])

        #expect(history.resolvedDisplayId(workspace: "local") == nil)
        #expect(history.isAwaitingDisplay(workspace: "local"))
        #expect(history.workspaceDisplayIds["local"] == "builtin")
    }

    @Test func ambiguousExternalReplacementWaitsForPreferredDisplay() {
        var history = MonitorPlacementHistory()
        _ = history.reconcile(availableDisplayIds: ["builtin", "preferred"], externalDisplayIds: ["preferred"])
        history.recordExplicitMove(workspace: "work", displayId: "preferred")
        _ = history.reconcile(availableDisplayIds: ["builtin", "other-one", "other-two"], externalDisplayIds: ["other-one", "other-two"])

        #expect(history.resolvedDisplayId(workspace: "work") == nil)
        #expect(history.isAwaitingDisplay(workspace: "work"))
        _ = history.reconcile(availableDisplayIds: ["builtin", "other-two"], externalDisplayIds: ["other-two"])
        #expect(history.resolvedDisplayId(workspace: "work") == "other-two")
    }

    @Test func anotherExternalDoesNotDislodgeAnEstablishedReplacement() {
        var history = MonitorPlacementHistory()
        _ = history.reconcile(availableDisplayIds: ["builtin", "preferred"], externalDisplayIds: ["preferred"])
        history.recordExplicitMove(workspace: "work", displayId: "preferred")
        _ = history.reconcile(availableDisplayIds: ["builtin", "replacement"], externalDisplayIds: ["replacement"])
        _ = history.reconcile(availableDisplayIds: ["builtin", "replacement", "third"], externalDisplayIds: ["replacement", "third"])

        #expect(history.resolvedDisplayId(workspace: "work") == "replacement")
        #expect(history.workspaceDisplayIds["work"] == "preferred")
    }

    @Test func explicitMoveToReplacementMakesItsPlacementPermanent() {
        var history = MonitorPlacementHistory()
        _ = history.reconcile(availableDisplayIds: ["builtin", "preferred", "replacement"], externalDisplayIds: ["preferred", "replacement"])
        history.recordExplicitMove(workspace: "work", displayId: "preferred")
        _ = history.reconcile(availableDisplayIds: ["builtin", "replacement"], externalDisplayIds: ["replacement"])
        history.recordExplicitMove(workspace: "work", displayId: "replacement")
        _ = history.reconcile(availableDisplayIds: ["builtin", "preferred", "replacement"], externalDisplayIds: ["preferred", "replacement"])

        #expect(history.resolvedDisplayId(workspace: "work") == "replacement")
        #expect(history.workspaceDisplayIds["work"] == "replacement")
    }

    @Test func incompleteLaterMetadataCannotReclassifyAKnownBuiltinPanel() {
        var history = MonitorPlacementHistory()
        _ = history.reconcile(availableDisplayIds: ["builtin", "external"], externalDisplayIds: ["external"])
        history.recordExplicitMove(workspace: "work", displayId: "external")
        _ = history.reconcile(availableDisplayIds: ["builtin"], externalDisplayIds: ["builtin"])

        #expect(history.resolvedDisplayId(workspace: "work") == nil)
        #expect(history.isAwaitingDisplay(workspace: "work"))
    }

    @Test func onlyPreviouslyUnseenDisplayTriggersDefaults() {
        var history = MonitorPlacementHistory()
        _ = history.reconcile(availableDisplayIds: ["main", "external"])
        _ = history.reconcile(availableDisplayIds: ["main"])
        #expect(history.reconcile(availableDisplayIds: ["main", "external", "new"]) == ["new"])
    }
}
