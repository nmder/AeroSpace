/// Session-local placement history. Temporary fallback and replacement displays must
/// not overwrite the user's preferred physical display.
struct MonitorPlacementHistory {
    private(set) var knownDisplayIds: Set<String> = []
    private(set) var workspaceDisplayIds: [String: String] = [:]
    private var availableDisplayIds: Set<String> = []
    private var knownExternalDisplayIds: Set<String> = []
    private var knownBuiltinDisplayIds: Set<String> = []
    private var awaitingPreferredDisplay: Set<String> = []
    private var temporaryDisplayIds: [String: String] = [:]

    func resolvedDisplayId(workspace: String) -> String? {
        guard let preferred = workspaceDisplayIds[workspace] else { return nil }
        return availableDisplayIds.contains(preferred) ? preferred : temporaryDisplayIds[workspace]
    }

    func isAwaitingDisplay(workspace: String) -> Bool {
        workspaceDisplayIds[workspace] != nil && resolvedDisplayId(workspace: workspace) == nil
    }

    mutating func observe(workspace: String, displayId: String) {
        if !awaitingPreferredDisplay.contains(workspace) {
            workspaceDisplayIds[workspace] = displayId
        }
    }

    mutating func recordExplicitMove(workspace: String, displayId: String) {
        awaitingPreferredDisplay.remove(workspace)
        temporaryDisplayIds.removeValue(forKey: workspace)
        workspaceDisplayIds[workspace] = displayId
    }

    mutating func reconcile(availableDisplayIds: Set<String>, externalDisplayIds: Set<String>? = nil) -> Set<String> {
        let newDisplayIds = availableDisplayIds.subtracting(knownDisplayIds)
        knownDisplayIds.formUnion(availableDisplayIds)
        self.availableDisplayIds = availableDisplayIds
        if let externalDisplayIds {
            knownExternalDisplayIds.formUnion(externalDisplayIds)
            knownBuiltinDisplayIds.formUnion(availableDisplayIds.subtracting(externalDisplayIds))
            // A known built-in panel cannot become a replacement external display due
            // to incomplete metadata during a later wake enumeration.
            knownExternalDisplayIds.subtract(knownBuiltinDisplayIds)
        }
        awaitingPreferredDisplay = Set(workspaceDisplayIds.compactMap { name, displayId in
            availableDisplayIds.contains(displayId) ? nil : name
        })
        let connectedExternals = availableDisplayIds.intersection(knownExternalDisplayIds)
        temporaryDisplayIds = temporaryDisplayIds.filter { name, displayId in
            awaitingPreferredDisplay.contains(name) && connectedExternals.contains(displayId)
        }
        for name in awaitingPreferredDisplay {
            guard let preferred = workspaceDisplayIds[name], knownExternalDisplayIds.contains(preferred) else { continue }
            // Keep an already selected replacement if another external later appears.
            // Otherwise, substitute only when the destination is unambiguous.
            if temporaryDisplayIds[name] == nil && connectedExternals.count == 1 {
                temporaryDisplayIds[name] = connectedExternals.first
            }
        }
        return newDisplayIds
    }
}
