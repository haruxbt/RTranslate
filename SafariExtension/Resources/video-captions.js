(() => {
  if (globalThis.__rTranslateVideoCaptionsV2) return;
  const api = globalThis.browser || globalThis.chrome;
  const tracks = new WeakMap();
  const styledRoots = new WeakSet();
  const captionID = 'rtranslate-caption';
  const captionWidth = 80;
  const lineLimit = 30;
  const inlineFontScale = 0.042;
  // Safari lays out the line box using the cue itself, independently of the smaller text span.
  const cueStyle = `
    video::cue(#${captionID}) { line-height: 1.1; white-space: pre-line; background-color: rgba(0, 0, 0, 0.86); }
    video::cue(.${captionID}) { font-size: 0.6em; }
  `;

  function styleCaptions(media) {
    const root = media.getRootNode();
    if (styledRoots.has(root)) return;
    try {
      const sheet = new CSSStyleSheet();
      sheet.replaceSync(cueStyle);
      root.adoptedStyleSheets = [...root.adoptedStyleSheets, sheet];
    } catch {
      const style = media.ownerDocument.createElement('style');
      style.textContent = cueStyle;
      (root.head ?? root).append(style);
    }
    styledRoots.add(root);
  }
  const escapeCueText = text => text.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');

  globalThis.__rTranslateVideoCaptionsV2 = (media, session) => {
    if (media.tagName !== 'VIDEO' || !media.addTextTrack || typeof VTTCue === 'undefined') return;
    const textTracks = media.textTracks;
    let track;
    const otherTracks = () => Array.from(textTracks ?? []).filter(other =>
      other !== track && (other.kind === 'subtitles' || other.kind === 'captions'));
    const otherCaptionsShowing = () => otherTracks().some(other => other.mode === 'showing');
    const originalTracks = otherTracks().filter(other => other.mode === 'showing');
    try {
      track = tracks.get(media) ?? media.addTextTrack('subtitles', 'R翻訳 日本語', 'ja');
      tracks.set(media, track);
      for (const other of originalTracks) if (other !== track) other.mode = 'disabled';
      track.mode = 'showing';
    } catch { return; }
    let inlineAvailable = true;
    try { styleCaptions(media); } catch { inlineAvailable = false; }
    const document = media.ownerDocument;
    const sources = new WeakMap();
    const frame = document.defaultView;
    const overlay = document.createElement('div');
    overlay.id = 'rtranslate-caption-overlay';
    overlay.style.cssText = 'all:initial!important;position:fixed!important;z-index:2147483646!important;pointer-events:none!important';
    overlay.setAttribute('lang', 'ja');
    const box = document.createElement('div');
    box.style.cssText = 'display:grid;gap:.2em;padding:.2em 1em;box-sizing:border-box;width:100%;' +
      'color:white;background:rgba(0,0,0,.86);text-align:left;line-height:1.1;font-weight:400;' +
      'font-family:sans-serif;text-shadow:0 1px 2px #000;white-space:pre';
    const shadow = overlay.attachShadow({mode:'closed'});
    shadow.append(box);
    document.documentElement.append(overlay);

    // A site may hide its own CC menu if it has no supplied caption tracks.
    const controls = document.createElement('div');
    controls.style.cssText = 'all:initial!important;position:fixed!important;z-index:2147483647!important;display:none!important';
    const controlShadow = controls.attachShadow({mode:'closed'});
    const cc = document.createElement('button');
    cc.type = 'button';
    cc.textContent = 'CC';
    cc.setAttribute('aria-label', '字幕設定');
    cc.setAttribute('aria-expanded', 'false');
    cc.style.cssText = 'font:600 12px system-ui;color:white;background:#20242b;border:1px solid #aaa;border-radius:5px;padding:4px 8px;cursor:pointer';
    const choices = document.createElement('select');
    choices.setAttribute('aria-label', '字幕トラック');
    choices.hidden = true;
    choices.onchange = () => {
      const available = [track, ...otherTracks()];
      for (const [index, item] of available.entries()) {
        item.mode = String(index) === choices.value ? 'showing' : 'disabled';
      }
      closeChoices();
      render();
    };
    function closeChoices() {
      choices.hidden = true;
      cc.setAttribute('aria-expanded', 'false');
    }
    cc.onclick = () => {
      if (!choices.hidden) { closeChoices(); return; }
      const available = [track, ...otherTracks()];
      const off = document.createElement('option');
      off.value = '-1';
      off.textContent = '字幕オフ';
      choices.replaceChildren(off, ...available.map((item, index) => {
        const option = document.createElement('option');
        option.value = String(index);
        option.textContent = item === track ? 'R翻訳 日本語' : item.label || item.language || '動画の字幕';
        return option;
      }));
      choices.value = String(available.findIndex(item => item.mode === 'showing'));
      choices.hidden = false;
      cc.setAttribute('aria-expanded', 'true');
      choices.focus();
    };
    controlShadow.append(cc, choices);
    document.documentElement.append(controls);

    let stopped = false, timer, cursor = 0, historySession = '', speechCue;
    let lastPaint = '', lastGeometry = '', pageVisible = true;
    let followsSpeech = false, lastSpeech = '', emptyPolls = 0;
    const cues = [];
    const attachedCues = new Set();

    function applyNativeCues(enabled) {
      // An empty selected track is still a CC menu choice. Leaving text cues
      // attached inline lets built-in and custom players draw a second copy.
      const wanted = enabled ? (followsSpeech ? (speechCue ? [speechCue] : []) : cues) : [];
      const set = new Set(wanted);
      for (const cue of attachedCues) {
        if (!set.has(cue)) { track.removeCue(cue); attachedCues.delete(cue); }
      }
      for (const cue of wanted) {
        if (!attachedCues.has(cue)) { track.addCue(cue); attachedCues.add(cue); }
      }
    }
    const measure = media.ownerDocument?.createElement('canvas')?.getContext('2d');
    const wordSegmenter = typeof Intl.Segmenter === 'function' ? new Intl.Segmenter('ja') : null;
    const characterSegmenter = typeof Intl.Segmenter === 'function' ? new Intl.Segmenter('ja', {granularity:'grapheme'}) : null;
    const particles = new Set(['は', 'が', 'を', 'に', 'へ', 'で', 'と', 'も', 'から', 'まで']);
    const joinedWords = new Set(['の', 'て', 'いる', 'ます', 'です', 'する', 'こと', 'はず', 'べき', 'よう', ...particles]);

    function layout(text, available = Infinity) {
      text = text.replace(/\s+/gu, ' ').trim();
      const characters = characterSegmenter
        ? Array.from(characterSegmenter.segment(text), ({segment}) => segment)
        : Array.from(text);
      if (measure) measure.font = '100px sans-serif';
      const width = line => measure?.measureText(line).width ?? 0;
      if (characters.length <= lineLimit && width(text) <= available) return [text];
      const tokensBefore = new Map(), tokensAfter = new Map();
      for (const token of wordSegmenter?.segment(text) ?? []) {
        if (!token.isWordLike) continue;
        tokensBefore.set(token.index + token.segment.length, token.segment);
        tokensAfter.set(token.index, token.segment);
      }
      let best = -Infinity, offset = 0;
      let lines = characters.length <= lineLimit ? [text] : [
        characters.slice(0, lineLimit).join('').trimEnd(),
        characters.slice(lineLimit).join('').trimStart()
      ];
      for (let index = 1; index < characters.length; index++) {
        offset += characters[index - 1].length;
        if (index > lineLimit || characters.length - index > lineLimit) continue;
        const left = text.slice(0, offset).trimEnd(), right = text.slice(offset).trimStart();
        if (/^[、。！？…）」』,.;!?)]/u.test(right) || /[「『（(]$/u.test(left)) continue;
        const before = tokensBefore.get(offset), after = tokensAfter.get(offset);
        const boundary = /[。！？!?][」』）)】”]*$/u.test(left) ? 4
          : /[、，；;][」』）)】”]*$/u.test(left) ? 3
          : (after && !joinedWords.has(after) && particles.has(before)) || characters[index - 1].trim() === '' ? 2
          : before && after && !joinedWords.has(after) ? 1 : 0;
        const leftWidth = width(left), rightWidth = width(right);
        const fits = Math.max(leftWidth, rightWidth) <= available;
        const score = (fits ? 1000 : 0) + boundary * 100 + index;
        if (score > best) { best = score; lines = [left, right]; }
      }
      return lines;
    }

    function makeCue(start, end, text) {
      const content = layout(text).map(line => '\u3000' + line).join('\n');
      const cue = new VTTCue(start, end, `<c.${captionID}>${escapeCueText(content)}</c>`);
      sources.set(cue, text);
      cue.id = captionID;
      cue.size = captionWidth;
      cue.position = (100 - captionWidth) / 2;
      cue.positionAlign = 'line-left';
      cue.align = 'left';
      cue.snapToLines = false;
      cue.line = 98;
      cue.lineAlign = 'end';
      return cue;
    }

    function render() {
      if (stopped) return;
      const presentation = media.webkitPresentationMode;
      let fullscreen = document.fullscreenElement || document.webkitFullscreenElement;
      while (fullscreen?.shadowRoot?.fullscreenElement) fullscreen = fullscreen.shadowRoot.fullscreenElement;
      const container = fullscreen && fullscreen !== media && fullscreen.contains?.(media) ? fullscreen : null;
      const native = !container && Boolean(fullscreen || media.webkitDisplayingFullscreen ||
        presentation === 'fullscreen' || presentation === 'picture-in-picture');
      const parent = container || document.documentElement;
      for (const host of [overlay, controls]) if (host.parentNode && host.parentNode !== parent) parent.append(host);
      const otherShowing = otherCaptionsShowing();
      if (otherShowing && track.mode === 'showing') track.mode = 'disabled';
      const selected = track.mode === 'showing';
      applyNativeCues(selected && (native || !inlineAvailable));
      const time = media.currentTime;
      const active = followsSpeech ? speechCue : cues.find(cue => cue.startTime <= time && time < cue.endTime);
      const text = sources.get(active) || '';
      const video = media.getBoundingClientRect();
      const showControls = !native && pageVisible && video.width > 0 && video.height > 0;
      controls.style.setProperty('display', showControls ? 'block' : 'none', 'important');
      controls.style.setProperty('top', Math.max(0, (video.top ?? 0) + 8) + 'px', 'important');
      controls.style.setProperty('right', Math.max(8, (frame.innerWidth ?? video.width) - (video.right ?? video.width) + 8) + 'px', 'important');
      if (!text || native || !inlineAvailable || !selected || !pageVisible || !video.width || !video.height) {
        overlay.style.setProperty('display', 'none', 'important');
        return;
      }
      const width = video.width * captionWidth / 100;
      const fontsize = Math.min(video.width, video.height) * inlineFontScale;
      const geometry = [video.left + (video.width - width) / 2, frame.innerHeight - video.bottom + video.height * .02, width];
      const position = geometry.join(',');
      if (position !== lastGeometry) {
        lastGeometry = position;
        overlay.style.setProperty('left', geometry[0] + 'px', 'important');
        overlay.style.setProperty('bottom', geometry[1] + 'px', 'important');
        overlay.style.setProperty('width', width + 'px', 'important');
      }
      const paint = [text, width, fontsize].join('\0');
      if (paint !== lastPaint) {
        lastPaint = paint;
        const lines = layout(text, width / fontsize * 100 - 200);
        const longest = measure ? Math.max(...lines.map(line => measure.measureText(line).width)) : 0;
        box.style.fontSize = Math.min(fontsize, width / (longest / 100 + 2)) + 'px';
        box.replaceChildren(...lines.map(line => {
          const element = document.createElement('div');
          element.textContent = line;
          return element;
        }));
      }
      overlay.style.setProperty('display', 'block', 'important');
    }
    const mediaEvents = ['fullscreenchange', 'webkitpresentationmodechanged', 'webkitbeginfullscreen', 'webkitendfullscreen', 'timeupdate', 'seeked'];
    const windowEvents = ['scroll', 'resize'];
    const resize = typeof ResizeObserver === 'function' ? new ResizeObserver(render) : null;
    const intersection = typeof IntersectionObserver === 'function' ? new IntersectionObserver(([entry]) => {
      pageVisible = entry.isIntersecting;
      render();
    }) : null;
    track.addEventListener('cuechange', render);
    const trackEvents = ['change', 'addtrack', 'removetrack'];
    for (const event of trackEvents) textTracks?.addEventListener(event, render);
    for (const event of mediaEvents) media.addEventListener(event, render);
    for (const event of windowEvents) frame.addEventListener(event, render, {capture:true,passive:true});
    document.addEventListener('fullscreenchange', render);
    resize?.observe(media);
    intersection?.observe(media);
    render();

    function clear() {
      applyNativeCues(false);
      cues.length = 0;
      speechCue = undefined;
      lastSpeech = '';
    }
    function selectSpeech(active) {
      if (active === followsSpeech) return;
      speechCue = undefined;
      lastSpeech = '';
      emptyPolls = 0;
      followsSpeech = active;
    }
    function append(row) {
      const start = row.mediaStart, end = row.mediaEnd;
      if (!Number.isFinite(start) || start < 0 || !Number.isFinite(end) || end <= start ||
          typeof row.japanese !== 'string' || !row.japanese.trim()) return;
      const pages = row.captionPages?.filter(page => typeof page === 'string' && page.trim()) || [];
      if (!pages.length) pages.push(row.japanese);
      const until = Math.max(end, start + 1.5);
      const weights = pages.map(page => Array.from(page).length);
      const duration = (until - start) / weights.reduce((sum, weight) => sum + weight, 0);
      const previous = cues.at(-1);
      let at = previous ? Math.max(start, previous.startTime + .05) : start;
      for (let index = 0; index < pages.length; index++) {
        const next = at + duration * weights[index];
        if (cues.at(-1)?.endTime > at) cues.at(-1).endTime = at;
        const cue = makeCue(at, next, pages[index]);
        cues.push(cue);
        at = next;
      }
    }
    async function poll() {
      try {
        const reply = await api.runtime.sendMessage({type:'captureCaptions',session,cursor,historySession});
        if (stopped || !reply?.ok) return;
        if (reply.historySession !== historySession) {
          clear();
          historySession = reply.historySession;
        }
        const spoken = reply.captionSpeech;
        selectSpeech(reply.voiceEnabled === true && typeof spoken === 'string');
        for (const row of reply.rows ?? []) append(row);
        cursor = reply.cursor ?? cursor;
        if (spoken) emptyPolls = 0;
        else if (speechCue && ++emptyPolls >= 3) {
          speechCue = undefined;
          lastSpeech = '';
        }
        if (followsSpeech && spoken && spoken !== lastSpeech) {
          speechCue = makeCue(0, media.currentTime + 3600, spoken);
          lastSpeech = spoken;
        }
        render();
      } catch {
        // The caption track can outlive a transient connection failure.
      } finally {
        if (!stopped) timer = setTimeout(poll, followsSpeech ? 250 : 500);
      }
    }
    void poll();
    return () => {
      stopped = true;
      clearTimeout(timer);
      const restoreOriginal = track.mode === 'showing';
      clear();
      track.mode = 'disabled';
      if (restoreOriginal) for (const other of originalTracks) if (other !== track) other.mode = 'showing';
      track.removeEventListener('cuechange', render);
      for (const event of trackEvents) textTracks?.removeEventListener(event, render);
      for (const event of mediaEvents) media.removeEventListener(event, render);
      for (const event of windowEvents) frame.removeEventListener(event, render, true);
      document.removeEventListener('fullscreenchange', render);
      resize?.disconnect();
      intersection?.disconnect();
      overlay.remove();
      controls.remove();
    };
  };
})();
