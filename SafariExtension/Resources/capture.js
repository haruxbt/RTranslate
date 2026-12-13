(() => {
  if (typeof globalThis.__rTranslateCaptureControlV5==='function') return;
  const api=globalThis.browser || globalThis.chrome;
  const graphs=new WeakMap(); let current=null, pendingActivation=null, pendingSession=null, preparingSession=null, generation=0;
  function stop() {
    generation++;
    preparingSession=null;
    pendingActivation?.();
    if (!current) return;
    current.stopped=true;
    current.stopHeartbeat?.();
    current.stopCaptions?.();
    current.stopSlides?.();
    current.capture?.stop();
    if(current.processor){
      current.processor.port.postMessage({stop:true});
      current.processor.port.onmessage=null;current.processor.port.close();current.processor.onprocessorerror=null;
      current.graph.source.disconnect(current.processor);current.processor.disconnect();
    }
    current=null;
    // Keep original playback connected. Never close its audio context on stop.
  }
  async function resumeContext(context,session,reload=null) {
    if(context.state==='running'&&!reload)return;
    let timer;
    if(!reload) {
      try { await Promise.race([context.resume(),new Promise(resolve=>{timer=setTimeout(resolve,500);})]); }
      catch {} finally { clearTimeout(timer); }
      if(context.state==='running')return;
    }
    await new Promise((resolve,reject)=>{
      const host=document.createElement('div'),shadow=host.attachShadow({mode:'closed'});
      host.style.cssText='position:fixed;top:18px;left:50%;transform:translateX(-50%);z-index:2147483647';
      const button=document.createElement('button');
      button.textContent=reload?'音声を接続（動画を再読み込み）':'音声を接続して翻訳する';
      button.style.cssText='font:16px system-ui;padding:14px 20px;background:#2458ce;color:white;border:2px solid white;border-radius:12px;box-shadow:0 4px 20px #0005;cursor:pointer';
      shadow.append(button);document.documentElement.append(host);
      let settled=false;
      const finish=error=>{if(settled)return;settled=true;clearTimeout(timer);host.remove();pendingActivation=null;pendingSession=null;error?reject(error):resolve();};
      pendingSession=session;
      pendingActivation=()=>finish(new Error('音声接続を取り消しました'));
      timer=setTimeout(()=>finish(new Error('ページの「音声を接続して翻訳する」を押してから再試行してください')),45000);
      button.onclick=event=>{
        if(!event.isTrusted)return;
        // Call synchronously in the page's trusted click, before any await.
        const resumed=context.resume();
        Promise.all([resumed,reload?reload():Promise.resolve()]).then(()=>{if(context.state==='running')finish();else finish(new Error('Safariが音声接続を許可しませんでした'));},finish);
      };
      api.runtime.sendMessage({type:'captureAwaitGesture',session,reload:Boolean(reload)}).catch(()=>{});
    });
  }
  async function needsCORSReload(media) {
    if(media.mediaKeys)throw new Error('保護された動画は、この方式で音声取得できません。');
    const url=media.currentSrc?new URL(media.currentSrc,location.href):null;
    if(!url || !['http:','https:'].includes(url.protocol) || url.origin===location.origin || media.crossOrigin)return false;
    // The browser must accept the server's CORS policy. Never proxy media or
    // disable origin checks. HEAD reads no media body and sends no credentials.
    const controller=new AbortController(),timer=setTimeout(()=>controller.abort(),6000);
    try {
      const response=await fetch(url.href,{method:'HEAD',mode:'cors',credentials:'omit',cache:'no-store',signal:controller.signal});
      if(!response.ok || !['cors','basic'].includes(response.type))throw new Error('cors');
      return true;
    }catch {
      throw new Error('配信元の音声アクセス許可を確認できませんでした。この動画は現在のSafari拡張方式では取得できません。');
    }finally{clearTimeout(timer);}
  }
  async function reloadWithCORS(media,active) {
    const original=media.getAttribute('crossorigin'),time=media.currentTime,playing=!media.paused;
    async function load() {
      const loaded=new Promise((resolve,reject)=>{
        let timer;
        const cleanup=()=>{clearTimeout(timer);media.removeEventListener('loadedmetadata',done);media.removeEventListener('error',error);};
        const done=()=>{cleanup();resolve();},error=()=>{cleanup();reject(new Error('動画を読み込めません'));};
        media.addEventListener('loadedmetadata',done);media.addEventListener('error',error);
        timer=setTimeout(error,8000);
      });
      media.load();
      // Request play while still inside the trusted click; metadata is awaited
      // afterwards. Paused media stays paused.
      const played=playing?media.play().then(()=>null,error=>error):Promise.resolve(null);
      await loaded;
      if(Number.isFinite(time))media.currentTime=time;
      const error=await played;if(error)throw error;
    }
    try {
      if(!active())throw new Error('音声接続を取り消しました');
      media.crossOrigin='anonymous';await load();
      if(!active())throw new Error('音声接続を取り消しました');
    }catch(error){
      if(original===null)media.removeAttribute('crossorigin');else media.setAttribute('crossorigin',original);
      try{await load();}catch{}
      throw new Error('音声用の読み込みに失敗したため元の設定へ戻しました。必要なら動画を再生し直してください。');
    }
  }
  function resampler(rate) {
    let samples=[], position=0; const ticks=Math.round(rate);
    return input=>{
      samples.push(...input); const out=[];
      while(position+ticks<=samples.length*16000){
        const begin=position/16000, end=(position+ticks)/16000; let total=0;
        for(let i=Math.floor(begin);i<Math.ceil(end);i++)total+=samples[i]*Math.max(0,Math.min(i+1,end)-Math.max(i,begin));
        out.push(total*16000/ticks); position+=ticks;
      }
      const used=Math.floor(position/16000);samples.splice(0,used);position-=used*16000;return out;
    };
  }
  function makePCMRun(session) {
    const run={session,stopped:false,queue:[],buffer:[],sequence:0,sending:false,sourceSequence:0};current=run;
    let convert,rate,mediaStart;
    run.canAcceptAudio=()=>run.queue.length<8;
    async function fail(error){
      if(run.stopped)return;stop();
      try{await api.runtime.sendMessage({type:'captureError',session:run.session,error});}catch{}
    }
    async function sendInput(message) {
      const attempts=7;
      let response;
      for(let attempt=0;attempt<attempts&&!run.stopped;attempt++){
        try {
          response=await api.runtime.sendMessage({session:run.session,...message});
          if(response?.ok)return;
          if(response?.error&&!response.retryable)break;
        }catch{}
        if(attempt+1<attempts)await new Promise(resolve=>setTimeout(resolve,Math.min(1600,200*2**attempt)));
      }
      if(!run.stopped)throw new Error(response?.error || '音声をMacへ送れませんでした。');
    }
    async function drain(){
      if(run.sending||run.inputEnded)return;run.sending=true;
      try{
        while(run.queue.length&&!run.stopped){
          await sendInput({type:'pcm',...run.queue[0]});
          run.queue.shift();
        }
        if(run.finishing&&!run.stopped){
          await sendInput({type:'captureInputEnded',nextSequence:run.sequence});
          run.inputEnded=true;
        }
      }catch(error){await fail(error.message);}finally{run.sending=false;}
    }
    function queuePacket(chunk) {
      const bytes=new Uint8Array(16000), view=new DataView(bytes.buffer);
      chunk.forEach((sample,i)=>{const v=Math.max(-1,Math.min(1,sample));view.setInt16(i*2,Math.round(v*(v<0?32768:32767)),true);});
      let binary='';for(const byte of bytes)binary+=String.fromCharCode(byte);
      run.queue.push({sequence:run.sequence,pcm:btoa(binary),...(Number.isFinite(mediaStart)&&run.sequence===0?{mediaStart}:{})});
      run.sequence++;
    }
    run.fail=fail;
    run.pushPCM=(mono,sampleRate,start)=>{
      if(run.stopped||run.finishing)return;
      if(rate&&rate!==sampleRate){fail('音声形式が変わりました。翻訳を再開してください。');return;}
      if(!convert){rate=sampleRate;convert=resampler(rate);mediaStart=start;}
      run.buffer.push(...convert(mono));
      while(run.buffer.length>=8000)queuePacket(run.buffer.splice(0,8000));
      // Half-second packets: absorb brief bridge stalls without dropping or reordering audio.
      if(run.queue.length>16){fail('音声の転送が8秒分以上滞ったため停止しました。翻訳を開始し直してください。');return;}
      drain();
    };
    run.finishInput=()=>{
      if(run.stopped||run.finishing)return;
      run.finishing=true;
      if(run.buffer.length)queuePacket(run.buffer.splice(0));
      drain();
    };
    return run;
  }
  function monitorPlayback(run,media,lookahead=false) {
    let sending=false, pending=false, serial=0, waiting=false, lastBeat=-Infinity, waitingAt=0;
    async function beat(){
      if(run.stopped)return;
      if(sending){pending=true;return;}
      sending=true;
      try{
        const paused=Boolean(media.paused||media.ended||(lookahead&&(media.seeking||waiting||media.readyState<3)));
        const clock=lookahead?{serial:serial++,position:media.currentTime}:undefined;
        if(lookahead)lastBeat=performance.now();
        const reply=await api.runtime.sendMessage({type:'captureHeartbeat',session:run.session,paused,ended:Boolean(media.ended),...(clock?{clock}:{})});
        if(reply?.ok===false&&reply.error&&!reply.retryable&&!run.stopped)run.fail(reply.error);
      }catch{
        // PCM can still be arriving during a brief messaging interruption.
      }finally{
        sending=false;
        if(pending){pending=false;void beat();}
      }
    }
    const handlers=new Map(['play','pause'].map(name=>[name,beat]));
    handlers.set('ended',()=>{void beat();run.onEnded?.();});
    if(lookahead){
      handlers.set('timeupdate',()=>{
        const resumed=waiting&&!media.seeking&&media.readyState>=3&&media.currentTime>waitingAt;
        if(resumed)waiting=false;
        if(resumed||performance.now()-lastBeat>=450)void beat();
      });
      const wait=()=>{waiting=true;waitingAt=media.currentTime;void beat();};
      handlers.set('waiting',wait);
      handlers.set('playing',()=>{waiting=false;void beat();});
      handlers.set('seeking',wait);
    }
    for(const [name,handler] of handlers)media.addEventListener(name,handler);
    const timer=setInterval(beat,lookahead?500:2000);
    run.stopHeartbeat=()=>{clearInterval(timer);for(const [name,handler] of handlers)media.removeEventListener(name,handler);};
    beat();
  }
  async function start(request) {
    stop(); const token=generation;preparingSession=request.session;
    const media=(globalThis.__rTranslateMedia?.() || [...document.querySelectorAll('video,audio')])[request.index];
    if(!media)throw new Error('対象の動画が変わりました。もう一度開始してください。');
    const sourceURL=media.currentSrc?new URL(media.currentSrc,location.href):null;
    if(sourceURL&&/\.m3u8$/i.test(sourceURL.pathname)){
      if(media.mediaKeys)throw new Error('保護された動画は取得できません。');
      const lookahead=request.lookahead===true;
      const run=makePCMRun(request.session);
      run.media=media;
      monitorPlayback(run,media,lookahead);
      const {createHLSCapture}=await import(api.runtime.getURL('hls-decoder.mjs'));
      if(token!==generation)throw new Error('音声取得を取り消しました');
      const capture=await createHLSCapture({media,url:sourceURL.href,Hls:globalThis.Hls,onBlock:run.pushPCM,
        onError:run.fail,onEnd:run.finishInput,lookahead:lookahead?60:0,canAcceptAudio:run.canAcceptAudio,
        isActive:()=>token===generation&&!run.stopped});
      if(token!==generation){capture.stop();throw new Error('音声取得を取り消しました');}
      run.capture=capture;
      if(request.captions){
        run.stopCaptions=globalThis.__rTranslateVideoCaptionsV2?.(media,request.session);
      }
      return {ok:true};
    }

    if(request.lookahead)throw new Error('対象の動画の配信形式が変わりました。もう一度翻訳を開始してください。');
    let graph=graphs.get(media);
    if(!graph){
      const reload=await needsCORSReload(media);
      if(token!==generation)throw new Error('音声接続を取り消しました');
      const context=new AudioContext();
      let stage='再生の開始';
      try {
        // Resume before changing the media route: a denied autoplay request must
        // never leave the original video connected to a suspended context.
        await resumeContext(context,request.session,reload?()=>reloadWithCORS(media,()=>token===generation):null);
        if(token!==generation)throw new Error('音声接続を取り消しました');
        stage='音声処理の読み込み';
        if(!context.audioWorklet || typeof AudioWorkletNode==='undefined')throw new Error('AudioWorklet is unavailable');
        // Load a declared extension resource; blob origins in an isolated content
        // world need not match the AudioContext's document origin in Safari.
        await context.audioWorklet.addModule(api.runtime.getURL('audio-worklet.js'));
        if(token!==generation)throw new Error('音声接続を取り消しました');
        stage='動画との接続';
        const source=context.createMediaElementSource(media); source.connect(context.destination);
        graph={context,source}; graphs.set(media,graph);
      }catch(error){await context.close();throw new Error('音声処理を準備できません（'+stage+' / '+String(error?.name || 'Error')+': '+String(error?.message || error).slice(0,180)+'）。');}
    }
    await resumeContext(graph.context,request.session);
    if(token!==generation)throw new Error('音声接続を取り消しました');
    if(graph.context.state!=='running')throw new Error('動画を再生してから、もう一度翻訳開始を押してください。');
    const processor=new AudioWorkletNode(graph.context,'webinar-pcm-collector',{numberOfInputs:1,numberOfOutputs:1,outputChannelCount:[1]});
    const run=makePCMRun(request.session);run.media=media;run.graph=graph;run.processor=processor;
    run.onEnded=()=>processor.port.postMessage({finish:true});
    monitorPlayback(run,media);
    processor.onprocessorerror=()=>run.fail('タブの音声処理でエラーが発生したため停止しました。');
    processor.port.onmessage=event=>{
      if(run.stopped)return;
      const block=event.data;
      if(block.ended){run.finishInput();return;}
      if(block.sequence!==run.sourceSequence++ || !(block.samples instanceof Float32Array) ||
          (block.partial ? block.samples.length<=0 || block.samples.length>=4096 : block.samples.length!==4096)) {
        run.fail('タブの音声データに欠落を検出したため停止しました。'); return;
      }
      if(!block.partial&&graph.context.currentTime-block.frameEnd/graph.context.sampleRate>8) {
        run.fail('タブの音声処理が8秒以上遅れたため停止しました。'); return;
      }
      run.pushPCM(block.samples,graph.context.sampleRate);
    };
    graph.source.connect(processor);processor.connect(graph.context.destination);
    if(request.captions)run.stopCaptions=globalThis.__rTranslateVideoCaptionsV2?.(media,request.session);
    if(media.ended)run.onEnded();
    return {ok:true};
  }
  globalThis.__rTranslateCaptureControlV5=request=>{
    if(request.type==='captureStart') {
      // Acknowledge synchronously in the selected frame. Audio readiness may
      // require a page click and is reported separately for this session.
      start(request).then(()=>{if(preparingSession===request.session)preparingSession=null;return api.runtime.sendMessage({type:'captureReady',session:request.session});},
        error=>{if(current?.session===request.session||preparingSession===request.session)stop();return api.runtime.sendMessage({type:'captureError',session:request.session,error:error.message});}).catch(()=>{});
      return {ok:true,preparing:true};
    }
    if(request.type==='slideToggle') {
      if(!current || current.session!==request.session || !current.media || current.media.tagName!=='VIDEO')
        return {ok:false,error:'動画の翻訳を開始してください。'};
      if(!request.enabled) {
        current.stopSlides?.(); current.stopSlides=null;
        return {ok:true,slides:false};
      }
      if (current.stopSlides) return {ok:true,slides:true};
      try {
        current.stopSlides=globalThis.__rTranslateSlideOverlay(current.media,request.session);
        return {ok:true,slides:true};
      } catch(error) { return {ok:false,error:error.message}; }
    }
    if(request.type==='captureStop'){if(current?.session===request.session || pendingSession===request.session || preparingSession===request.session)stop();return {ok:true};}
  };
  addEventListener('pagehide',stop);
})();
