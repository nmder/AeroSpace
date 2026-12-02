import Common

// periphery:ignore - Equatable
struct AxNativeTabGroupFingerprint: Equatable, Sendable {
    var axSubrole: String
    var hasCloseButton: Bool
    var hasFullscreenButton: Bool
    var hasMinimizeButton: Bool
}

/// Only a window that remains observable as an invisible tab is eligible for a tab swap.
/// Disappearing AX windows and distinct windows on different workspaces must retain their IDs.
@discardableResult
func applyNativeTabSwapIfNeeded(
    previous: [UInt32: WindowLifeStatus],
    current: inout [UInt32: WindowLifeStatus],
    mapping: inout BiDictionary<OpaqueWindowId, UInt32>,
    workspaceNames: [OpaqueWindowId: String],
    previousFingerprints: [UInt32: AxNativeTabGroupFingerprint],
    currentFingerprints: [UInt32: AxNativeTabGroupFingerprint],
) -> UInt32? {
    let noLongerAlive = previous.filter { id, status in status == .alive && current[id] != .alive }
    let becameAlive = current.filter { id, status in status == .alive && previous[id] != .alive }
    guard let backgroundId = noLongerAlive.singleOrNil()?.key,
          current[backgroundId] == .invisible,
          let frontmostId = becameAlive.singleOrNil()?.key,
          let groupId = mapping.backward[backgroundId],
          workspaceNames[groupId] != nil,
          let backgroundFingerprint = previousFingerprints[backgroundId],
          backgroundFingerprint == currentFingerprints[frontmostId]
    else { return nil }

    // Two known identities may be independent windows on different native Spaces, even
    // when their AeroSpace workspace names match. AX visibility alone is not tab evidence.
    guard mapping.backward[frontmostId] == nil else { return nil }
    mapping.put(groupId, frontmostId)
    current[backgroundId] = nil
    return backgroundId
}
