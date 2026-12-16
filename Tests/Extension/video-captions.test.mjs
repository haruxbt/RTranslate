import test from 'node:test';
import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';
import vm from 'node:vm';

const source = await readFile(new URL('../../SafariExtension/Resources/video-captions.js', import.meta.url), 'utf8');

test('Japanese cues are ready before playback and removed when the capture ends', async () => {
  const cues = [];
  const calls = [];
  const cueEvents = new Map();
  const trackEvents = new Map();
  const english = {kind: 'captions', mode: 'showing'};
  const track = {
    mode: 'disabled',
    get activeCues() { return this.mode === 'disabled' ? null : cues.filter(cue => cue.startTime <= 5 && cue.endTime > 5); },
    addCue(cue) { cues.push(cue); },
    removeCue(cue) { cues.splice(cues.indexOf(cue), 1); },
    addEventListener(name, handler) { cueEvents.set(name, handler); },
    removeEventListener(name) { cueEvents.delete(name); }
  };
  const root = {adoptedStyleSheets:[]};
  const elements = new Map(), hostElements = [], documentEvents = new Map();
  const createElement = tag => {
    if (tag === 'canvas') return {getContext: () => ({
      measureText: text => ({width: Array.from(text).length * 100})
    })};
    return {
      tag, attributes: new Map(), children: [],
      style: {setProperty(key, value) { this[key] = value; }},
      setAttribute(key, value) { this.attributes.set(key, value); },
      attachShadow() {
        const shadow = createElement('shadow');
        elements.set(this.id, shadow);
        return shadow;
      },
      append(...children) { this.children.push(...children); },
      focus() {},
      replaceChildren(...children) { this.children = children; },
      remove() { hostElements.splice(hostElements.indexOf(this), 1); }
    };
  };
  const ownerDocument = {
    defaultView: {innerHeight:720, addEventListener() {}, removeEventListener() {}},
    documentElement: {append(child) { hostElements.push(child); }},
    addEventListener(name, handler) { documentEvents.set(name, handler); },
    removeEventListener(name) { documentEvents.delete(name); },
    createElement
  };
  const textTracks = [english, {kind: 'metadata', mode: 'showing'}];
  textTracks.addEventListener = (name, handler) => trackEvents.set(name, handler);
  textTracks.removeEventListener = name => trackEvents.delete(name);
  const selectedVideo = {
    getRootNode: () => root,
    ownerDocument,
    getBoundingClientRect: () => ({width:1280,height:720,left:0,bottom:720}),
    tagName: 'VIDEO', currentTime: 5, textTracks,
    addEventListener() {},
    removeEventListener() {},
    addTextTrack(kind, label, language) {
      assert.equal(kind, 'subtitles');
      assert.equal(language, 'ja');
      textTracks.push(track);
      return track;
    }
  };
  let poll;
  let resolveReply;
  const context = {
    CSSStyleSheet: class {
      replaceSync(text) { this.text = text; }
    },
    VTTCue: class {
      constructor(startTime, endTime, text) { Object.assign(this, {startTime, endTime, text}); }
    },
    browser: {runtime: {sendMessage(request) {
      calls.push(request);
      return new Promise(resolve => { resolveReply = resolve; });
    }}},
    setTimeout(callback) { poll = callback; return 1; },
    clearTimeout() {}
  };
  vm.runInNewContext(source, context);

  const stop = context.__rTranslateVideoCaptionsV2(selectedVideo, 'capture');
  assert.equal(track.mode, 'showing');
  assert.equal(english.mode, 'disabled');
  const [cc, captionChoices] = elements.get(undefined).children;
  assert.equal(cc.textContent, 'CC');
  assert.equal(captionChoices.hidden, true);
  cc.onclick();
  assert.deepEqual(captionChoices.children.map(option => option.textContent), ['字幕オフ', 'R翻訳 日本語', '動画の字幕']);
  captionChoices.value = '1';
  captionChoices.onchange();
  assert.equal(track.mode, 'disabled');
  assert.equal(english.mode, 'showing');
  cc.onclick();
  captionChoices.value = '0';
  captionChoices.onchange();
  assert.equal(track.mode, 'showing');
  assert.match(root.adoptedStyleSheets[0].text, /video::cue\(#rtranslate-caption\) \{ line-height: 1\.1; white-space: pre-line;/);
  assert.match(root.adoptedStyleSheets[0].text, /video::cue\(\.rtranslate-caption\) \{ font-size: 0\.6em; \}/);
  const host = hostElements[0];
  const [overlay] = elements.get(host.id).children;
  assert.match(overlay.style.cssText, /gap:\.2em;padding:\.2em 1em/);
  assert.match(overlay.style.cssText, /text-align:left/);
  assert.match(overlay.style.cssText, /background:rgba\(0,0,0,\.86\)/);
  resolveReply({ok:true, historySession:'live', cursor:2, rows:[
    {mediaStart:12, mediaEnd:12.5, japanese:'最初の字幕 <A>'},
    {mediaStart:13, mediaEnd:15, japanese:'次の字幕'}
  ]});
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(selectedVideo.currentTime, 5);
  assert.deepEqual(cues, []);
  const setFullscreen = (value) => {
    ownerDocument.fullscreenElement = value ? selectedVideo : null;
    documentEvents.get('fullscreenchange')();
  };
  setFullscreen(true);
  assert.ok(cues.every(cue => cue.id === 'rtranslate-caption'));
  for (const cue of cues) {
    assert.equal(cue.size, 80);
    assert.equal(cue.position, 10);
    assert.equal(cue.align, 'left');
    assert.equal(cue.line, 98);
    assert.equal(cue.lineAlign, 'end');
    assert.equal(cue.snapToLines, false);
  }
  assert.deepEqual(cues.map(cue => [cue.startTime, cue.endTime, cue.text]), [
    [12, 13, '<c.rtranslate-caption>　最初の字幕 &lt;A&gt;</c>'], [13, 15, '<c.rtranslate-caption>　次の字幕</c>']
  ]);

  const updateSpeech = async (voiceEnabled, captionSpeech) => {
    const pendingReply = poll();
    resolveReply({ok:true, historySession:'live', cursor:2, rows:[], voiceEnabled, captionSpeech});
    await pendingReply;
  };
  await updateSpeech(true, '');
  assert.deepEqual(cues, []);
  await updateSpeech(true, '準備済みの前半');
  assert.equal(cues.length, 1);
  setFullscreen(false);
  assert.deepEqual(cues, []);

  assert.equal(host.style.width, '1024px');
  assert.equal(host.style.bottom, '14.4px');
  assert.ok(Math.abs(parseFloat(overlay.style.fontSize) - 30.24) < .001);
  assert.deepEqual(Array.from(overlay.children, child => child.textContent), ['準備済みの前半']);
  setFullscreen(true);
  await updateSpeech(true, '準備済みの後半');
  assert.equal(cues.length, 1);
  assert.match(cues[0].text, /準備済みの後半/);
  const longCaptions = [
    'その結果、集計表にはサンプル環境で実行した操作が正確に反映されなくなっているという状態が続いています。',
    'さて、品質管理の手順を数年かけて改善するため、担当部署では新しい作業票を共通サービスとして導入しました。',
    'また、記録をすぐに参照できるようになり、別チームでも現在の手順と判断に必要な資料を把握できるようになりました。',
    'いいですね。ただ、組織全体で承認手順を改善するためには、まだ数か月にわたり取り組むべき課題があります。'
  ];
  for (const text of longCaptions) {
    await updateSpeech(true, text);
    const caption = cues[0].text.replace(/<[^>]*>/g, '');
    const lines = caption.split('\n');
    assert.equal(lines.length, 2);
    assert.ok(lines.every(line => line.startsWith('　') && Array.from(line.trim()).length <= 30));
    assert.equal(lines.map(line => line.trim()).join(''), text);
  }
  const first = '資料をすべて担当者へ送付しました。';
  const second = '回答では利用日時と連絡先を丁寧に説明しました。';
  await updateSpeech(true, first + second);
  const bySentence = cues[0].text.replace(/<[^>]*>/g, '').split('\n');
  assert.deepEqual(bySentence, ['　' + first, '　' + second]);
  setFullscreen(false);
  assert.deepEqual(cues, []);
  assert.deepEqual(Array.from(overlay.children, child => child.textContent), [first, second]);
  assert.equal(host.style.bottom, '14.4px');
  ownerDocument.fullscreenElement = selectedVideo;
  documentEvents.get('fullscreenchange')();
  assert.equal(track.mode, 'showing');
  assert.equal(host.style.display, 'none');
  ownerDocument.fullscreenElement = null;
  documentEvents.get('fullscreenchange')();
  assert.equal(track.mode, 'showing');
  assert.equal(host.style.display, 'block');
  english.mode = 'showing';
  trackEvents.get('change')();
  assert.equal(track.mode, 'disabled');
  assert.equal(english.mode, 'showing');
  assert.equal(host.style.display, 'none');
  await updateSpeech(true, '英語字幕を選んだ後の日本語');
  assert.equal(host.style.display, 'none');
  english.mode = 'disabled';
  trackEvents.get('change')();
  ownerDocument.fullscreenElement = selectedVideo;
  documentEvents.get('fullscreenchange')();
  ownerDocument.fullscreenElement = null;
  documentEvents.get('fullscreenchange')();
  assert.equal(track.mode, 'disabled');
  assert.equal(host.style.display, 'none');
  track.mode = 'showing';
  trackEvents.get('change')();
  assert.equal(host.style.display, 'block');
  assert.equal(overlay.children[0].textContent, '英語字幕を選んだ後の日本語');
  await updateSpeech(true, '追加の資料を整理したあと、担当の部署へ提出して連絡します。');
  assert.equal(overlay.children.length, 1);
  assert.deepEqual(cues, []);
  setFullscreen(true);
  assert.doesNotMatch(cues[0].text, /\n/);
  await updateSpeech(false, '');
  assert.equal(cues.length, 2);
  const pending = poll();
  assert.equal(calls.at(-1).cursor, 2);
  assert.equal(calls.at(-1).historySession, 'live');
  track.mode = 'disabled';
  trackEvents.get('change')();
  stop();
  resolveReply({ok:true, historySession:'live', cursor:3, rows:[{mediaStart:16,mediaEnd:18,japanese:'停止後'}]});
  await pending;
  assert.equal(track.mode, 'disabled');
  assert.equal(hostElements.length, 0);
  assert.equal(cueEvents.size, 0);
  assert.equal(trackEvents.size, 0);
  assert.deepEqual(cues, []);
  const stopAgain = context.__rTranslateVideoCaptionsV2(selectedVideo, 'second capture');
  assert.equal(track.mode, 'showing');
  stopAgain();
});
