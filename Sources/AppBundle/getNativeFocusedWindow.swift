import AppKit
import Common

@MainActor
var appForTests: (any AbstractApp)? = nil

@MainActor
private var focusedApp: (any AbstractApp)? {
    get async throws {
        if isUnitTest {
            return appForTests
        } else {
            check(appForTests == nil)
            return switch NSWorkspace.shared.frontmostApplication {
                case let frontmostApplication?: try await MacApp.getOrRegister(frontmostApplication)
                case nil: nil
            }
        }
    }
}

@MainActor
func getNativeFocusedWindow(_ cm: CancellationMode) async throws -> Window? {
    let focus = try await getNativeFocus(cm)
    return focus.window
}

/// Keep app identity and distinguish a missing window from a timed-out or deferred query.
@MainActor
func getNativeFocus(_ cm: CancellationMode) async throws -> (window: Window?, appPid: Int32?, timedOut: Bool) {
    let app = try await focusedApp
    switch try await app?.getFocusedWindowResult(cm) ?? .succ(nil) {
        case .succ(let window): return (window, app?.pid, false)
        case .timeout: return (nil, app?.pid, true)
    }
}
