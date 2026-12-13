import {NATIVE_APP, DEFAULT_SPEED, webURL, settings} from './protocol.mjs';
const api = globalThis.browser || globalThis.chrome;
let pageReader = null, pageStarting = false;
let active = null, lastTarget = null, message = '', starting = false, controlError = '', storageNotice = '';
// Safari can reject extension storage after an OS upgrade. Never delete it to recover:
// playback settings and history already belong to the native app; session state can stay in RAM.
async function stored(operation, fallback) {
  let timer;
  try {
    return await Promise.race([operation(), new Promise((_,reject)=>{timer=setTimeout(()=>reject(Error('storage timeout')),2500);})]);
  } catch {
    storageNotice='Safariの状態保存が使えないため、この起動中だけの状態で動作します。設定と履歴はMacアプリに保存します。Safariの再起動をお試しください。';
    return fallback;
  } finally { clearTimeout(timer); }
}
const readStore=keys=>stored(()=>api.storage.local.get(keys),{});
const writeStore=value=>stored(()=>api.storage.local.set(value),undefined);
const restored = readStore(['activeSession','lastTarget','settings','pacePolicy','pageReader']).then(async data => {
  pageReader=data.pageReader || null;active=data.activeSession || null;lastTarget=data.lastTarget || null;
  if(data.pacePolicy!==3)await writeStore({pacePolicy:3,settings:settings({...data.settings,volume:data.settings?.volume ?? 60,speaker:data.settings?.speaker ?? 2})});
});
async function save() { await writeStore({activeSession:active,lastTarget}); }
async function native(command, payload = {}) {
  let result;
  try { result = await api.runtime.sendNativeMessage(NATIVE_APP, {command, ...payload, client:"safari-extension"}); }
  catch {
    throw Object.assign(new Error('Mac側のR翻訳と拡張の連携を確認してください。'), {retryable:true});
  }
  if (!result?.ok) throw Object.assign(new Error(result?.error || 'Macとの接続に失敗しました。'),
    {retryable:result?.retryable === true || result == null});
  return result;
}
async function currentTab() {
  const [tab] = await api.tabs.query({active:true,currentWindow:true});
  if (!tab || !webURL(tab.url)) throw new Error('対象のウェブページを開いてください。');
  return tab;
}
let profileCache={tabID:null,at:0,value:null};
async function mediaProfile() {
  const tab=await currentTab();
  if(profileCache.tabID===tab.id && Date.now()-profileCache.at<5000)return profileCache.value;
  await api.scripting.executeScript({target:{tabId:tab.id,allFrames:true},files:['media-discovery.js']});
  const frames=await api.scripting.executeScript({target:{tabId:tab.id,allFrames:true},func:()=>globalThis.__rTranslateMedia().map(media=>{
    let url;try{url=new URL(media.currentSrc,location.href);}catch{}
    const path=url?.pathname || '';
    return {playing:!media.paused,area:media.getBoundingClientRect().width*media.getBoundingClientRect().height,
      kind:/\.m3u8$/i.test(path)?'HLS':/\.mp4$/i.test(path)?'MP4':url?.protocol==='blob:'?'MediaSource':media.tagName==='AUDIO'?'音声':'不明',
      crossOrigin:Boolean(url&&url.origin!==location.origin),cors:media.crossOrigin || 'unset',protected:Boolean(media.mediaKeys)};
  })});
  const candidates=frames.flatMap(frame=>frame.result || []).sort((a,b)=>Number(b.playing)-Number(a.playing)||b.area-a.area);
  const picked=candidates[0];
  const value=picked?{kind:picked.kind,crossOrigin:picked.crossOrigin,cors:picked.cors,protected:picked.protected}:null;
  profileCache={tabID:tab.id,at:Date.now(),value};return value;
}
async function status() {
  await restored;
  let host='',timelineVisible=false,timelineFullscreen=false;
  try {
    const tab=await currentTab();
    host=new URL(tab.url).hostname;
    const panel=await timelineControl(tab.id);
    timelineVisible=Boolean(panel?.visible);
    timelineFullscreen=timelineVisible&&Boolean(panel?.fullscreen);
  } catch {}
  if (!active) {
    let profile=null;try{profile=await mediaProfile();}catch{}
    let assets;try{assets=await native('assetsStatus');}catch(error){assets={ready:false,message:error.message};}
    return {ok:true,running:false,message:assets.ready===false?assets.message:message,assetReady:assets.ready,profile,host,timelineVisible,timelineFullscreen};
  }
  try {
    const value = await native('status',{session:active.session});
    if (!value.running && !value.preparing) { message=value.message; await stop(false); }
    const noAudio=!starting && value.running && value.message?.includes('音声未検出');
    return {...value,ok:true,host,timelineVisible,timelineFullscreen,slides:active?.slides===true,slideMessage:active?.slideMessage,message:value.ending?'動画終了・残りの翻訳を処理中':value.running&&value.lookahead&&!starting
      ?`${value.paused?'一時停止中':'先読み同期中'}・音声準備済み ${value.preparedSpeech ?? 0} 件${Number.isFinite(value.inputLead)?`・取得 ${Math.round(value.inputLead)}秒先`:''}`
      :value.running&&value.paused?'動画の再生を待っています':noAudio?'動画の音声が届いていません。':message || value.message};
  } catch (error) { return {ok:true,running:false,message:error.message}; }
}
async function timelineControl(tabID, visible = null) {
  const target = {tabId:tabID,frameIds:[0]};
  let frame;
  try {
    if (visible !== null) await api.scripting.executeScript({target,files:['timeline.js']});
    [frame] = await api.scripting.executeScript({
      target,
      func: value => globalThis.__rTranslateTimelineV2?.(value) ?? {visible:false,ready:false},
      args: [visible]
    });
  } catch {
    if (visible===null) return;
  }
  const result = frame?.result;
  if (visible !== null && (!result?.ready || result.visible !== visible))
    throw new Error('タイムラインを表示できませんでした。R翻訳のサイトへのアクセスを確認し、ページを再読み込みしてください。');
  return result;
}
async function stop(notify = true) {
  const previous=active; if(previous)lastTarget=previous; active=null; starting=false; await save();
  if (previous) {
    await Promise.allSettled([
      captureControl(previous,'captureStop'),
      ...(notify?[native('stop',{session:previous.session})]:[])
    ]);
  }
  const value=await status();return {...value,running:false,preparing:false,voiceEnabled:false};
}
async function start() {
  await restored;
  if (active) return status();
  if (pageStarting || (pageReader && (await pageStatus()).reading)) throw new Error('ページの読み上げを停止してから開始してください。');
  const tab=await currentTab();
  await api.scripting.executeScript({target:{tabId:tab.id,allFrames:true},files:['media-discovery.js']});
  const candidates=await api.scripting.executeScript({target:{tabId:tab.id,allFrames:true},func:() => {
    const media=globalThis.__rTranslateMedia();
    return media.map((m,index)=>{
      let hls=false;
      try { hls=/\.m3u8$/i.test(new URL(m.currentSrc,location.href).pathname); } catch {}
      return {index,hls,playing:!m.paused&&!m.ended,area:m.getBoundingClientRect().width*m.getBoundingClientRect().height};
    });
  }});
  const list=candidates.flatMap(frame => (frame.result || []).map(media=>({...media,frameID:frame.frameId})));
  list.sort((a,b)=>Number(b.playing)-Number(a.playing)||b.area-a.area);
  if (!list.length) throw new Error('このタブで動画を見つけられません。動画のある教材を開いて再生してから、もう一度開始してください。埋め込み元へのアクセス許可が必要な場合もあります。');
  const picked=list[0], session=crypto.randomUUID();
  const target={tabID:tab.id,frameID:picked.frameID,index:picked.index,session,url:tab.url,captions:true};
  active=target;
  starting=true; message='音声認識と日本語音声を準備しています…';
  try {
    const stored=await readStore('settings');
    const current=await native('playbackGet');
    const playback=settings(current.settings || stored.settings || {volume:60,speed:DEFAULT_SPEED,speaker:2});
    const lookahead=picked.hls===true && playback.speechEngine==='VOICEVOX';
    target.lookahead=lookahead;
    await save();
    await native('start',{session,url:tab.url,title:tab.title || '',videoSlot:picked.index,settings:playback,lookahead});
    // Keep this asynchronous task separate from the popup, which may close immediately.
    prepareCapture(target).catch(async error => { if(active?.session!==target.session)return; controlError=error.message; message=error.message; await stop(); });
    const panel=await timelineControl(tab.id,true).catch(error=>{
      if (active?.session===session && !controlError) controlError=error.message;
      return null;
    });
    return {ok:true,preparing:true,voiceEnabled:true,timelineVisible:Boolean(panel?.visible),
      host:new URL(tab.url).hostname,message,error:controlError || undefined};
  } catch(error) { await stop(); throw error; }
}
async function pageStatus() {
  if (!pageReader) {
    const tab=await currentTab().catch(()=>null);
    return {ok:true,reading:false,host:tab?new URL(tab.url).hostname:''};
  }
  const target=pageReader;
  const result=await native('pageStatus',{session:target.session}).catch(()=>({ok:true,reading:false}));
  if (pageReader!==target) return {ok:true,reading:false};
  const tab=await currentTab().catch(()=>null);
  return {...result,host:tab?new URL(tab.url).hostname:''};
}
async function pageText(tab, selection) {
  const target={tabId:tab.id,frameIds:[0]};
  await api.scripting.executeScript({target,files:['page-extraction.js']});
  const [frame]=await api.scripting.executeScript({target,func:fromSelection=>globalThis.__rTranslatePageText(fromSelection),args:[selection]});
  const page=frame?.result;
  if (!page?.text || webURL(page.url)!==webURL(tab.url)) throw new Error('読み上げる本文が見つかりません。');
  return page.text;
}
async function startPage(mode) {
  if (active || starting) throw new Error('音声・動画の翻訳を停止してから開始してください。');
  if (pageStarting) throw new Error('ページを準備しています。');
  if (!['original','translate'].includes(mode)) throw new Error('読み方を確認してください。');
  pageStarting=true;
  let target;
  try {
    if ((await pageStatus()).reading) throw new Error('いまの読み上げを停止してください。');
    const tab=await currentTab();
    const text=await pageText(tab,true);
    if (new TextEncoder().encode(JSON.stringify(text)).length>48000) throw new Error('本文が長すぎます。途中から読む場合は、その位置の文を選んで開始してください。');
    target={tabID:tab.id,session:crypto.randomUUID()};
    pageReader=target;await writeStore({pageReader});
    if (pageReader !== target) throw new Error('ページが移動したため停止しました。');
    const result=await native('pageStart',{session:target.session,mode,text});
    if (pageReader !== target) {
      await native('pageStop',{session:target.session}).catch(()=>{});
      throw new Error('ページが移動したため停止しました。');
    }
    return result;
  } catch(error) {
    if (target && pageReader===target) {pageReader=null;await writeStore({pageReader:null});}
    throw error;
  } finally {pageStarting=false;}
}
async function stopPage() {
  const target=pageReader;
  if (!target) return {ok:true,reading:false};
  const result=await native('pageStop',{session:target.session});
  if (pageReader===target) {pageReader=null;await writeStore({pageReader:null});}
  return result;
}
function pageLeft(tabID) {
  if (pageReader?.tabID!==tabID) return;
  // Invalidate an in-flight start before the native reply, including on reload.
  const target=pageReader;pageReader=null;
  writeStore({pageReader:null});
  native('pageStop',{session:target.session}).catch(()=>{});
}
async function captureControl(target,type) {
  const [frame]=await api.scripting.executeScript({
    target:{tabId:target.tabID,frameIds:[target.frameID]},
    func:request=>globalThis.__rTranslateCaptureControlV5?.(request),
    args:[{type,session:target.session,index:target.index,...(target.lookahead?{lookahead:true}:{}),...(target.captions?{captions:true}:{})}]
  });
  return frame?.result;
}
async function prepareCapture(target) {
  const deadline=Date.now()+180000;
  while (active?.session===target.session) {
    const state=await native('status',{session:target.session});
    if (state.running) break;
    if (!state.preparing) throw new Error(state.message || '準備を完了できませんでした。');
    if (Date.now()>deadline) throw new Error('準備に時間がかかっています。Macアプリの表示を確認してください。');
    await new Promise(resolve=>setTimeout(resolve,700));
  }
  if (active?.session!==target.session) return;
  try {
    await api.scripting.executeScript({target:{tabId:target.tabID,frameIds:[target.frameID]},files:['media-discovery.js','hls.min.js','video-captions.js','slide-overlay.js','capture.js']});
  } catch {
    throw new Error('動画のフレームに接続できませんでした。ページを再読み込みし、R翻訳のサイトへのアクセスを確認してください。');
  }
  if (active?.session!==target.session) return;
  const result=await captureControl(target,'captureStart').catch(()=>null);
  if (active?.session!==target.session) {
    if(result?.ok)await captureControl(target,'captureStop').catch(()=>{});
    return;
  }
  if (!result?.ok) throw new Error('動画フレームで音声取得を開始できませんでした。ページを再読み込みし、動画を再生してからもう一度お試しください。');
  // captureReady will confirm the audio route after any required page click.
}
function slideState(target) {
  return {slideAvailable:Boolean(target && !starting), slides:target?.slides===true, slideMessage:target?.slideMessage || ''};
}
async function toggleSlides(target) {
  const reply=await captureControl(target,'slideToggle');
  if (!reply?.ok) throw new Error(reply?.error || 'スライドを取得できません。');
  if (active===target) {
    target.slides=reply.slides;
    target.slideMessage=reply.slides ? 'スライドの文字を確認中…' : '';
    await save();
  }
  return {ok:true,...slideState(active===target?target:null)};
}
api.runtime.onMessage.addListener((request,sender) => (async()=>{
  // Read-only timeline lookup is independent of capture-state restoration.
  if(request.type!=='timelineData')await restored;
  try {
    if (sender.tab) {
      const target=active || lastTarget;
      if(request.type==='timelineData') {
        const tab=sender.tab.url?sender.tab:await api.tabs.get(sender.tab.id);
        const url=webURL(tab.url);
        const top=sender.frameId===0 || (sender.frameId==null && url && webURL(sender.url)===url);
        if(!top || !url)throw new Error('タイムラインは翻訳ページの最上位フレームで表示してください。');
        const payload={url,cursor:Math.max(0,Number(request.cursor)||0),historySession:request.historySession || ''};
        const slideTarget=active?.tabID===sender.tab.id ? active : null;
        try{return {...await native('timelineForPage',payload),...slideState(slideTarget)};}
        catch(error){
          // Compatibility with an app older than this extension; keep session checks.
          if(target && sender.tab.id===target.tabID)return await native('timeline',{session:target.session,cursor:payload.cursor,historySession:payload.historySession});
          throw new Error('R翻訳アプリとSafari拡張を同じ最新版に更新して、翻訳を開始し直してください。');
        }
      }
      if (!target || sender.tab.id!==target.tabID) throw new Error('対象外のタブです。');
      if (request.type==='pcm') {
        if (!active || sender.frameId!==active.frameID || request.session!==active.session) throw new Error('対象外の動画です。');
        return await native('pcm',{session:active.session,sequence:request.sequence,pcm:request.pcm,...(Number.isFinite(request.mediaStart)?{mediaStart:request.mediaStart}:{})});
      }
      if (request.type==='captureHeartbeat') {
        if (!active || sender.frameId!==active.frameID || request.session!==active.session || typeof request.paused!=='boolean') throw new Error('対象外の動画です。');
        const session=active.session;
        const reply=await native('heartbeat',{session,paused:request.paused,ended:request.ended===true,...(active.lookahead?{clock:request.clock}:{})});
        if(reply.finished&&active?.session===session){
          message='動画の翻訳が終了しました';
          await stop(false);
        }
        return reply;
      }
      if (request.type==='captureInputEnded') {
        if (!active || sender.frameId!==active.frameID || request.session!==active.session ||
            !Number.isSafeInteger(request.nextSequence) || request.nextSequence<0) throw new Error('対象外の動画です。');
        return native('endInput',{session:active.session,nextSequence:request.nextSequence});
      }
      if (request.type==='slideToggle') {
        if (!active || sender.frameId!==0) throw new Error('対象の動画で翻訳を開始してください。');
        return toggleSlides(active);
      }
      if (request.type==='captureSlideStatus') {
        if (!active || sender.frameId!==active.frameID || request.session!==active.session ||
            typeof request.message!=='string') throw new Error('対象外のスライドです。');
        if (active.slides) active.slideMessage=request.message.slice(0,160);
        return {ok:true};
      }
      if (request.type==='captureSlideStop') {
        if (!active || sender.frameId!==active.frameID || request.session!==active.session ||
            typeof request.epoch!=='string' || request.epoch.length!==36) throw new Error('対象外のスライドです。');
        return native('slideStop',{session:active.session,epoch:request.epoch});
      }
      if (request.type==='captureSlide') {
        if (!active || sender.frameId!==active.frameID || request.session!==active.session ||
            typeof request.epoch!=='string' || request.epoch.length!==36 ||
            typeof request.jpeg!=='string' || request.jpeg.length>44000) throw new Error('対象外のスライドです。');
        const target=active;
        try {
          const reply=await native('slideFrame',{session:target.session,epoch:request.epoch,jpeg:request.jpeg});
          if (active===target && target.slides) target.slideMessage=reply.slideMessage || '';
          return reply;
        } catch(error) {
          if (active===target && target.slides) target.slideMessage='スライド翻訳：'+error.message;
          throw error;
        }
      }
      if (request.type==='captureCaptions') {
        if (!active?.captions || sender.frameId!==active.frameID || request.session!==active.session) throw new Error('対象外の動画です。');
        return await native('timeline',{session:active.session,cursor:Math.max(0,Number(request.cursor)||0),
                                       historySession:request.historySession || '',captions:true});
      }
      if (request.type==='captureReady') {
        if (!active || sender.frameId!==active.frameID || request.session!==active.session) throw new Error('対象外の動画です。');
        starting=false; message=active.lookahead?'録画の先読みと同期を実行中':'翻訳中'; return {ok:true};
      }
      if (request.type==='captureAwaitGesture') {
        if (!active || sender.frameId!==active.frameID || request.session!==active.session) throw new Error('対象外の動画です。');
        message=request.reload?'ページの「音声を接続（動画を再読み込み）」を押してください':'ページの「音声を接続して翻訳する」を押してください'; return {ok:true};
      }
      if (request.type==='captureError') {
        if (!active || sender.frameId!==active.frameID || request.session!==active.session) throw new Error('対象外の動画です。');
        message=String(request.error || '音声取得を停止しました。').slice(0,240); controlError=message; await stop(); return {ok:true};
      }
      throw new Error('許可されていない操作です。');
    }
    switch(request.type) {
      case 'pageStatus': return await pageStatus();
      case 'pageStart': return await startPage(request.mode);
      case 'pageStop': return await stopPage();
      case 'pageWords': {
        const text=await pageText(await currentTab(),false);
        const words=[...new Set((text.match(/\b(?:[A-Z]{2,}|[A-Z][a-z]+|[a-z]+[A-Z][A-Za-z]*)[A-Za-z0-9]*(?:[-_][A-Za-z0-9]+)*\b/g)||[]))];
        return {ok:true,words:words.slice(0,24)};
      }
      case 'status': return {...await status(),...(controlError?{error:controlError}:{}),storageNotice};
      case 'start': controlError=''; return await start();
      case 'stop': controlError=''; message='停止しました'; return await stop();
      case 'voice':
        if (!active) throw new Error('先に翻訳を開始してください。');
        await native('voice',{session:active.session,...(typeof request.enabled==='boolean'?{enabled:request.enabled}:{})});
        return status();
      case 'openAppSettings': {
        if(!['overview','dictionary','slides','models','history','support'].includes(request.page))throw new Error('設定項目を確認してください。');
        return native('openSettings',{page:request.page,...(typeof request.word==='string' && request.word.length<=64?{word:request.word}:{})});
      }
      case 'playbackGet': return native('playbackGet');
      case 'assetsStatus': return native('assetsStatus');
      case 'assetsPrepare': return native('assetsPrepare');
      case 'uninstallReview': return native('uninstallReview',{selection:request.selection});
      case 'uninstall': {
        const result=await native('uninstall',{selection:request.selection,token:request.token});
        if(request.selection?.history){active=null;lastTarget=null;message='';starting=false;await stored(()=>api.storage.local.remove(['settings','pacePolicy','activeSession','lastTarget']),undefined);}
        return result;
      }
      case 'preview': {
        return native('preview');
      }
      case 'settings': {
        const {backend,speechEngine,...value}=settings(request.value);
        await native('playbackSave',{settings:value});
        await writeStore({settings:value});
        return {ok:true};
      }
      case 'slideToggle': {
        const target=active;
        if (!target || (await currentTab()).id!==target.tabID) throw new Error('翻訳している動画のタブを開いてください。');
        await toggleSlides(target);
        return status();
      }
      case 'timeline': {
        const tab=await currentTab();
        if (active && tab.id!==active.tabID) throw new Error('翻訳しているタブを開いてください。');
        const visible=typeof request.visible==='boolean'?request.visible:!Boolean((await timelineControl(tab.id).catch(()=>null))?.visible);
        const panel=await timelineControl(tab.id,visible);
        controlError='';
        const state=await status();
        return {...state,timelineVisible:panel.visible,timelineFullscreen:panel.visible&&panel.fullscreen};
      }
      default: throw new Error('不明な操作です。');
    }
  } catch(error) { if(!sender.tab && ['start','stop','timeline'].includes(request.type))controlError=error.message; return {ok:false,error:error.message,...(error.retryable?{retryable:true}:{})}; }
})());
api.tabs.onRemoved.addListener(id=>{ void restored.then(()=>pageLeft(id)); if(active?.tabID===id) { message='対象タブが閉じられたため停止しました'; stop(); } });
api.tabs.onUpdated.addListener((id,change)=>{ if(change.status==='loading' || change.url)void restored.then(()=>pageLeft(id)); if(active?.tabID===id && change.status==='loading') { message='ページが移動したため停止しました'; stop(); } });
