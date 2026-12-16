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
          <div id="player"><video muted></video></div>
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
            const root = attachShadow.call(this, options);
            if (this.lang === 'ja') shadow = root;
            return root;
          };
          const english = 'Agenda';
          const japanese = 'アジェンダ';
          const heading = 'AIがサイバーセキュリティを根底から変えた';
          window.browser = {runtime: {sendMessage: async () => ({
            ok: true, blocks: [
              {text: japanese, x: .05, y: .20, width: .04, height: .025},
              {text: heading, x: .05, y: .36, width: .34, height: .13, lineHeight: .05},
              {text: 'この訳文は長くてもカードの内側だけに表示します。'.repeat(10),
                x: .10, y: .60, width: .18, height: .06,
                box: {left:.08, top:.58, right:.34, bottom:.79}},
              {text: '右のカード', x: .40, y: .60, width: .12, height: .06,
                box: {left:.38, top:.58, right:.66, bottom:.79}}

            ]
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
          const title = shadow.children[1];
          if (bounds.left !== 60 || bounds.top !== 100 || bounds.width <= 32) {
            throw Error('Agenda must extend past the original English width');
          }
          const bodySize = Number.parseFloat(getComputedStyle(block).fontSize);
          const titleSize = Number.parseFloat(getComputedStyle(title).fontSize);
          if (titleSize < bodySize * 1.7 || titleSize > bodySize * 2.3) {
            throw Error('A multi-line source must use its individual line height');
          }
          if (title.textContent !== heading) throw Error('The heading is incomplete');
          const line = docLine(title);
          if (line.getBoundingClientRect().height > docLine(block).getBoundingClientRect().height * titleSize/bodySize * 1.5) {
            throw Error('Japanese heading wrapped inside the English width');
          }
          function docLine(element) {
            const range = document.createRange();
            range.selectNodeContents(element);
            return range;
          }
          const leftCard = shadow.children[2];
          const rightCard = shadow.children[3];
          const leftBounds = leftCard.getBoundingClientRect();
          const rightBounds = rightCard.getBoundingClientRect();
          if (leftBounds.right > 20 + 800 * .34 || leftBounds.bottom > 10 + 450 * .79 ||
              leftBounds.right >= rightBounds.left) {
            throw Error('Translation crossed a card boundary');
          }
          if (leftCard.scrollHeight <= leftCard.clientHeight) throw Error('Card overflow case was not exercised');
          video.style.left = '40px';
          window.dispatchEvent(new Event('scroll'));
          assertGeometry(host, [40, 10, 800, 450]);
          const player = document.getElementById('player');
          Object.defineProperty(document, 'fullscreenElement', {configurable:true,value:player});
          document.dispatchEvent(new Event('fullscreenchange'));
          if (host.parentNode !== player || getComputedStyle(host).display !== 'block') {
            throw Error('Overlay was not moved inside the fullscreen player');
          }
          Object.defineProperty(document, 'fullscreenElement', {configurable:true,value:null});
          document.dispatchEvent(new Event('fullscreenchange'));
          if (host.parentNode !== document.documentElement) throw Error('Overlay did not return on exit');
          Object.defineProperty(video, 'webkitPresentationMode', {value: 'fullscreen'});
          video.dispatchEvent(new Event('webkitpresentationmodechanged'));
          if (getComputedStyle(host).display !== 'none') throw Error('Overlay remained visible in native video-only fullscreen');
          stop();
          if (host.isConnected) throw Error('Overlay remains mounted after switching off');
          return 'PASS: Japanese overlay has visible video-aligned geometry in WebKit, follows movement, and clears.';
        """, arguments: [:], in: nil, contentWorld: .page)
        print(result ?? "No result")
    }
}
