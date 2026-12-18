@testable import AppBundle
import AppKit
import Common
import Testing

@MainActor
@Suite(.serializedGlobally)
struct FloatingWindowHideFocusTest {
    init() {
        setUpWorkspacesForTests()
        updateFocusCache(nil)
        config.crossWorkspaceFloatingWindows = true
    }

    @Test(arguments: [true, false], [true, false])
    func cmdHAfterMoveAndFocusKeepsDestinationMonitor(_ crossWorkspaceFloating: Bool, _ destinationIsBuiltin: Bool) async {
        config.crossWorkspaceFloatingWindows = crossWorkspaceFloating
        let fixture = await FloatingHideFixture.moveAndFocus(withDestinationWindow: true, destinationIsBuiltin: destinationIsBuiltin)
        defer { fixture.cleanUp() }

        fixture.hideAndReport(fixture.originalWindow)

        #expect(globalFocus.workspace === fixture.destination)
        #expect(globalFocus.windowOrNil === fixture.destinationWindow)
        #expect(TestApp.shared.focusedWindow === fixture.destinationWindow)
        #expect(fixture.floating.nodeWorkspace === fixture.destination)
        #expect(fixture.floating.nativeFocusCount == 0)
        // A repeated native report from the old monitor cannot undo the correction.
        updateFocusCache(fixture.originalWindow)
        #expect(globalFocus.workspace === fixture.destination)
    }

    @Test func cmdHOnOtherwiseEmptyDestinationKeepsEmptyWorkspaceFocus() async {
        let fixture = await FloatingHideFixture.moveAndFocus(withDestinationWindow: false)
        defer { fixture.cleanUp() }

        fixture.hideAndReport(fixture.originalWindow)

        #expect(globalFocus.workspace === fixture.destination)
        #expect(globalFocus.windowOrNil == nil)
        #expect(fixture.floating.nativeFocusCount == 0)
        updateFocusCache(fixture.originalWindow)
        #expect(globalFocus.workspace === fixture.destination)
    }

    @Test func nilNativeReportAfterEmptyHandoffKeepsDestination() async {
        let fixture = await FloatingHideFixture.moveAndFocus(withDestinationWindow: false)
        defer { fixture.cleanUp() }
        fixture.hideAndReport(fixture.originalWindow)
        updateFocusCache(nil, appPid: fixture.originalWindow.app.pid)

        updateFocusCache(fixture.originalWindow)

        #expect(globalFocus.workspace === fixture.destination)
        #expect(globalFocus.windowOrNil == nil)
        let laterNativeWindow = TestWindow.new(id: 4, parent: fixture.original.rootTilingContainer)
        updateFocusCache(laterNativeWindow)
        #expect(globalFocus.windowOrNil === laterNativeWindow)
    }

    @Test func windowlessAppActivationAllowsLaterNativeFocusBackToOriginalMonitor() async throws {
        let fixture = await FloatingHideFixture.moveAndFocus(withDestinationWindow: false)
        defer {
            appForTests = nil
            fixture.cleanUp()
        }
        fixture.hideAndReport(fixture.originalWindow)
        appForTests = FloatingHideApp(pid: 1002)
        let nativeFocus = try await getNativeFocus(.cancellable)
        #expect(nativeFocus.window == nil)
        #expect(nativeFocus.appPid == 1002)
        updateFocusCache(nativeFocus.window, appPid: nativeFocus.appPid)

        updateFocusCache(fixture.originalWindow)

        #expect(globalFocus.workspace === fixture.original)
        #expect(globalFocus.windowOrNil === fixture.originalWindow)
    }

    @Test func windowlessInitialSuccessorDoesNotCaptureLaterNativeActivation() async throws {
        let fixture = await FloatingHideFixture.moveAndFocus(withDestinationWindow: false)
        defer {
            appForTests = nil
            fixture.cleanUp()
        }
        fixture.hiddenApp.isHidden = true
        appForTests = FloatingHideApp(pid: 1002)
        let nativeFocus = try await getNativeFocus(.cancellable)
        updateFocusCache(nativeFocus.window, appPid: nativeFocus.appPid)
        #expect(globalFocus.workspace === fixture.destination)
        #expect(globalFocus.windowOrNil == nil)

        updateFocusCache(fixture.originalWindow)

        #expect(globalFocus.windowOrNil === fixture.originalWindow)
    }

