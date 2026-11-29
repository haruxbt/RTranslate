(() => {
  if (globalThis.__rTranslateVideoCaptionsV2) return;
  const api = globalThis.browser || globalThis.chrome;
  const tracks = new WeakMap();
  const styledRoots = new WeakSet();
  const captionID = 'rtranslate-caption';
  // Safari lays out the line box using the cue itself, independently of the smaller text span.
  const cueStyle = `
    video::cue(#${captionID}) { line-height: 0.95; white-space: pre; }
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
    let track;
    try {
      track = tracks.get(media) ?? media.addTextTrack('subtitles', 'R翻訳 日本語', 'ja');
      tracks.set(media, track);
      track.mode = 'showing';
    } catch { return; }
    try { styleCaptions(media); } catch { /* Keep the native track if styling is unavailable. */ }
    let stopped = false, timer, cursor = 0, historySession = '', speechCue;
    let followsSpeech = false, lastSpeech = '', emptyPolls = 0;
    const cues = [];
    const measure = media.ownerDocument?.createElement('canvas')?.getContext('2d');
    const segmenter = typeof Intl.Segmenter === 'function' ? new Intl.Segmenter('ja') : null;
    function layout(text) {
      text = text.replace(/\s+/gu, ' ').trim();
      if (!measure) return text;
      // Match the base cue font (5% of the short edge × our 0.6 scale).
      const box = media.getBoundingClientRect();
      const shortEdge = Math.min(box.width, box.height);
      if (!shortEdge) return text;
      measure.font = '100px sans-serif';
      const limit = (box.width / (shortEdge * .03)) * 91;
      const width = measure.measureText(text).width;
      if (width <= limit) return text;
      const characters = Array.from(text);
      const words = segmenter
        ? new Set(Array.from(segmenter.segment(text), token => token.index))
        : new Set();
      let best = -Infinity, cut = 0, offset = 0;
      for (let index = 1; index < characters.length; index++) {
        offset += characters[index - 1].length;
        if (/^[、。！？…）」』,.;!?)]/u.test(characters[index])) continue;
        const left = measure.measureText(text.slice(0, offset)).width;
        const right = measure.measureText(text.slice(offset)).width;
        const cost = Math.max(left, right) + (words.has(offset) ? 0 : 100);
        if (-cost > best) { best = -cost; cut = offset; }
      }
      return cut ? text.slice(0, cut).trimEnd() + '\n' + text.slice(cut).trimStart() : text;
    }
    function makeCue(start, end, text) {
      const cue = new VTTCue(start, end, `<c.${captionID}>${escapeCueText(layout(text))}</c>`);
      cue.id = captionID;
      return cue;
    }
    function clear() {
      if (!followsSpeech) for (const cue of cues) track.removeCue(cue);
      cues.length = 0;
      if (speechCue) track.removeCue(speechCue);
      speechCue = undefined;
      lastSpeech = '';
    }
    function selectSpeech(active) {
      if (active === followsSpeech) return;
      if (active) {
        for (const cue of cues) track.removeCue(cue);
      } else {
        if (speechCue) track.removeCue(speechCue);
        speechCue = undefined;
        lastSpeech = '';
        for (const cue of cues) track.addCue(cue);
      }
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
        if (!followsSpeech) track.addCue(cue);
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
        selectSpeech(reply.voiceEnabled === true && typeof reply.captionSpeech === 'string');
        for (const row of reply.rows ?? []) append(row);
        cursor = reply.cursor ?? cursor;
        if (reply.captionSpeech) emptyPolls = 0;
        else if (speechCue && ++emptyPolls >= 3) {
          track.removeCue(speechCue);
          speechCue = undefined;
          lastSpeech = '';
        }
        if (followsSpeech && reply.captionSpeech && reply.captionSpeech !== lastSpeech) {
          if (speechCue) track.removeCue(speechCue);
          speechCue = makeCue(0, media.currentTime + 3600, reply.captionSpeech);
          track.addCue(speechCue);
          lastSpeech = reply.captionSpeech;
        }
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
      clear();
      track.mode = 'disabled';
    };
  };
})();
