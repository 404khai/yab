import AppKit
import Foundation
import Network
import Testing
import WebKit
@testable import Fast

/// Issue #192: an extension whose manifest declared large content script
/// files started nothing, and its row said only "It didn't start", with
/// nothing in the log. The reporter narrowed it to the total size of the
/// files a manifest declares, whatever their content: 600 KB of JavaScript
/// comments and 600 KB of CSS both failed, three 200 KB files failed too,
/// the same scripts registered at runtime ran, and the same extension ran
/// in a plain WKWebExtension host.
///
/// Yab's catalog check counts the scripts a manifest declares and never
/// their bytes (WebKitIPCBoundary.validateExtensions): sources cross as
/// WebKit's own shared-memory attachments, not in a message Yab sends, so
/// the inline payload budget is not theirs to spend. These tests keep that
/// true at the level the issue saw it, the extension actually starting and
/// its content script running on a page, and keep a refusal from being
/// silent when a catalog does pass the count.
@MainActor
@Suite(.serialized)
struct ExtensionContentSizeTests {
    private static let id = "yabcontentsizetestaaaaaaaaaaaaaaaa"

    /// The reporter's own folder: tiny.js, then whatever else the test
    /// declares beside it.
    private func folder(js: [String: String], css: [String: String] = [:], groups: Int = 1) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("yab-content-size-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var group: [String: Any] = ["matches": ["http://127.0.0.1/*"], "js": js.keys.sorted(), "run_at": "document_start"]
        if !css.isEmpty { group["css"] = css.keys.sorted() }
        let manifest: [String: Any] = ["manifest_version": 3, "name": "Large content script", "version": "1.0",
                                       "content_scripts": Array(repeating: group, count: groups)]
        try JSONSerialization.data(withJSONObject: manifest).write(to: folder.appendingPathComponent("manifest.json"))
        for (name, source) in js.merging(css) { a, _ in a } {
            try source.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        return folder
    }

    /// The reporter's pad.js: 600,000 bytes of comments.
    private static let pad = Array(repeating: "// " + String(repeating: "x", count: 77) + "\n", count: 7500).joined()
    /// 558,000 bytes of CSS comments, and one rule to read off the page.
    private static let styles = Array(repeating: "/* " + String(repeating: "x", count: 60) + " */\n", count: 9000).joined()
        + "body { background-color: rgb(1, 2, 3) }"
    private static let tiny = "document.documentElement.setAttribute('data-repro', '1')\n"

    /// What Yab does at load: the shim, the catalog check, then WebKit.
    private func start(_ folder: URL) async throws -> (WKWebExtensionController, WKWebExtensionContext) {
        try ExtensionShims.prepare(folder, fresh: true)
        try WebKitIPCBoundary.validateExtensions(at: [folder])
        let found = try await WKWebExtension(resourceBaseURL: folder)
        let context = WKWebExtensionContext(for: found)
        context.uniqueIdentifier = Self.id
        for permission in found.requestedPermissions { context.setPermissionStatus(.grantedExplicitly, for: permission) }
        context.setPermissionStatus(.grantedExplicitly, for: WKWebExtension.MatchPattern.allURLs())
        let controller = TestExtensions.controller()
        try controller.load(context)
        return (controller, context)
    }

    /// A page from a server on 127.0.0.1, and what its content scripts set.
    private func runs(_ controller: WKWebExtensionController, server: LargeContentServer) async throws -> (String?, String?) {
        let configuration = try #require(controller.configuration.webViewConfiguration)
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 240), configuration: configuration)
        defer { web.stopLoading() }
        web.load(URLRequest(url: server.page))
        var repro: String?
        var background: String?
        for _ in 0..<200 {
            if repro == nil, let said = (try? await web.evaluateJavaScript("document.documentElement.getAttribute('data-repro')")) as? String {
                repro = said
            }
            if background == nil, let said = (try? await web.evaluateJavaScript("getComputedStyle(document.body).backgroundColor")) as? String {
                background = said
            }
            if repro != nil, background != nil { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        return (repro, background)
    }

    @Test func a600KBJavaScriptContentScriptStartsAndRuns() async throws {
        _ = NSApplication.shared
        let folder = try folder(js: ["tiny.js": Self.tiny, "pad.js": Self.pad])
        let server = try LargeContentServer()
        defer {
            server.stop()
            try? FileManager.default.removeItem(at: folder)
        }
        let (controller, context) = try await start(folder)
        defer { try? controller.unload(context) }
        let (repro, _) = try await runs(controller, server: server)
        #expect(repro == "1")
    }

    @Test func a600KBStylesheetContentScriptStartsAndRuns() async throws {
        _ = NSApplication.shared
        let folder = try folder(js: ["tiny.js": Self.tiny], css: ["pad.css": Self.styles])
        let server = try LargeContentServer()
        defer {
            server.stop()
            try? FileManager.default.removeItem(at: folder)
        }
        let (controller, context) = try await start(folder)
        defer { try? controller.unload(context) }
        let (repro, background) = try await runs(controller, server: server)
        #expect(repro == "1")
        #expect(background == "rgb(1, 2, 3)")
    }

    @Test func theSame600KBInThree200KBFilesStartsAndRuns() async throws {
        _ = NSApplication.shared
        // The reporter's third finding: the limit follows the total, not a
        // file, so splitting it changes nothing.
        let pad = String(repeating: "// " + String(repeating: "x", count: 65) + "\n", count: 3000)
        let folder = try folder(js: ["tiny.js": Self.tiny, "a.js": pad, "b.js": pad, "c.js": pad])
        let server = try LargeContentServer()
        defer {
            server.stop()
            try? FileManager.default.removeItem(at: folder)
        }
        let (controller, context) = try await start(folder)
        defer { try? controller.unload(context) }
        let (repro, _) = try await runs(controller, server: server)
        #expect(repro == "1")
    }

    @Test func aRefusedCatalogSaysWhyItWasRefused() throws {
        // Past the script count, the one budget a catalog still has: the
        // refusal has to be readable, since it reaches a row's note and the
        // unified log (Extensions.Refused).
        let folder = try folder(js: ["tiny.js": Self.tiny], groups: WebKitIPCBoundary.scriptLimit + 1)
        defer { try? FileManager.default.removeItem(at: folder) }
        do {
            try WebKitIPCBoundary.validateExtensions(at: [folder])
            Issue.record("a catalog past the script count was admitted")
        } catch {
            #expect(WebKitIPCBoundary.reason(of: error) == "Its content scripts pass WebKit's limit for all extensions")
        }
    }
}

/// One page over 127.0.0.1, so a content script matches a real navigation.
private final class LargeContentServer: @unchecked Sendable {
    private let listener: NWListener
    private(set) var port: UInt16 = 0

    var page: URL { URL(string: "http://127.0.0.1:\(port)/page")! }

    init() throws {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: params)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in if case .ready = state { ready.signal() } }
        listener.newConnectionHandler = { connection in Self.serve(connection) }
        listener.start(queue: .global())
        _ = ready.wait(timeout: .now() + 5)
        port = listener.port?.rawValue ?? 0
    }

    func stop() { listener.cancel() }

    private static func serve(_ connection: NWConnection) {
        connection.start(queue: .global())
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
            let head = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let body = head.hasPrefix("GET /page") ? Data("<!doctype html><body>Large content script</body>".utf8) : Data()
            let reply = Data("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n".utf8) + body
            connection.send(content: reply, completion: .contentProcessed { _ in connection.cancel() })
        }
    }
}
