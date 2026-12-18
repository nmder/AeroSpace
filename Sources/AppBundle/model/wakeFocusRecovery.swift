import Common
import Foundation

/// Focus protection is independent of membership suspension. Physical/session
/// episodes wait for a resume edge before a usable foreground report starts the
/// two-second fail-open grace. Lock-only reports are a bounded fallback inference,
/// not proof of unlock. Nil/timeouts never start the grace; overlaps cannot renew it.
struct WakeFocusRecovery {
    private(set) var isProtecting = false
    private var isResuming = false
    private var deadline: TimeInterval?
    private(set) var needsSynchronization = false
    private(set) var needsNativeRebase = false

    mutating func begin(awaitingResume: Bool = false) {
        isProtecting = true
        isResuming = !awaitingResume
        deadline = nil
        needsSynchronization = false
        needsNativeRebase = false
    }

    mutating func awaitResume() {
        if deadline == nil { isResuming = false }
    }

    mutating func resume() { isResuming = true }

    mutating func end(now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        if isProtecting, let deadline, now >= deadline {
            expire()
        } else {
            needsSynchronization = isProtecting
            isProtecting = false
        }
        deadline = nil
    }

    mutating func observe(usable: Bool, now: TimeInterval) -> Bool {
        guard isProtecting else { return false }
        if let deadline, now >= deadline {
            expire()
            return false
        }
        if isResuming && usable && deadline == nil { deadline = now + 2 }
        return true
    }

    private mutating func expire() {
        isProtecting = false
        deadline = nil
        needsSynchronization = false
        // Expiry may be seen only by an end event or a nil/timeout report. Keep
        // the next usable native identity authoritative even if its ID is cached.
        needsNativeRebase = true
    }

    mutating func supersede() {
        isProtecting = false
        deadline = nil
        needsSynchronization = false
        needsNativeRebase = false
    }

    mutating func completeNativeRebase() { needsNativeRebase = false }
    mutating func cancelSynchronization() { needsSynchronization = false }
}

@MainActor var wakeFocusRecovery = WakeFocusRecovery()
@MainActor private var wakeFocusSynchronizationJob: RunLoopJob?
@MainActor private(set) var explicitWakeFocusSelectionRevision: UInt64 = 0

/// Only successful deliberate window/workspace selection calls this, before any
/// selection equality shortcut. Automatic native/GC focus does not supersede wake.
@MainActor func supersedeWakeFocusRecoveryForExplicitSelection() {
    if wakeFocusRecovery.isProtecting || wakeFocusRecovery.needsSynchronization ||
        wakeFocusRecovery.needsNativeRebase || wakeFocusSynchronizationJob != nil
    {
        explicitWakeFocusSelectionRevision &+= 1
    }
    wakeFocusRecovery.supersede()
    invalidateWakeFocusSynchronization()
}

@MainActor func invalidateWakeFocusSynchronization() {
    wakeFocusSynchronizationJob?.cancel()
    wakeFocusSynchronizationJob = nil
}

@MainActor func cancelWakeFocusSynchronization() {
    wakeFocusRecovery.cancelSynchronization()
    invalidateWakeFocusSynchronization()
}

/// Called only after model/layout reconciliation. Resolve today's selection, never
/// a pre-sleep target, and consume the correction even if no eligible target exists.
@MainActor func synchronizeNativeFocusAfterWake() async throws {
    guard wakeFocusRecovery.needsSynchronization else { return }
    wakeFocusRecovery.cancelSynchronization()
    let focus = globalFocus
    guard let window = focus.windowOrNil,
          isEligibleWakeFocusTarget(window, workspace: focus.workspace),
          !isLastObservedNativeFocus(window)
    else { return }
    let job = RunLoopJob(.cancellable)
    invalidateWakeFocusSynchronization()
    wakeFocusSynchronizationJob = job
    window.wakeFocusSynchronizationJob = job
    try await window.nativeFocusWithoutRestoring(job: job) {
        !job.isCancelled && !wakeFocusRecovery.isProtecting &&
            globalFocus.windowOrNil === window && globalFocus.workspace === focus.workspace &&
            isEligibleWakeFocusTarget(window, workspace: focus.workspace)
    }
}

@MainActor private func isEligibleWakeFocusTarget(_ window: Window, workspace: Workspace) -> Bool {
    window.lifeStatus == .alive && window.isVisibleFocusCandidate &&
        window.nodeWorkspace === workspace && workspace.isVisible &&
        (window as? MacWindow)?.isHiddenInCorner != true
}

@MainActor func resetWakeFocusRecovery() {
    invalidateWakeFocusSynchronization()
    wakeFocusRecovery = WakeFocusRecovery()
    explicitWakeFocusSelectionRevision = 0
}
