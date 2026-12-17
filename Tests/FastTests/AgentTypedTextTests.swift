import AppKit
import Testing
import WebKit
@testable import Fast

// An agent typing words with a line break in them (#708): the break is the
// field's own text, a textarea's newline or an editor's line break, and
// never a Return, which sends what the words were going into.
struct AgentTypedTextTests {
    static func read(_ keys: String) -> [AgentPage.Stroke] {
        (try? AgentPage.strokes(keys).get()) ?? []
    }

    @Test func aLineBreakIsTextNotAKey() {
        let typed = Self.read("ab\ncd")
        #expect(typed.map(\.text) == ["a", "b", "\n", "c", "d"])
        #expect(typed.map(\.typesText) == [false, false, true, false, false])
        // A carriage return, a Windows line ending and a tab are text too.
        #expect(Self.read("ab\r\ncd").filter { $0.typesText }.count == 2)
        #expect(Self.read("\t")[0].typesText)
        // Keys stay keys, Return among them: only typed text changes.
        #expect(!Self.read("Enter")[0].typesText)
        #expect(!Self.read("Shift+Enter")[0].typesText)
        #expect(!Self.read("space")[0].typesText)
        #expect(!Self.read("Tab")[0].typesText)
        #expect(Self.read("cat").allSatisfy { !$0.typesText })
    }

    // MARK: - in a page with no window

    @MainActor
    final class Loaded: NSObject, WKNavigationDelegate {
        var done: CheckedContinuation<Void, Never>?
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { done?.resume(); done = nil }
    }

    @MainActor
    static func page() async -> PageView {
        let web = PageView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        let loaded = Loaded()
        web.navigationDelegate = loaded
        await withCheckedContinuation { go in
            loaded.done = go
            web.loadHTMLString(form, baseURL: URL(string: "https://example.test/"))
        }
        _ = loaded
        return web
    }

    /// A message box that sends on Return, as a chat's does, and a box that
    /// sends on Return too, both noting a Return they were sent as a key.
    static let form = """
    <form id=f onsubmit="event.preventDefault(); document.body.dataset.sent = document.getElementById('m').value">
      <textarea id=m></textarea>
    </form>
    <div id=box contenteditable></div>
    <script>
      const m = document.getElementById('m'), box = document.getElementById('box');
      for (const field of [m, box]) {
        field.addEventListener('keydown', e => {
          if (e.key === '\\n' || e.key === '\\r') document.body.dataset.breakKey = 'pressed';
          if (e.key !== 'Enter') return;
          if (field === m) { m.form.requestSubmit(); return; }
          document.body.dataset.richSent = box.innerText;
        });
      }
    </script>
    """

    @MainActor
    static func eval(_ web: WKWebView, _ script: String) async -> Any? {
        try? await web.callAsyncJavaScript(script, contentWorld: .page)
    }

    @MainActor
    static func settle(_ web: WKWebView) async {
        // The keys and the words run in one call; a round trip after it has them done.
        _ = await eval(web, "return 1")
    }

    @Test @MainActor func pressedWordsWithALineBreakWriteTheBreakAndSendNothing() async {
        let web = await Self.page()
        _ = await Self.eval(web, "document.getElementById('m').focus(); return 1")
        #expect(AgentPage.press(web, "line one\nline two") == nil)
        await Self.settle(web)
        #expect(await Self.eval(web, "return document.getElementById('m').value") as? String == "line one\nline two")
        #expect(await Self.eval(web, "return document.body.dataset.sent ?? ''") as? String == "")
        #expect(await Self.eval(web, "return document.body.dataset.breakKey ?? ''") as? String == "")
    }

    @Test @MainActor func typedWordsWithALineBreakWriteTheBreakAndSendNothing() async {
        let web = await Self.page()
        _ = await Self.eval(web, "document.getElementById('m').focus(); return 1")
        AgentPage.insert(web, "line one\nline two")
        await Self.settle(web)
        #expect(await Self.eval(web, "return document.getElementById('m').value") as? String == "line one\nline two")
        #expect(await Self.eval(web, "return document.body.dataset.sent ?? ''") as? String == "")
    }

    @Test @MainActor func aBoxGetsALineBreakRatherThanAReturn() async {
        let web = await Self.page()
        _ = await Self.eval(web, "document.getElementById('box').focus(); return 1")
        AgentPage.insert(web, "line one\nline two")
        await Self.settle(web)
        let html = await Self.eval(web, "return document.getElementById('box').innerHTML") as? String ?? ""
        #expect(html.contains("line one") && html.contains("line two"))
        #expect(html.contains("<br>"))
        // A paragraph is what a Return makes in an editor, and a page that
        // sends on Return reads it as one.
        #expect(!html.contains("<div") && !html.contains("<p>"))
        #expect(await Self.eval(web, "return document.body.dataset.richSent ?? ''") as? String == "")
    }

    @Test @MainActor func returnIsStillAKeyWhenAskedFor() async {
        let web = await Self.page()
        _ = await Self.eval(web, "const m = document.getElementById('m'); m.value = 'sent'; m.focus(); return 1")
        #expect(AgentPage.press(web, "Enter") == nil)
        await Self.settle(web)
        #expect(await Self.eval(web, "return document.body.dataset.sent") as? String == "sent")
    }
}
