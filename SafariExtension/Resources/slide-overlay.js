(() => {
  if (globalThis.__rTranslateSlideOverlay) return;
  const api = globalThis.browser || globalThis.chrome;

  globalThis.__rTranslateSlideOverlay = (video, session) => {
    const doc = video.ownerDocument;
    const frame = doc.defaultView;
    if (!video.videoWidth || !video.videoHeight || video.mediaKeys) {
      throw new Error('映像を取得できません。動画を再生してから試してください。');
    }
    const canvas = doc.createElement('canvas');
    const context = canvas.getContext('2d');
    if (!context) throw new Error('スライド画像を読み取れません。');

    const epoch = crypto.randomUUID();
    const startingSource = video.currentSrc;
    let captureVideo = video;
    let captureHost, first;

    function snapshot() {
      const scale = Math.min(1, 760 / Math.max(captureVideo.videoWidth, captureVideo.videoHeight));
      canvas.width = Math.max(1, Math.round(captureVideo.videoWidth * scale));
      canvas.height = Math.max(1, Math.round(captureVideo.videoHeight * scale));
      context.drawImage(captureVideo, 0, 0, canvas.width, canvas.height);
      for (const quality of [.7, .52, .35]) {
        const url = canvas.toDataURL('image/jpeg', quality);
        if (url.startsWith('data:image/jpeg;base64,') && url.length <= 44_000) return url.slice(23);
      }
      throw new Error('スライド画像が大きすぎます。');
    }

    try { first = snapshot(); }
    catch (error) {
      if (error.name !== 'SecurityError' || !/^https?:\/\//i.test(startingSource)) {
        throw new Error('Safariでこの動画のスライド画像を読み取れません。');
      }
      // Get a single frame from the same source using the browser's normal
      // anonymous CORS request. Do not reload or change the user's player.
      captureVideo = doc.createElement('video');
      captureVideo.crossOrigin = 'anonymous';
      captureVideo.muted = true;
      captureVideo.playsInline = true;
      captureVideo.preload = 'metadata';
      captureVideo.style.cssText = 'width:1px;height:1px;opacity:.001';
      captureHost = doc.createElement('div');
      captureHost.style.cssText = 'position:fixed;inset:0 auto auto 0;pointer-events:none';
      captureHost.attachShadow({mode:'closed'}).append(captureVideo);
      doc.documentElement.append(captureHost);
      captureVideo.src = startingSource;
    }

    function waitForFrame() {
      if (captureVideo === video) return Promise.resolve(true);
      const time = video.currentTime;
      if (captureVideo.error) return Promise.reject(new Error('配信元からスライド画像を取得できません。'));
      if (captureVideo.readyState < 1) return Promise.resolve(false);
      if (Math.abs(captureVideo.currentTime - time) <= 0.05 && captureVideo.readyState >= 2 && !captureVideo.seeking) {
        return Promise.resolve(true);
      }
      return new Promise((resolve, reject) => {
        let deadline;
        const finish = (ready) => {
          clearTimeout(deadline);
          captureVideo.removeEventListener('seeked', done);
          captureVideo.removeEventListener('error', failed);
          ready instanceof Error ? reject(ready) : resolve(ready);
        };
        const done = () => finish(captureVideo.readyState >= 2 && Math.abs(captureVideo.currentTime - video.currentTime) <= 2);
        const failed = () => finish(new Error('配信元からスライド画像を取得できません。'));
        captureVideo.addEventListener('seeked', done);
        captureVideo.addEventListener('error', failed);
        deadline = setTimeout(() => finish(false), 4000);
        captureVideo.currentTime = time;
      });
    }
    const host = doc.createElement('div');
    host.style.cssText = 'all:initial!important;position:fixed!important;display:none!important;pointer-events:none!important;z-index:2147483644!important;overflow:hidden!important';
    host.setAttribute('lang', 'ja');
    const shadow = host.attachShadow({mode:'closed'});
    doc.documentElement.append(host);
    let waitStart = performance.now();
    let blocks = [], stopped = false, timer, intersectionVisible = true;

    const segmenter = typeof Intl.Segmenter === 'function' ? new Intl.Segmenter('ja') : null;
    const particles = new Set(['は', 'が', 'を', 'に', 'へ', 'で', 'と', 'も', 'の']);
    function appendText(element, text) {
      // Natural width is preferred. These break points are used only near
      // the edge of the video, after punctuation, spaces or Japanese particles.
      for (const {segment} of segmenter?.segment(text) ?? [{segment:text}]) {
        element.append(doc.createTextNode(segment));
        if (particles.has(segment) || /[、。，；!?！？\s]$/.test(segment)) {
          element.append(doc.createElement('wbr'));
        }
      }
    }

    function render() {
      const rect = video.getBoundingClientRect();
      const native = doc.fullscreenElement || doc.webkitFullscreenElement ||
        video.webkitDisplayingFullscreen || ['fullscreen','picture-in-picture'].includes(video.webkitPresentationMode);
      if (!blocks.length || !intersectionVisible || !rect.width || !rect.height || native) {
        host.style.setProperty('display', 'none', 'important');
        return;
      }
      const style = frame.getComputedStyle(video);
      const naturalWidth = video.videoWidth, naturalHeight = video.videoHeight;
      let width = rect.width, height = rect.height;
      if (style.objectFit !== 'fill') {
        const sx = width / naturalWidth, sy = height / naturalHeight;
        let scale = style.objectFit === 'cover' ? Math.max(sx, sy) : Math.min(sx, sy);
        if (style.objectFit === 'none') scale = 1;
        if (style.objectFit === 'scale-down') scale = Math.min(1, scale);
        width = naturalWidth * scale; height = naturalHeight * scale;
      }
      const axes = style.objectPosition.split(' ');
      const offset = (axis, remaining) => {
        if (axis?.endsWith('px')) return Number.parseFloat(axis);
        return remaining * (axis?.endsWith('%') ? Number.parseFloat(axis) / 100 : .5);
      };
      const x = offset(axes[0], rect.width - width), y = offset(axes[1], rect.height - height);
      // Match the importance of the host reset or the player geometry is lost.
      host.style.setProperty('left', rect.left + 'px', 'important');
      host.style.setProperty('top', rect.top + 'px', 'important');
      host.style.setProperty('width', rect.width + 'px', 'important');
      host.style.setProperty('height', rect.height + 'px', 'important');
      host.style.setProperty('display', 'block', 'important');
      shadow.replaceChildren(...blocks.map(block => {
        const element = doc.createElement('span');
        const text = block.text.replace(/\s+/gu, ' ').trim();
        const left = x + width * block.x;
        const available = Math.max(0, rect.width - left - 2);
        element.title = text;
        element.style.cssText = 'position:absolute;display:block;box-sizing:border-box;padding:0 2px;' +
          'width:max-content;white-space:normal;word-break:keep-all;overflow-wrap:anywhere;' +
          'font:600 14px/1.13 system-ui,sans-serif;color:#181a22;background:#fff;border-radius:2px;';
        // The height of a source line determines type size, even for a heading
        // made from multiple lines. Source width only determines what to cover.
        const sourceLine = block.lineHeight > 0 && block.lineHeight <= block.height ? block.lineHeight : block.height;
        const fontSize = Math.max(8, Math.round(height * sourceLine / 2) * 2);
        Object.assign(element.style, {left:left+'px',top:y+height*block.y+'px',fontSize:fontSize+'px',
          minWidth:Math.min(width * block.width + 2, available)+'px',maxWidth:available+'px',
          minHeight:height*block.height+'px'});
        appendText(element, text);
        return element;
      }));
    }

    function valid(block) {
      return block && typeof block.text === 'string' && block.text.length > 0 &&
        [block.x,block.y,block.width,block.height].every(n => Number.isFinite(n) && n >= 0 && n <= 1);
    }

    async function poll() {
      if (stopped) return;
      try {
        if (!video.isConnected || video.currentSrc !== startingSource) { stop(); return; }
        if (video.readyState >= 2 && intersectionVisible && !doc.hidden) {
          if (!await waitForFrame()) {
            if (!stopped && performance.now()-waitStart>12000) {
              await api.runtime.sendMessage({type:'captureSlideStatus',session,message:'スライド画像の取得を待っています。'});
            }
            return;
          }
          if (stopped) return;
          waitStart = performance.now();
          const response = await api.runtime.sendMessage({type:'captureSlide',session,epoch,jpeg:first ?? snapshot()});
          first = null;
          if (!stopped && response?.ok && Array.isArray(response.blocks)) {
            blocks = response.blocks.filter(valid);
            render();
          }
        }
      } catch (error) {
        // Report frame capture errors independently from speech translation.
        if (!stopped) api.runtime.sendMessage({type:'captureSlideStatus',session,message:
          error.name==='SecurityError' ? '配信元がスライド画像の取得を許可していません。' : 'スライド画像を取得できません。'}).catch(()=>{});
      }
      finally { if (!stopped) timer = setTimeout(poll, 1800); }
    }

    const events = ['fullscreenchange','webkitfullscreenchange','webkitpresentationmodechanged','loadedmetadata'];
    for (const name of events) video.addEventListener(name, render);
    doc.addEventListener('fullscreenchange', render);
    frame.addEventListener('resize', render);
    frame.addEventListener('scroll', render, {capture:true,passive:true});
    const resize = typeof ResizeObserver === 'function' ? new ResizeObserver(render) : null;
    resize?.observe(video);
    const intersection = typeof IntersectionObserver === 'function' ? new IntersectionObserver(([entry]) => {
      intersectionVisible = entry.isIntersecting;
      render();
    }) : null;
    intersection?.observe(video);

    function stop() {
      if (stopped) return;
      stopped = true;
      api.runtime.sendMessage({type:'captureSlideStop',session,epoch}).catch(()=>{});
      clearTimeout(timer);
      for (const name of events) video.removeEventListener(name, render);
      doc.removeEventListener('fullscreenchange', render);
      frame.removeEventListener('resize', render);
      frame.removeEventListener('scroll', render, true);
      resize?.disconnect();
      intersection?.disconnect();
      if (captureHost) {
        captureVideo.removeAttribute('src');
        captureVideo.load();
        captureHost.remove();
      }
      host.remove();
    }

    void poll();
    return stop;
  };
})();
