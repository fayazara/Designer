import AppKit
import WebKit
import Testing

@MainActor
final class SVGReader: NSObject, WKNavigationDelegate {
    private var loaded = false

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loaded = true
    }

    func render(_ data: Data, size: CGSize) async throws -> CGImage {
        let view = WKWebView(frame: CGRect(origin: .zero, size: size))
        view.navigationDelegate = self
        view.load(data, mimeType: "image/svg+xml", characterEncodingName: "UTF-8",
                  baseURL: URL(string: "about:blank")!)
        let deadline = ContinuousClock.now + .seconds(10)
        while !loaded && .now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(loaded, "WebKit timed out loading SVG")
        let image = try await view.takeSnapshot(configuration: nil)
        return try #require(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
    }
}
