/// Connect-time rules may not match until macOS finishes reporting a new display's geometry.
/// Keep only unsuccessful attempts pending; never replay completed rules on later refreshes.
struct PendingMonitorAssignments {
    private var workspacesByDisplay: [String: Set<String>] = [:]

    mutating func register(newDisplayIds: Set<String>, workspaceNames: Set<String>) {
        for id in newDisplayIds {
            workspacesByDisplay[id] = workspaceNames
        }
    }

    mutating func retainConnectedDisplays(_ displayIds: Set<String>) {
        workspacesByDisplay = workspacesByDisplay.filter { displayIds.contains($0.key) }
    }

    func pendingWorkspaces(for displayId: String) -> Set<String> {
        workspacesByDisplay[displayId] ?? []
    }

    mutating func cancel(workspace: String) {
        for id in Array(workspacesByDisplay.keys) {
            workspacesByDisplay[id]?.remove(workspace)
        }
    }
}
