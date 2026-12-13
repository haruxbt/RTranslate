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

    function snapshot() {
      const scale = Math.min(1, 760 / Math.max(video.videoWidth, video.videoHeight));
      canvas.width = Math.max(1, Math.round(video.videoWidth * scale));
      canvas.height = Math.max(1, Math.round(video.videoHeight * scale));
      context.drawImage(video, 0, 0, canvas.width, canvas.height);
      for (const quality of [.7, .52, .35]) {
        const url = canvas.toDataURL('image/jpeg', quality);
        if (url.startsWith('data:image/jpeg;base64,') && url.length <= 44_000) return url.slice(23);
      }
      throw new Error('スライド画像が大きすぎます。');
    }
    let first;
    try { first = snapshot(); }
    catch { throw new Error('Safariがこのプレーヤーの映像読み取りを許可していません。'); }

    const host = doc.createElement('div');
    host.style.cssText = 'all:initial!important;position:fixed!important;display:none;pointer-events:none!important;z-index:2147483644!important;overflow:hidden!important';
    host.setAttribute('lang', 'ja');
    const shadow = host.attachShadow({mode:'closed'});
    doc.documentElement.append(host);
    const epoch = crypto.randomUUID();
    const startingSource = video.currentSrc;
    let blocks = [], stopped = false, timer, intersectionVisible = true;

    function render() {
      const rect = video.getBoundingClientRect();
      const native = doc.fullscreenElement || doc.webkitFullscreenElement ||
        video.webkitDisplayingFullscreen || ['fullscreen','picture-in-picture'].includes(video.webkitPresentationMode);
      if (!blocks.length || !intersectionVisible || !rect.width || !rect.height || native) {
        host.style.display = 'none';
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
      Object.assign(host.style, {display:'block',left:rect.left+'px',top:rect.top+'px',width:rect.width+'px',height:rect.height+'px'});
      shadow.replaceChildren(...blocks.map(block => {
        const element = doc.createElement('span');
        element.textContent = block.text;
        element.title = block.text;
        element.style.cssText = 'position:absolute;display:block;box-sizing:border-box;padding:0 2px;white-space:normal;overflow-wrap:anywhere;' +
          'font:600 14px/1.13 system-ui,sans-serif;color:#181a22;background:rgba(255,255,255,.96);border-radius:2px;';
        const sizeForBox = width * block.width / Math.max(1, Array.from(block.text).length);
        const fontSize = Math.max(10, Math.min(32, height * block.height * .86, Math.max(12, sizeForBox * 1.7)));
        Object.assign(element.style, {left:x+width*block.x+'px',top:y+height*block.y+'px',
          width:width*block.width+'px',fontSize:fontSize+'px',maxHeight:Math.max(2.3*fontSize,height*block.height)+'px',overflow:'hidden'});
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
          const response = await api.runtime.sendMessage({type:'captureSlide',session,epoch,jpeg:first ?? snapshot()});
          first = null;
          if (!stopped && response?.ok) {
            blocks = (response.blocks ?? []).filter(valid);
            render();
          }
        }
      } catch { /* Frame capture must not interrupt speech. */ }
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
      host.remove();
    }

    void poll();
    return stop;
  };
})();
