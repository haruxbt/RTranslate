import AppKit
import WebKit

@MainActor
private final class Navigation: NSObject, WKNavigationDelegate {
    var finished = false
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finished = true }
}

@main
struct SlideOverlayWebKitProbe {
    @MainActor
    static func main() async {
        do { try await run() }
        catch { print(error); exit(1) }
    }

    @MainActor
    private static func run() async throws {
        _ = NSApplication.shared
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 900, height: 600))
        let navigation = Navigation()
        view.navigationDelegate = navigation
        let source = try String(contentsOfFile: "SafariExtension/Resources/slide-overlay.js", encoding: .utf8)
        view.loadHTMLString("""
          <!doctype html><style>body{margin:0}video{position:absolute;left:20px;top:10px;width:800px;height:450px;object-fit:contain}</style>
          <video muted></video>
          """, baseURL: nil)
        for _ in 0..<100 where !navigation.finished { try await Task.sleep(for: .milliseconds(30)) }
        precondition(navigation.finished)
        let result = try await view.callAsyncJavaScript("""
          const video = document.querySelector('video');
          // Supply the frame dimensions and the reply, while WebKit itself
          // lays out the video, clips the overlay and renders the shadow DOM.
          Object.defineProperties(video, {
            videoWidth: {value: 1280}, videoHeight: {value: 720}, readyState: {value: 4}
          });
          Object.defineProperty(document, 'hidden', {value: false});
          globalThis.crypto.randomUUID ??= () => 'test-epoch';
          CanvasRenderingContext2D.prototype.drawImage = function() {};
          let shadow;
          const attachShadow = Element.prototype.attachShadow;
          Element.prototype.attachShadow = function(options) {
            shadow = attachShadow.call(this, options);
            return shadow;
          };
          const english = 'Agenda';
          const japanese = '議題';
          window.browser = {runtime: {sendMessage: async () => ({
            ok: true, blocks: [{text: japanese, x: .05, y: .20, width: .14, height: .05}]
          })}};
          \(source)
          const stop = window.__rTranslateSlideOverlay(video, 'test-session');
          const host = document.querySelector('html > div[lang=ja]');
          const assertGeometry = (element, expected) => {
            const rect = element.getBoundingClientRect();
            const actual = [rect.left, rect.top, rect.width, rect.height];
            if (actual.some((value, i) => Math.abs(value - expected[i]) > 1)) {
              throw Error('Expected geometry ' + expected + ' but saw ' + actual);
            }
          };
          await new Promise(resolve => setTimeout(resolve, 30));
          if (!shadow?.firstElementChild) throw Error('No translated blocks arrived');
          if (getComputedStyle(host).display !== 'block') throw Error('Slide overlay does not render as a block');
          assertGeometry(host, [20, 10, 800, 450]);
          const block = shadow.firstElementChild;
          if (block.textContent !== japanese) throw Error('Japanese text missing for ' + english);
          const bounds = block.getBoundingClientRect();
          assertGeometry(block, [60, 100, 112, bounds.height]);
          if (bounds.height <= 0) throw Error('Japanese text has no painted area');
          video.style.left = '40px';
          window.dispatchEvent(new Event('scroll'));
          assertGeometry(host, [40, 10, 800, 450]);
          Object.defineProperty(video, 'webkitPresentationMode', {value: 'fullscreen'});
          video.dispatchEvent(new Event('webkitpresentationmodechanged'));
          if (getComputedStyle(host).display !== 'none') throw Error('Overlay remains visible in fullscreen');
          stop();
          if (host.isConnected) throw Error('Overlay remains mounted after switching off');
          return 'PASS: Japanese overlay has visible video-aligned geometry in WebKit, follows movement, and clears.';
        """, arguments: [:], in: nil, contentWorld: .page)
        print(result ?? "No result")
    }
}
