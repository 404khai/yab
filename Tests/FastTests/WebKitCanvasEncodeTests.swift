import AppKit
import Testing
import WebKit
@testable import Fast

/// #910: a page's canvas was drawn, read back pixel for pixel and painted,
/// and still could not be encoded. `toBlob()` called back null,
/// `toDataURL()` answered the bare "data:," and
/// `OffscreenCanvas.convertToBlob()` threw EncodingError, which broke every
/// site that round-trips a picture through a canvas: WhatsApp Web's
/// attachments, croppers, avatars, stickers.
///
/// Encoding is the one canvas step WebKit hands to the system's image
/// encoder (`ImageBuffer::copyNativeImage()` and then ImageIO,
/// `HTMLCanvasElement::toDataURL()`), which is why drawing and
/// `getImageData()` can be right while all three ways out fail. So this test
/// drives the issue's own minimal repro in a real page, and reads a pixel
/// first: real pixels beside a null blob is the encoder, not the drawing.
///
/// It runs twice. WebKit's own configuration is the control, and Yab's own
/// (`Web.configuration`) is what people use. Failing in both says WebKit or
/// this Mac; failing in Yab's alone says Yab's page configuration.
@MainActor @Suite(.serialized)
struct WebKitCanvasEncodeTests {
    private static let drawn = "document.getElementById('drawn')"

    private static let html = """
    <!doctype html><meta charset="utf-8"><title>Canvas</title>
    <canvas id="drawn" width="64" height="64"></canvas>
    """

    /// The issue's repro in one call: a red 64 by 64 canvas, one pixel read
    /// back, then all three ways out of it.
    private static let probe = """
    const canvas = document.getElementById('drawn');
    const context = canvas.getContext('2d');
    context.fillStyle = 'rgb(255, 0, 0)';
    context.fillRect(0, 0, 64, 64);
    const pixel = Array.from(context.getImageData(0, 0, 1, 1).data);
    const dataURL = canvas.toDataURL('image/png');
    const blob = await new Promise(done => { canvas.toBlob(done, 'image/png'); });
    let offscreenSize = -1, offscreenFailure = '';
    try {
        offscreenSize = (await new OffscreenCanvas(64, 64).convertToBlob({ type: 'image/png' })).size;
    } catch (error) {
        offscreenFailure = String(error);
    }
    return { pixel, dataURL, blobSize: blob ? blob.size : -1, offscreenSize, offscreenFailure };
    """

    @Test func webKitsOwnPageEncodesItsCanvas() async throws {
        try await encodes(wearing: WKWebViewConfiguration(), "WebKit's own")
    }

    @Test func yabsPageEncodesItsCanvas() async throws {
        try await encodes(wearing: Web.configuration(shy: true, extensions: false), "Yab's")
    }

    private func encodes(wearing configuration: WKWebViewConfiguration, _ name: String) async throws {
        _ = NSApplication.shared
        let frame = NSRect(x: 0, y: 0, width: 320, height: 240)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let page = PageView(frame: frame, configuration: configuration)
        window.contentView = page
        // Off screen and on the window list: a page in no window is not
        // drawn, and this test is about what a page on screen can do.
        window.setFrameOrigin(NSPoint(x: -30000, y: 0))
        window.orderFront(nil)
        defer { window.close(); page.stopLoading() }

        page.loadHTMLString(Self.html, baseURL: URL(string: "https://canvas.invalid/"))
        for _ in 0..<250 {
            if let drawn = try? await page.run(Self.drawn + " !== null"), drawn as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let answered = try await page.call(Self.probe) as? [String: Any]
        let said = try #require(answered, "\(name) page answered nothing")
        #expect((said["pixel"] as? [Int]) == [255, 0, 0, 255], "\(name) page drew red and read it back")
        let dataURL = said["dataURL"] as? String ?? ""
        #expect(dataURL != "data:,", "\(name) page: toDataURL() gave up")
        #expect(dataURL.hasPrefix("data:image/png;base64,"), "\(name) page: toDataURL() said \(dataURL.prefix(24))")
        #expect(((said["blobSize"] as? Int) ?? -1) > 0, "\(name) page: toBlob() handed back no bytes")
        #expect(((said["offscreenSize"] as? Int) ?? -1) > 0,
                "\(name) page: convertToBlob() failed with \(said["offscreenFailure"] as? String ?? "no error")")
    }
}