    @Test(arguments: [true, false])
    func nativeFocusTimeoutDoesNotConsumeHideHandoff(_ normalizedFirst: Bool) async throws {
        let fixture = await FloatingHideFixture.moveAndFocus(withDestinationWindow: false)
        defer {
            appForTests = nil
            fixture.cleanUp()
        }
        fixture.hiddenApp.isHidden = true
        if normalizedFirst {
            fixture.floating.layoutReason = .macos(prevParentKind: .floatingWindowsContainer)
            fixture.floating.bind(to: macosMinimizedWindowsContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        }
        fixture.originalApp.focusQueryTimedOut = true
        appForTests = fixture.originalApp
        let nativeFocus = try await getNativeFocus(.cancellable)
        #expect(nativeFocus.timedOut)
        updateFocusCache(nativeFocus.window, appPid: nativeFocus.appPid, timedOut: nativeFocus.timedOut)
        fixture.originalApp.focusQueryTimedOut = false

        let resumed = try await getNativeFocus(.cancellable)
        #expect(!resumed.timedOut)
        updateFocusCache(resumed.window, appPid: resumed.appPid, timedOut: resumed.timedOut)

        #expect(globalFocus.workspace === fixture.destination)
        #expect(globalFocus.windowOrNil == nil)
    }

    @Test func timeoutInDifferentAppAllowsLaterNativeActivation() async throws {
        let fixture = await FloatingHideFixture.moveAndFocus(withDestinationWindow: false)
        defer {
            appForTests = nil
            fixture.cleanUp()
        }
        fixture.hideAndReport(fixture.originalWindow)
        let otherApp = FloatingHideApp(pid: 1002)
        otherApp.focusQueryTimedOut = true
        appForTests = otherApp
        let nativeFocus = try await getNativeFocus(.cancellable)
        updateFocusCache(nativeFocus.window, appPid: nativeFocus.appPid, timedOut: nativeFocus.timedOut)

        appForTests = fixture.originalApp
        let resumed = try await getNativeFocus(.cancellable)
        updateFocusCache(resumed.window, appPid: resumed.appPid, timedOut: resumed.timedOut)

        #expect(globalFocus.windowOrNil === fixture.originalWindow)
    }

    @Test func emptyHandoffDoesNotRetainDeadNativeWindowIdentity() async {
        let fixture = await FloatingHideFixture.moveAndFocus(withDestinationWindow: false)
        defer { fixture.cleanUp() }
        fixture.hideAndReport(fixture.originalWindow)
        fixture.originalWindow.lifeStatus = .dead
        fixture.originalWindow.unbindFromParent()
        updateFocusCache(nil, appPid: fixture.originalWindow.app.pid)
        let replacement = TestWindow.new(id: 1, parent: fixture.original.rootTilingContainer)

        updateFocusCache(replacement)

        #expect(globalFocus.windowOrNil === replacement)
    }

    @Test(arguments: [true, false])
    func normalizationBeforeNativeSuccessorKeepsDestination(_ nilReportFirst: Bool) async {
        let fixture = await FloatingHideFixture.moveAndFocus(withDestinationWindow: false)
        defer { fixture.cleanUp() }
        fixture.hiddenApp.isHidden = true
        if nilReportFirst { updateFocusCache(nil) }
        fixture.floating.layoutReason = .macos(prevParentKind: .floatingWindowsContainer)
        fixture.floating.bind(to: macosMinimizedWindowsContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)

        updateFocusCache(fixture.originalWindow)

        #expect(globalFocus.workspace === fixture.destination)
        #expect(globalFocus.windowOrNil == nil)
        #expect(fixture.floating.parent === macosMinimizedWindowsContainer)
    }

    @Test func staleNativeReportOfHiddenWindowDoesNotConsumeHandoff() async {
        let fixture = await FloatingHideFixture.moveAndFocus(withDestinationWindow: true)
        defer { fixture.cleanUp() }
        fixture.hideAndReport(fixture.floating)

        updateFocusCache(fixture.originalWindow)

        #expect(globalFocus.workspace === fixture.destination)
        #expect(globalFocus.windowOrNil === fixture.destinationWindow)
    }

    @Test func hideHandoffExcludesOtherHiddenAndUnconventionalWindows() async {
        let fixture = await FloatingHideFixture.moveAndFocus(withDestinationWindow: true)
        defer { fixture.cleanUp() }
        _ = FloatingHideWindow(id: 4, fixture.hiddenApp, lastFloatingSize: nil,
                               parent: fixture.destination.floatingWindowsContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        let unconventional = TestWindow.new(id: 5, parent: fixture.destination.macOsNativeHiddenAppsWindowsContainer)
        unconventional.layoutReason = .macos(prevParentKind: .tilingContainer)

        fixture.hideAndReport(fixture.originalWindow)

        #expect(globalFocus.windowOrNil === fixture.destinationWindow)
        #expect(TestApp.shared.focusedWindow === fixture.destinationWindow)
    }

    @Test func noEligibleWindowKeepsEmptyFocusWithoutBlockingExplicitNativeFullscreenFocus() async {
        let fixture = await FloatingHideFixture.moveAndFocus(withDestinationWindow: false)
        defer { fixture.cleanUp() }
        let fullscreen = TestWindow.new(id: 4, parent: fixture.destination.macOsNativeFullscreenWindowsContainer)
        fullscreen.layoutReason = .macos(prevParentKind: .tilingContainer)
        let invisible = TestWindow.new(id: 5, parent: fixture.destination.rootTilingContainer)
        invisible.lifeStatus = .invisible
        let dead = TestWindow.new(id: 6, parent: fixture.destination.rootTilingContainer)
        dead.lifeStatus = .dead
        let unconventional = TestWindow.new(id: 7, parent: fixture.destination.macOsNativeHiddenAppsWindowsContainer)
        unconventional.layoutReason = .macos(prevParentKind: .tilingContainer)

        fixture.hideAndReport(fixture.originalWindow)

        #expect(globalFocus.workspace === fixture.destination)
        #expect(globalFocus.windowOrNil == nil)
        #expect(TestApp.shared.focusedWindow == nil)
        #expect(fullscreen.focusWindow())
        #expect(globalFocus.windowOrNil === fullscreen)
        #expect(fixture.destination.focusWorkspace())
        #expect(globalFocus.windowOrNil === fullscreen)
    }

    @Test func nativeSuccessorAlreadyOnDestinationKeepsItsExactFocus() async {
        let fixture = await FloatingHideFixture.moveAndFocus(withDestinationWindow: true)
        defer { fixture.cleanUp() }
        _ = TestWindow.new(id: 4, parent: fixture.destination.rootTilingContainer)

        fixture.hideAndReport(fixture.destinationWindow)

        #expect(globalFocus.windowOrNil === fixture.destinationWindow)
        #expect(TestApp.shared.focusedWindow == nil)
    }

    @Test func laterExplicitFocusChangeRemainsAuthoritative() async {
        let fixture = await FloatingHideFixture.moveAndFocus(withDestinationWindow: true)
        defer { fixture.cleanUp() }
        fixture.hideAndReport(fixture.originalWindow)
        #expect(fixture.originalWindow.focusWindow())

        updateFocusCache(fixture.originalWindow)

        #expect(globalFocus.workspace === fixture.original)
        #expect(globalFocus.windowOrNil === fixture.originalWindow)
    }

    @Test func laterOrdinaryNativeFocusChangeRemainsAuthoritative() async {
        let fixture = await FloatingHideFixture.moveAndFocus(withDestinationWindow: true)
        defer { fixture.cleanUp() }
        fixture.hideAndReport(fixture.originalWindow)
        updateFocusCache(fixture.destinationWindow)

        updateFocusCache(fixture.originalWindow)

        #expect(globalFocus.workspace === fixture.original)
        #expect(globalFocus.windowOrNil === fixture.originalWindow)
    }

    @Test(arguments: [true, false], [true, false])
    func wakeRebaseWaitsForValidNormalizedCmdHSuccessor(_ withDestinationWindow: Bool, _ normalRelease: Bool) async {
        let fixture = await FloatingHideFixture.moveAndFocus(withDestinationWindow: withDestinationWindow)
        defer { fixture.cleanUp() }
        beginFloatingWindowSleepRecovery([fixture.floating], reason: .screenLocked)
        updateFocusCache(fixture.floating, now: 100)
        if normalRelease { endFloatingWindowSleepRecovery(reason: .screenLocked, now: 101) }
        fixture.hiddenApp.isHidden = true
        fixture.floating.layoutReason = .macos(prevParentKind: .floatingWindowsContainer)
        fixture.floating.bind(to: macosMinimizedWindowsContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        #expect(isSelectedFocusWindow(fixture.floating, on: fixture.destination))
        #expect(globalFocus.windowOrNil !== fixture.floating)

        // Missing/same-owner reports neither complete Cmd-H nor spend its pending
        // rebase, even when the missing report is what observes wake expiry.
        updateFocusCache(nil, now: 102)
        updateFocusCache(nil, appPid: fixture.hiddenApp.pid, now: 103)
        updateFocusCache(nil, appPid: fixture.hiddenApp.pid, timedOut: true, now: 104)
        #expect(wakeFocusRecovery.needsNativeRebase == !normalRelease)
        updateFocusCache(fixture.floating, now: 105)
        #expect(fixture.floating.parent === macosMinimizedWindowsContainer)
        #expect(fixture.floating.layoutReason == .macos(prevParentKind: .floatingWindowsContainer))
        #expect(fixture.hiddenApp.isHidden)
        #expect(fixture.floating.nativeFocusCount == 0)
        #expect(wakeFocusRecovery.needsNativeRebase == !normalRelease)
        #expect(isLastObservedNativeFocus(fixture.floating))

        updateFocusCache(fixture.originalWindow, now: 106)
        #expect(globalFocus.workspace === fixture.destination)
        #expect(globalFocus.windowOrNil === fixture.destinationWindow)
        #expect(TestApp.shared.focusedWindow === fixture.destinationWindow)
        #expect(!wakeFocusRecovery.needsNativeRebase)
        #expect(isLastObservedNativeFocus(fixture.originalWindow))
        // A repeats before any acknowledgement of the requested native B focus.
        updateFocusCache(fixture.originalWindow, now: 107)
        updateFocusCache(fixture.originalWindow, now: 108)
        #expect(globalFocus.workspace === fixture.destination)
        #expect(globalFocus.windowOrNil === fixture.destinationWindow)
        #expect(fixture.floating.parent === macosMinimizedWindowsContainer)
        #expect(fixture.floating.nativeFocusCount == 0)
    }

    @Test(arguments: [true, false], [true, false])
    func normalizedCmdHHandoffPrecedesWakeRebaseForOffWorkspaceSuccessor(_ withDestinationWindow: Bool, _ normalRelease: Bool) async {
        let fixture = await FloatingHideFixture.moveAndFocus(withDestinationWindow: withDestinationWindow)
        defer { fixture.cleanUp() }
        beginFloatingWindowSleepRecovery([fixture.floating], reason: .screenLocked)
        updateFocusCache(fixture.floating, now: 100)
        if normalRelease { endFloatingWindowSleepRecovery(reason: .screenLocked, now: 101) }
        fixture.hiddenApp.isHidden = true
        fixture.floating.layoutReason = .macos(prevParentKind: .floatingWindowsContainer)
        fixture.floating.bind(to: macosMinimizedWindowsContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)

        // The first post-grace report itself may be the visible successor on A.
        updateFocusCache(fixture.originalWindow, now: 102)
        #expect(globalFocus.workspace === fixture.destination)
        #expect(globalFocus.windowOrNil === fixture.destinationWindow)
        #expect(TestApp.shared.focusedWindow === fixture.destinationWindow)
        #expect(!wakeFocusRecovery.needsNativeRebase)
        #expect(isLastObservedNativeFocus(fixture.originalWindow))
        updateFocusCache(fixture.originalWindow, now: 103)
        #expect(globalFocus.workspace === fixture.destination)
        #expect(globalFocus.windowOrNil === fixture.destinationWindow)
        #expect(fixture.floating.parent === macosMinimizedWindowsContainer)
        #expect(fixture.hiddenApp.isHidden)
        #expect(fixture.floating.nativeFocusCount == 0)
        if let destinationWindow = fixture.destinationWindow {
            // Once B is observed, a genuinely later A transition is authoritative.
            updateFocusCache(destinationWindow, now: 104)
            updateFocusCache(fixture.originalWindow, now: 105)
            #expect(globalFocus.windowOrNil === fixture.originalWindow)
            #expect(globalFocus.workspace === fixture.original)
        }
    }

    @Test(arguments: [true, false], [true, false])
    func protectedSuccessorReportDoesNotLoseNormalizedRawCmdHSelection(_ withDestinationWindow: Bool, _ normalRelease: Bool) async {
        let fixture = await FloatingHideFixture.moveAndFocus(withDestinationWindow: withDestinationWindow)
        defer { fixture.cleanUp() }
        beginFloatingWindowSleepRecovery([fixture.floating], reason: .screenLocked)
        updateFocusCache(fixture.floating, now: 100)
        fixture.hiddenApp.isHidden = true
        fixture.floating.layoutReason = .macos(prevParentKind: .floatingWindowsContainer)
        fixture.floating.bind(to: macosMinimizedWindowsContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        // Faithful normalization: H is outside every workspace tree (and therefore
        // outside test Window.get), but its raw stored selection still identifies it.
        #expect(Window.get(byId: fixture.floating.windowId) == nil)
        #expect(isSelectedFocusWindow(fixture.floating, on: fixture.destination))
        updateFocusCache(fixture.originalWindow, now: 101)
        #expect(wakeFocusRecovery.isProtecting)
        #expect(isLastObservedNativeFocus(fixture.originalWindow)) // Weak native H is now A.
        #expect(isSelectedFocusWindow(fixture.floating, on: fixture.destination))
        if normalRelease { endFloatingWindowSleepRecovery(reason: .screenLocked, now: 101.5) }

        updateFocusCache(fixture.originalWindow, now: 102)
        #expect(globalFocus.workspace === fixture.destination)
        #expect(globalFocus.windowOrNil === fixture.destinationWindow)
        #expect(TestApp.shared.focusedWindow === fixture.destinationWindow)
        #expect(!isSelectedFocusWindow(fixture.floating, on: fixture.destination))
        #expect(!wakeFocusRecovery.needsNativeRebase)
        #expect(isLastObservedNativeFocus(fixture.originalWindow))
        updateFocusCache(fixture.originalWindow, now: 103)
        #expect(globalFocus.workspace === fixture.destination)
        #expect(globalFocus.windowOrNil === fixture.destinationWindow)
        #expect(fixture.floating.parent === macosMinimizedWindowsContainer)
        #expect(fixture.hiddenApp.isHidden)
        #expect(fixture.floating.nativeFocusCount == 0)
    }

    @Test func hidingBackgroundAppDoesNotBlockOrdinaryNativeFocusChange() async {
        let fixture = await FloatingHideFixture.moveAndFocus(withDestinationWindow: true)
        defer { fixture.cleanUp() }
        let otherFloating = TestWindow.new(id: 4, parent: fixture.destination.floatingWindowsContainer)
        updateFocusCache(otherFloating)

        fixture.hideAndReport(fixture.originalWindow)

        #expect(globalFocus.workspace === fixture.original)
        #expect(globalFocus.windowOrNil === fixture.originalWindow)
        #expect(TestApp.shared.focusedWindow == nil)
    }

    @Test func moveWithoutFocusDoesNotAcquireDestinationFocusWhenHidden() async {
        let fixture = await FloatingHideFixture.moveAndFocus(withDestinationWindow: true, focusDestination: false)
        defer { fixture.cleanUp() }
        #expect(globalFocus.workspace === fixture.original)

        fixture.hideAndReport(fixture.originalWindow)

        #expect(globalFocus.workspace === fixture.original)
        #expect(globalFocus.windowOrNil === fixture.originalWindow)
        #expect(TestApp.shared.focusedWindow == nil)
    }
}

@MainActor
private struct FloatingHideFixture {
    let original: Workspace
    let destination: Workspace
    let originalWindow: FloatingHideWindow
    let originalApp: FloatingHideApp
    let destinationWindow: TestWindow?
    let hiddenApp: FloatingHideApp
    let floating: FloatingHideWindow

    static func moveAndFocus(withDestinationWindow: Bool, focusDestination: Bool = true, destinationIsBuiltin: Bool = false) async -> Self {
        let external = FloatingHideMonitor()
        reconcileMonitors([mainMonitorInfo, external])
        let builtinWorkspace = globalFocus.workspace
        let externalWorkspace = Workspace.get(byName: "floating-hide-external")
        #expect(external.setVisibleWorkspace(externalWorkspace))
        let original = destinationIsBuiltin ? externalWorkspace : builtinWorkspace
        let destination = destinationIsBuiltin ? builtinWorkspace : externalWorkspace
        recordExplicitWorkspaceMonitorMove(destination)
        let originalApp = FloatingHideApp(pid: 1000)
        let originalWindow = FloatingHideWindow(id: 1, originalApp, lastFloatingSize: nil,
                                                parent: original.rootTilingContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        originalApp.focusedWindow = originalWindow
        let destinationWindow = withDestinationWindow ? TestWindow.new(id: 2, parent: destination.rootTilingContainer) : nil
        let hiddenApp = FloatingHideApp()
        let floating = FloatingHideWindow(id: 3, hiddenApp, lastFloatingSize: nil,
                                          parent: original.floatingWindowsContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        updateFocusCache(originalWindow)
        updateFocusCache(floating)
        // The configured keybinding moves without following, then focuses the destination monitor.
        #expect(await moveWindowToWorkspace(floating, destination, CmdIoImpl.emptyStdinIgnoringOut,
                                           focusFollowsWindow: false, failIfNoop: false) == .succ)
        if focusDestination {
            #expect(destination.workspaceMonitorInfo.visibleWorkspace.focusWorkspace())
            #expect(globalFocus.workspace === destination)
            #expect(globalFocus.windowOrNil === floating)
            #expect(isSelectedFocusWindow(floating, on: destination))
        }
        return Self(original: original, destination: destination, originalWindow: originalWindow, originalApp: originalApp,
                    destinationWindow: destinationWindow, hiddenApp: hiddenApp, floating: floating)
    }

    func hideAndReport(_ window: Window?) {
        hiddenApp.isHidden = true
        updateFocusCache(window)
    }

    func cleanUp() {
        if floating.parent === macosMinimizedWindowsContainer { floating.unbindFromParent() }
        reconcileMonitors([mainMonitorInfo])
        resetClosedWindowsCache()
    }
}

private final class FloatingHideWindow: Window {
    var nativeFocusCount = 0
    override func nativeFocus() { nativeFocusCount += 1 }
    override func getAxRect(_: CancellationMode) async throws -> Rect? { nil }
}

private final class FloatingHideApp: AbstractApp {
    let pid: Int32
    init(pid: Int32 = 1001) { self.pid = pid }
    let rawAppBundleId: String? = "floating-hide-test-app"
    let name: String? = "Floating hide test app"
    let execPath: String? = nil
    let bundlePath: String? = nil
    var isHidden = false
    var focusQueryTimedOut = false
    weak var focusedWindow: Window?
    func getFocusedWindow(_: CancellationMode) async throws -> Window? { focusQueryTimedOut ? nil : focusedWindow }
    func getFocusedWindowResult(_: CancellationMode) async throws -> ResOrTimeout<Window?> {
        focusQueryTimedOut ? .timeout : .res(focusedWindow)
    }
}

private struct FloatingHideMonitor: MonitorInfo {
    let physicalDisplayId = "floating-hide-test-external"
    let monitorAppKitNsScreenScreensId = 2
    let name = "Floating hide external"
    let rect = Rect(topLeftX: 1920, topLeftY: 0, width: 2560, height: 1440)
    var visibleRect: Rect { rect }
    var width: CGFloat { rect.width }
    var height: CGFloat { rect.height }
    let isMain = false
}
