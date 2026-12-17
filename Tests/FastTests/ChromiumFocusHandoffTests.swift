import AppKit
import Testing
@testable import Fast

/// A key-window notification and an external application's Cmd-V can arrive
/// in one run-loop turn. Focus must already be a barrier in the input queue.
@Suite(.serialized)
@MainActor
struct ChromiumFocusHandoffTests {
    private final class KeyWindow: NSWindow {
        override var isKeyWindow: Bool { true }
    }

    @Test func immediatePasteQueuesRestoredResponderFocusBeforeEditing() {
        let tab = Tab(shy: true)
        let page = ChromiumPage(tab: tab)
        let window = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
                               styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer {
            page.retire(call: false, pictureInPicture: false)
            page.removeFromSuperview(); window.close(); tab.close()
        }
        window.contentView = page
        #expect(window.makeFirstResponder(page))
        // Simulate the native responder already restored, with Chromium
        // still blurred and AppKit's deferred callback not yet delivered.
        page.adoptRemote("focus-handoff-test")
        let queuedBeforeFocus = page.queueTail
        page.remoteFocused = false
        page.paste(nil)
        #expect(page.remoteFocused == true, "Paste must reconcile focus in this same turn")
        #expect(page.queueTail != queuedBeforeFocus)
    }

    @Test func focusLossIsQueuedBeforeAnyFollowingInput() {
        let tab = Tab(shy: true)
        let page = ChromiumPage(tab: tab)
        defer { page.retire(call: false, pictureInPicture: false); tab.close() }
        // No window means focus loss. A fake id lets us inspect scheduling
        // synchronously; retirement cancels the queue before any IPC runs.
        page.adoptRemote("focus-handoff-test")
        let queuedBeforeFocus = page.queueTail
        page.remoteFocused = true
        page.syncRemoteFocus(resigning: true)
        #expect(page.remoteFocused == false)
        #expect(page.queueTail != queuedBeforeFocus, "Focus must be queued now, not from a later Task behind the paste")
    }

    @Test func anUnchangedFocusDoesNotQueueWorkOrCreateAHelper() {
        let tab = Tab(shy: true)
        let page = ChromiumPage(tab: tab)
        defer { page.retire(call: false, pictureInPicture: false); tab.close() }
        page.syncRemoteFocus()
        #expect(page.remoteID == nil && page.queueTail == nil)
        page.adoptRemote("focus-handoff-test")
        let queuedBeforeFocus = page.queueTail
        page.remoteFocused = false
        page.syncRemoteFocus()
        #expect(page.queueTail == queuedBeforeFocus)
    }

    /// The click that opens Chrome's date picker makes its window the helper's
    /// key window, so Yab's own window is no longer key while the page is still
    /// the one being clicked into. Clearing the page's focus there closes the
    /// picker before the day chosen is applied (#1003).
    @Test func aWindowOfTheHelpersOwnKeepsThePageKeyboard() {
        #expect(ChromiumPage.pageHasKeyboard(resigning: false, windowIsKey: false, helperHoldsKeyboard: true,
                                             firstResponder: true, hidden: false, covered: false))
    }

    @Test func anotherApplicationsWindowTakesThePageKeyboard() {
        #expect(!ChromiumPage.pageHasKeyboard(resigning: false, windowIsKey: false, helperHoldsKeyboard: false,
                                              firstResponder: true, hidden: false, covered: false))
    }

    @Test func aPageThatResignsOrLosesItsResponderHasNoKeyboard() {
        #expect(!ChromiumPage.pageHasKeyboard(resigning: true, windowIsKey: true, helperHoldsKeyboard: true,
                                              firstResponder: true, hidden: false, covered: false))
        #expect(!ChromiumPage.pageHasKeyboard(resigning: false, windowIsKey: true, helperHoldsKeyboard: true,
                                              firstResponder: false, hidden: false, covered: false))
        #expect(!ChromiumPage.pageHasKeyboard(resigning: false, windowIsKey: true, helperHoldsKeyboard: true,
                                              firstResponder: true, hidden: false, covered: true))
    }

    /// A page kept its focus for a window of the helper's own, and the person
    /// goes straight to another app from there: no window of Yab's changes
    /// key, so the workspace activation is what tells the page it lost the
    /// keyboard. Without it the page would keep the focus it was given for the
    /// picker for as long as nobody came back to Yab.
    @Test func anotherApplicationComingForwardTakesTheFocusAWindowOfTheHelpersKept() async throws {
        let tab = Tab(shy: true)
        let page = ChromiumPage(tab: tab)
        defer { page.retire(call: false, pictureInPicture: false); tab.close() }
        page.adoptRemote("focus-handoff-test")
        defer { ChromiumProcess.shared.detach("focus-handoff-test") }
        page.remoteFocused = true
        let decided = page.focusDecisions
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
        // The observer answers on the main queue, after this turn. A test world
        // has no helper, so the focus command it queues ends the page's state as
        // unknown rather than false; the decision it made is what the page
        // reports, and no other window of Yab's changes key here.
        for _ in 0..<50 {
            if page.focusDecisions > decided { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(page.focusDecisions > decided, "Another app coming forward must reconcile the focus it kept")
        #expect(page.remoteFocused != true, "and the page must stop claiming the keyboard")
    }
}
