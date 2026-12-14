import test from 'node:test';
import assert from 'node:assert/strict';
import vm from 'node:vm';
import fs from 'node:fs/promises';

const source = await fs.readFile(new URL('../../SafariExtension/Resources/slide-overlay.js', import.meta.url), 'utf8');

function fixture({readable = true} = {}) {
  let host;
  let timer;
  let created = 0;
  const requests = [];
  const events = new Map();
  const document = {
    defaultView: {
      getComputedStyle: () => ({objectFit:'contain',objectPosition:'50% 50%'}),
      addEventListener(name, handler) { events.set(name, handler); },
      removeEventListener(name) { events.delete(name); }
    },
    addEventListener() {},
    removeEventListener() {},
    createTextNode: text => ({textContent:text}),
    documentElement: {append(element) { host = element; created++; }},
    createElement(tag) {
      return tag === 'canvas' ? {
        getContext: () => ({drawImage() {}}),
        toDataURL() {
          if (!readable) throw new Error('tainted canvas');
          return 'data:image/jpeg;base64,YWJj';
        }
      } : {
        append(node) { this.textContent = (this.textContent ?? '') + (node.textContent ?? ''); },
        style:{setProperty(name, value) { this[name] = value; }}, setAttribute() {}, remove() { this.removed = true; },
        attachShadow() { this.shadow = {replaceChildren(...children) { this.children = children; }}; return this.shadow; }
      };
    }
  };
  const video = {
    ownerDocument: document, currentSrc:'https://example.test/sample.mp4', videoWidth:1280, videoHeight:720,
    isConnected:true, readyState:4,
    addEventListener() {}, removeEventListener() {},
    getBoundingClientRect: () => ({left:20,top:10,width:800,height:600})
  };
  const sandbox = vm.createContext({
    crypto: {randomUUID: () => 'uuid'}, performance,
    browser: {runtime: {async sendMessage(message) {
      requests.push(message);
      return {ok:true,blocks:[{text:'スライドの訳',x:.25,y:.20,width:.5,height:.1}]};
    }}},
    setTimeout(callback) { timer = callback; return 1; }, clearTimeout() { timer = undefined; }
  });
  vm.runInContext(source,sandbox);
  return {start: () => sandbox.__rTranslateSlideOverlay(video,'session'), video, requests, events,
    get host() { return host; }, get created() { return created; }, get timer() { return timer; }};
}

test('video-relative OCR boxes align within letterboxed playback and clear on stop', async () => {
  const app = fixture();
  const stop = app.start();
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(app.requests.length,1);
  assert.equal(app.requests[0].jpeg,'YWJj');
  assert.equal(app.requests[0].session,'session');
  assert.equal(app.host.style.left,'20px');
  assert.equal(app.host.style.top,'10px');
  const [block] = app.host.shadow.children;
  assert.equal(block.style.left,'200px');
  assert.equal(block.style.top,'165px');
  assert.equal(block.textContent,'スライドの訳');
  app.video.webkitPresentationMode='fullscreen';
  app.events.get('resize')();
  assert.equal(app.host.style.display,'none');
  stop();
  assert.equal(app.host.removed,true);
  assert.equal(app.timer,undefined);
});

test('a restricted frame fails before creating an overlay or transmitting an image', () => {
  const app = fixture({readable:false});
  assert.throws(app.start,/スライド画像を読み取れません/);
  assert.equal(app.created,0);
  assert.equal(app.requests.length,0);
});
