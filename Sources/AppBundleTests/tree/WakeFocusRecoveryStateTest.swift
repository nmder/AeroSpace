@testable import AppBundle
import Testing

struct WakeFocusRecoveryStateTest {
    @Test func passwordEntryDoesNotSpendForegroundGrace() {
        var recovery = WakeFocusRecovery()
        recovery.begin()
        let firstMissing = recovery.observe(usable: false, now: 0)
        let lastMissing = recovery.observe(usable: false, now: 100000)
        let firstUsable = recovery.observe(usable: true, now: 200000)
        let beforeDeadline = recovery.observe(usable: true, now: 200001.999)
        let atDeadline = recovery.observe(usable: true, now: 200002)
        #expect(firstMissing && lastMissing && firstUsable && beforeDeadline)
        #expect(!atDeadline)
        #expect(!recovery.needsSynchronization)
        recovery.end()
        #expect(!recovery.needsSynchronization)
    }

    @Test func physicalEpisodeWaitsForResumeAndOverlapsCannotRenewGrace() {
        var recovery = WakeFocusRecovery()
        recovery.begin(awaitingResume: true)
        let beforeSleep = recovery.observe(usable: true, now: 100)
        let stillSuspended = recovery.observe(usable: true, now: 10000)
        #expect(beforeSleep && stillSuspended)
        recovery.awaitResume() // An overlapping suspend edge before resume.
        recovery.resume()
        let passwordEntry = recovery.observe(usable: false, now: 20000)
        let firstDesktop = recovery.observe(usable: true, now: 30000)
        #expect(passwordEntry && firstDesktop)
        recovery.resume() // A duplicate/overlapping wake cannot renew the timer.
        recovery.awaitResume()
        recovery.resume()
        let expired = recovery.observe(usable: false, now: 30002)
        #expect(!expired)
        #expect(recovery.needsNativeRebase)
        #expect(!recovery.needsSynchronization)
        recovery.end(now: 40000)
        #expect(recovery.needsNativeRebase)
        recovery.completeNativeRebase()
        #expect(!recovery.needsNativeRebase)
    }

    @Test func deliberateOverrideClearsPendingRebaseWithoutStartingAnotherGrace() {
        var recovery = WakeFocusRecovery()
        recovery.begin()
        _ = recovery.observe(usable: true, now: 100)
        _ = recovery.observe(usable: false, now: 102)
        #expect(recovery.needsNativeRebase)
        recovery.supersede()
        #expect(!recovery.needsNativeRebase)
        #expect(!recovery.isProtecting)
        #expect(!recovery.needsSynchronization)
    }

    @Test func lateEndWithoutAnotherObservationDoesNotReplayExpiredCorrection() {
        var recovery = WakeFocusRecovery()
        recovery.begin()
        _ = recovery.observe(usable: true, now: 100)
        recovery.end(now: 102)
        #expect(!recovery.isProtecting)
        #expect(!recovery.needsSynchronization)
        #expect(recovery.needsNativeRebase)
    }

    @Test func normalEndIsImmediateAndSynchronizationIsConsumable() {
        var recovery = WakeFocusRecovery()
        recovery.begin()
        let protected = recovery.observe(usable: true, now: 100)
        #expect(protected)
        recovery.end(now: 100.1)
        #expect(!recovery.isProtecting)
        let afterEnd = recovery.observe(usable: true, now: 100.1)
        #expect(!afterEnd)
        #expect(recovery.needsSynchronization)
        #expect(!recovery.needsNativeRebase)
        recovery.cancelSynchronization()
        #expect(!recovery.needsSynchronization)
        recovery.begin()
        let nextCycle = recovery.observe(usable: true, now: 1000)
        #expect(nextCycle)
    }
}
