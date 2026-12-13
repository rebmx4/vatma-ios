function installAtmaMediaPage(options = {}) {
  if (window.__atmaMediaPage) {
    const page=window.__atmaMediaPage;
    page.element ||= select;
    page.setBackground(options.background !== false);
    if(options.fullscreenPiPGuard!==undefined)page.setFullscreenPiPGuard?.(options.fullscreenPiPGuard);
    return;
  }
  let background = options.background !== false, lastSent = 0, current, scanTimer;
  let pageVisible = options.visible !== false, screenLocked = options.screenLocked === true;
  let pipVideo = null, fullscreenVideo = null, pipHandoff = null, pipCloseTimer;
  let fullscreenExit = null, pendingPiP = null, transferPause = null;
  let pipTargetTrace, traceTargetUntil = 0, stalePiP = false, modeCheck, dismissedOwner;
  let legacyPiP, staleFullscreen, inlineRetry;
  const pipTransitionMs=1800;
  let interruptedPlayback = null, recentYouTubeStart = null, playlistHandoff = null;
  const mediaSession=navigator.mediaSession;
  let siteHandlesSeek=false, handlesPiPSeek=false, setSeekHandler;
  let gesture = 0, gestureUntil = 0, playWrapped = false;
  let gesturePlayer = null;
  const approved = new WeakSet(), requested = new WeakSet(), blockedAt = new WeakMap();
  let visibilityOriginal, hiddenOriginal, visibilityPatched = false;
  const watched = new WeakSet(), playIntents = new WeakMap(), guardPauses = new WeakMap();
  const presentations = new WeakMap();
  const capturedStreams = new WeakSet(), seenCaptures = new WeakMap();
  // Observe a stream only after the browser grants capture; never request access here.
  const devices = navigator.mediaDevices, getUserMediaOriginal = devices?.getUserMedia;
  if (typeof getUserMediaOriginal === 'function') try {
    Object.defineProperty(devices, 'getUserMedia', {configurable:true,writable:true,value:function getUserMedia(constraints) {
      return getUserMediaOriginal.apply(this,arguments).then(stream=>{
        if(stream && typeof stream.getTracks==='function')capturedStreams.add(stream);
        return stream;
      });
    }});
  } catch {}
  // Keep the actual document visibility before the YouTube background shim.
  const realHidden=(()=>{
    for(let target=document;target;target=Object.getPrototypeOf(target)){
      const descriptor=Object.getOwnPropertyDescriptor(target,'hidden');
      if(descriptor?.get)return()=>descriptor.get.call(document);
    }
    return()=>document.hidden===true;
  })();
  const youtube = ['youtube.com','www.youtube.com','m.youtube.com','music.youtube.com'].includes(location.hostname);
  const vkClipsHost = /^(?:(?:m|www)\.)?(?:vk\.com|vk\.ru|vkvideo\.ru)$/.test(location.hostname);
  const vkClipStarts = new WeakMap();
  let playingVKClip;
  let fullscreenPiPGuard=false, fullscreenOrigin=null;
  const modeEvent='webkitpresentationmodechanged';
  const processedModes=new WeakSet();
  // Keep a site's own Media Session handler if it registers one.
  if(typeof mediaSession?.setActionHandler==='function')try{
    const original=mediaSession.setActionHandler;
    Object.defineProperty(mediaSession,'setActionHandler',{configurable:true,writable:true,value:function(action,handler,...options){
      if(this!==mediaSession||action!=='seekto')return original.call(this,action,handler,...options);
      const callback=typeof handler==='function'?function(...args){
        if(pipVideo&&inPiP(pipVideo))report(true,'pip-seek-site');
        return Reflect.apply(handler,this,args);
      }:handler;
      const result=original.call(this,action,callback,...options);
      siteHandlesSeek=handler!=null;handlesPiPSeek=false;
      if(!siteHandlesSeek)updatePiPSeekHandler();
      return result;
    }});
    setSeekHandler=handler=>original.call(mediaSession,'seekto',handler);
  }catch{}
  function tracePiP(pipTrace) {
    try { window.webkit?.messageHandlers?.atmaMedia?.postMessage({version:1,pipTrace}); } catch {}
  }
  // Only the instrumented comparison pages can observe script requests.
  // Never log arguments, change the native result or intercept a user's exit.
  let releasing=false;
  if(options.diagnosePiP&&youtube){
    const observe=(target,key,event)=>{
      if(!target)return;
      try{
        const original=target[key];
        if(typeof original!=='function')return;
        Object.defineProperty(target,key,{configurable:true,writable:true,value:function(...args){
          if(!releasing&&(this===document||this===pipVideo||this===fullscreenVideo)&&
             (key!=='webkitSetPresentationMode'||args[0]==='inline'))tracePiP(event);
          return Reflect.apply(original,this,args);
        }});
      }catch{}
    };
    const proto=window.HTMLVideoElement?.prototype;
    observe(document,'exitPictureInPicture','pip-script-exit');
    observe(proto,'webkitSetPresentationMode','pip-script-inline');
    for(const key of ['exitFullscreen','webkitExitFullscreen','webkitExitFullScreen']){
      observe(document,key,'pip-script-fullscreen-exit');
      observe(proto,key,'pip-script-fullscreen-exit');
    }
  }
  function standardPiP() {
    const owner=document.pictureInPictureElement;
    if(inlineRetry&&(!currentEntry(inlineRetry)||owner!==inlineRetry.video||
       owner.webkitPresentationMode!=='inline'))inlineRetry=null;
    if(dismissedOwner){
      // Both WebKit properties may lag an explicit leave, independently. Stop
      // ignoring each stale value as soon as it clears or an entry supersedes it.
      const old=dismissedOwner;
      if(!currentEntry(old)||owner&&owner!==old.video)dismissedOwner=null;
      else{
        if(!owner)old.standard=false;
        if(old.video.webkitPresentationMode!=='picture-in-picture')old.legacy=false;
        if(!old.standard&&!old.legacy)dismissedOwner=null;
        if(old.standard)return null;
      }
    }
    return owner?.isConnected===false?null:owner;
  }
  function currentEntry(entry) {
    return entry&&entry.video.isConnected!==false&&entry.source===entry.video.currentSrc;
  }
  function systemEntry() {
    return modeCheck?.enter&&currentEntry(modeCheck)?modeCheck:null;
  }
  function enteringPiP(video) {
    return !inPiP(video)&&(systemEntry()?.video===video||pendingPiP?.video===video&&currentEntry(pendingPiP));
  }
  function hasActivePiP() {
    // Older offscreen, paused players can retain the legacy WebKit mode.
    return standardPiP()||pipVideo&&inPiP(pipVideo)&&(!pipVideo.paused||elementOnScreen(pipVideo));
  }
  function select() {
    const owner=standardPiP();
    if(owner)return owner;
    // Report the player that actually received the request, not another
    // offscreen element selected because it is larger or still playing.
    if(currentEntry(pendingPiP))return pendingPiP.video;
    if(systemEntry())return modeCheck.video;
    if(pipVideo&&inPiP(pipVideo))return pipVideo;
    const all = [...document.querySelectorAll('video,audio')];
    const leavingPiP=pipHandoff??pipVideo;
    if(all.includes(leavingPiP)&&(keepPiPAudio(leavingPiP)||screenLocked))return leavingPiP;
    if(fullscreenVideo&&fullscreenVideo.isConnected!==false&&inFullscreen(fullscreenVideo))return fullscreenVideo;
    const exiting=fullscreenExitVideo();
    if(exiting)return exiting;
    const starting=youTubeStartVideo();
    if(starting&&!starting.paused)return starting;
    return preferredMedia(all.filter(v=>v.readyState>0));
  }
  function preferredMedia(all) {
    const playing = all.filter(v=>!v.paused && !v.ended);
    const candidates = playing.length ? playing : all;
    if (candidates.length < 2) return candidates[0] || null;
    let largest = null, area = -1;
    for (const media of candidates) {
      const rect = media.getBoundingClientRect(), size = rect.width * rect.height;
      if (size > area) { largest = media; area = size; }
    }
    return largest;
  }
  function canUsePiP(video) {
    return video.tagName==='VIDEO' && !video.disablePictureInPicture &&
      Boolean(video.webkitSupportsPresentationMode?.('picture-in-picture') || (document.pictureInPictureEnabled && video.requestPictureInPicture));
  }
  function pictureInPictureTarget() {
    const stale=document.pictureInPictureElement?.isConnected===false;
    if(stale&&!stalePiP)tracePiP('pip-stale-reference');
    stalePiP=stale;
    const owner=hasActivePiP();
    const retry=inlineRetry?.video;
    if((owner&&!retry)||fullscreenExitVideo()||systemEntry())return null;
    // A hidden video left by a previous player must not suppress the current video's button.
    let unavailable='pip-target-hidden';
    const target=preferredMedia([...document.querySelectorAll('video')].filter(video=>{
      if(video.isConnected===false||retry&&retry!==video)return false;
      const {width,height}=video.getBoundingClientRect();
      if(!(width>=100&&height>=64&&video.readyState>0)||inFullscreen(video)||!elementOnScreen(video))return false;
      if(canUsePiP(video))return true;
      if(video.disablePictureInPicture)unavailable='pip-target-blocked';
      else if(unavailable==='pip-target-hidden')unavailable='pip-target-unsupported';
      return false;
    }));
    const active=target&&inPiP(target)&&target!==retry;
    // A site may change availability just after the first inline layout. Only trace
    // transitions for a few frames of the existing overlay polling loop.
    if(Date.now()<traceTargetUntil){
      const code=active?'pip-target-active':target?'pip-target-available':unavailable;
      if(pipTargetTrace!==code)tracePiP(code);
      pipTargetTrace=code;
    }
    return active?null:target;
  }
  function state() {
    current = select(); const video = current;
    if (!video) return {available:false, backgroundEnabled:background};
    const duration = Number.isFinite(video.duration) && video.duration >= 0 ? video.duration : null;
    return {available:true, title:String(document.title || '').slice(0,200), paused:video.paused,
      currentTime:Number.isFinite(video.currentTime)?Math.max(0,video.currentTime):0, duration,
      playbackRate:Number.isFinite(video.playbackRate)?video.playbackRate:1,
      seekable:canSeek(video),
      pip:inPiP(video), pipRetry:inlineRetry?.video===video, fullscreen:inFullscreen(video),
      fullscreenHandoff:fullscreenExitVideo()===video, pipHandoff:keepPiPAudio(video),
      pipPending:enteringPiP(video),
      pipAvailable:canUsePiP(video)&&!enteringPiP(video)&&!fullscreenExitVideo(),
      downloadable:!!downloadURL(video), backgroundEnabled:background, live:duration === null};
  }
  function downloadURL(video = select()) {
    if (!video || video.srcObject || video.mediaKeys || !/^https?:\/\//i.test(video.currentSrc || '')) return null;
    const source = [...video.querySelectorAll('source')].find(item => item.src === video.currentSrc);
    if (/mpegurl|dash\+xml/i.test(source?.type || video.getAttribute('type') || '') ||
        /\.(m3u8|mpd)(?:[?#]|$)/i.test(video.currentSrc)) return null;
    return video.currentSrc;
  }
  function report(force = false, mediaEvent) {
    const now = Date.now(); if (!force && now-lastSent < 900) return; lastSent = now;
    try { window.webkit?.messageHandlers?.atmaMedia?.postMessage({version:1, ...state(), ...(mediaEvent?{mediaEvent}:{})}); } catch {}
  }
  function canSeek(video) {
    return Number.isFinite(video.duration)&&video.duration>0&&(!video.seekable||video.seekable.length>0);
  }
  function updatePiPSeekHandler(){
    if(!setSeekHandler||siteHandlesSeek)return;
    const seekable=pipVideo&&inPiP(pipVideo)&&canSeek(pipVideo);
    if(Boolean(seekable)===handlesPiPSeek)return;
    try{
      setSeekHandler(seekable?details=>{
        const video=pipVideo;
        if(!video||!inPiP(video))return;
        report(true,'pip-seek-web');
        command({type:'seek',seconds:details.seekTime,preview:details.fastSeek===true,resume:details.fastSeek!==true},video).catch(()=>{});
      }:null);
      handlesPiPSeek=Boolean(seekable);
    }catch{}
  }
  function inPiP(video) {
    const owner=standardPiP();
    return video.isConnected!==false&&(owner?owner===video:video.webkitPresentationMode==='picture-in-picture'&&
      !(dismissedOwner?.video===video&&dismissedOwner.legacy));
  }
  function inFullscreen(video) {
    if(staleFullscreen?.video===video&&(!currentEntry(staleFullscreen)||!video.webkitDisplayingFullscreen||
       video.webkitPresentationMode!=='inline'))staleFullscreen=null;
    return !inPiP(video)&&(video.webkitPresentationMode==='fullscreen'||
      video.webkitDisplayingFullscreen===true&&staleFullscreen?.video!==video);
  }
  function confirmedLegacyPiP(video) {
    return pipVideo===video&&legacyPiP?.video===video&&currentEntry(legacyPiP);
  }
  function returnedInline(video) {
    // A standard-only PiP can legitimately report an inline legacy mode.
    // Require a real legacy PiP -> inline transition on this same source.
    return confirmedLegacyPiP(video)&&video.webkitPresentationMode==='inline'&&
      standardPiP()===video&&inlineVisible(video);
  }
  function matchesFullscreenExit(exit) {
    return exit.video.isConnected!==false&&!exit.video.ended&&exit.video.currentSrc===exit.source&&exit.url===location.href;
  }
  // A system handoff can report enter or endfullscreen before WebKit's
  // presentation change. Keep the actual fullscreen element and source.
  function clearFullscreenOrigin(video) {
    if(!fullscreenOrigin||video&&fullscreenOrigin.video!==video)return;
    fullscreenOrigin.video.removeEventListener(modeEvent,captureFullscreenPiP,true);
    fullscreenOrigin=null;
  }
  function armFullscreenOrigin(video) {
    clearFullscreenOrigin();
    if(video.tagName!=='VIDEO'||video.isConnected===false||video.disablePictureInPicture)return;
    fullscreenOrigin={video,source:video.currentSrc,url:location.href,deadline:Infinity};
    video.addEventListener(modeEvent,captureFullscreenPiP,true);
  }
  function trackFullscreenOrigin(video,type,previous,mode) {
    // AVKit can restore fullscreen in the leave event itself, without
    // sending another begin. Only an actual fullscreen survives a leave.
    const rawFull=video.webkitPresentationMode==='fullscreen';
    if(type==='leavepictureinpicture'&&!(mode==='fullscreen'&&rawFull)){
      clearFullscreenOrigin(video);
      return;
    }
    const begin=type==='webkitbeginfullscreen';
    // A previous standard owner can survive an inline return. A poll
    // must neither arm a new entry nor expire a real fullscreen session.
    const retained=mode==='pip'&&rawFull&&confirmedLegacyPiP(video);
    const fullscreen=mode==='fullscreen'||retained;
    if(previous==='fullscreen'&&mode==='pip'&&type===modeEvent&&rawFull){
      // The document reports PiP first. A lagging mode is not a confirmed
      // entry, so only record the discrepancy and let the event through.
      tracePiP('pip-owner-first');
    }
    if((begin&&mode!=='pip')||(fullscreen&&previous!=='fullscreen'&&(!retained||begin||type===modeEvent))){
      const rearm=previous==='pip'&&fullscreenOrigin?.video!==video;
      armFullscreenOrigin(video);
      if(rearm&&fullscreenOrigin)tracePiP('pip-fullscreen-rearm');
    }
    const origin=fullscreenOrigin;
    if(!origin)return;
    if(origin.video!==video){
      if(mode==='pip')clearFullscreenOrigin();
      return;
    }
    const returning=type===modeEvent&&confirmedLegacyPiP(video)&&video.webkitPresentationMode==='inline';
    if(returning||!matchesFullscreenExit(origin)||(previous==='pip'&&mode==='inline'&&!begin)){
      clearFullscreenOrigin();
    }else if(origin.deadline===Infinity&&
             (!fullscreen||type==='webkitendfullscreen'||type==='enterpictureinpicture')){
      // Limit the handoff, not the time the user can spend in fullscreen.
      origin.deadline=Date.now()+pipTransitionMs;
    }
  }
  function captureFullscreenPiP(event) {
    const origin=fullscreenOrigin,video=event.target;
    if(!origin||origin.video!==video||video.webkitPresentationMode!=='picture-in-picture')return;
    clearFullscreenOrigin();
    if(!matchesFullscreenExit(origin)||Date.now()>=origin.deadline||video.disablePictureInPicture||
       video.error||pendingPiP||!inPiP(video))return;
    // Handle the entry once inside ATMA before limiting its propagation.
    // Never cancel the native event, suppress an exit or request another PiP.
    handleModeEvent(video,event);
    event.stopPropagation();
    tracePiP('pip-fullscreen-capture');
  }
  function handleModeEvent(video,event) {
    if(fullscreenPiPGuard){
      if(processedModes.has(event))return;
      processedModes.add(event);
    }
    presentationEvent(video,event.type);
  }
  function watchFullscreenStart(event) {
    const video=event.target;
    // A player can be inserted and enter fullscreen before the mutation scan.
    if(video?.tagName==='VIDEO'&&!watched.has(video)&&
       (event.type==='webkitbeginfullscreen'||video.webkitPresentationMode==='fullscreen'))watchMedia(video);
  }
  function setFullscreenPiPGuard(value) {
    const enabled=youtube&&!options.diagnosePiP&&value===true;
    if(fullscreenPiPGuard===enabled)return;
    fullscreenPiPGuard=enabled;
    for(const name of ['webkitbeginfullscreen',modeEvent]){
      if(enabled)document.addEventListener(name,watchFullscreenStart,true);
      else document.removeEventListener(name,watchFullscreenStart,true);
    }
    if(!enabled)clearFullscreenOrigin();
    else if(fullscreenVideo&&inFullscreen(fullscreenVideo))armFullscreenOrigin(fullscreenVideo);
  }
  function fullscreenExitVideo() {
    const exit=fullscreenExit;
    return exit&&Date.now()<exit.deadline&&matchesFullscreenExit(exit)?exit.video:null;
  }
  function beginFullscreenExit(video) {
    if(fullscreenExitVideo()===video)return;
    // The mobile YouTube player can return inline well before the system
    // announces PiP. Stay within the native host's two-second handoff.
    const delay=youtube?pipTransitionMs:1200;
    const exit=fullscreenExit={video,source:video.currentSrc,url:location.href,deadline:Date.now()+delay};
    if(approved.has(video))enteringTransfer(video);
    updateSiteVisibility();
    // WebKit can report an inline frame between its two native presentations.
    setTimeout(()=>{
      if(fullscreenExit!==exit)return;
      fullscreenExit=null;
      if(transferPause?.video===video&&!enteringPiP(video))transferPause=null;
      updateSiteVisibility();
      if(matchesFullscreenExit(exit)&&!inPiP(video)&&!inFullscreen(video)&&!enteringPiP(video)){
        if(!pageVisible)stop(video);
        else if(video.paused)revoke(video);
      }
      report(true,'fullscreen-handoff-expired');
    },delay);
  }
  function elementOnScreen(element) {
    const r=element.getBoundingClientRect();
    if (r.width<=0 || r.height<=0 || (r.bottom??1)<=0 || (r.right??1)<=0 || (r.top??0)>=(window.innerHeight??Infinity) || (r.left??0)>=(window.innerWidth??Infinity)) return false;
    if (typeof getComputedStyle==='function') for(let node=element;node;node=node.parentElement){
      const style=getComputedStyle(node);if(style.display==='none'||style.visibility==='hidden'||Number(style.opacity)===0)return false;
    }
    return true;
  }
  function inlineVisible(video) {
    return pageVisible && !realHidden() && (video.tagName==='AUDIO' || elementOnScreen(video));
  }
  function allowVKClipStart(video, freshGesture) {
    if (!vkClipsHost || !/^\/(?:clip-?\d+_\d+|clips(?:\/[^/]+)?)\/?$/.test(location.pathname)) return false;
    if (video.tagName !== 'VIDEO' || video.isConnected === false || video.ended || video.error ||
        !pageVisible || realHidden() || screenLocked || interruptedPlayback) return false;
    const player = video.closest('[data-testid="clips-player"][data-clip-id]');
    if (player?.getAttribute('data-active') !== 'true' || !elementOnScreen(player)) return false;
    // VK hides the video under its poster until playback starts.
    const frame = player.getBoundingClientRect();
    const centerX = window.innerWidth / 2, centerY = window.innerHeight / 2;
    if (!(frame.width >= 100 && frame.height >= 100 &&
          frame.left <= centerX && frame.right > centerX && frame.top <= centerY && frame.bottom > centerY)) return false;
    const source = video.currentSrc || video.src;
    if (!source) return false;
    const clipID = player.getAttribute('data-clip-id');
    const previous = vkClipStarts.get(video);
    // A user pause on this clip survives a replay request without a new gesture.
    if (blockedAt.has(video) && !freshGesture &&
        (!previous || (previous.clipID === clipID && previous.source === source))) return false;
    if (playingVKClip && playingVKClip !== video && !playingVKClip.paused) {
      if (inPiP(playingVKClip) || inFullscreen(playingVKClip) || enteringPiP(playingVKClip)) return false;
      stop(playingVKClip);
    }
    vkClipStarts.set(video, {clipID, source});
    playingVKClip = video;
    return true;
  }
  function approve(video) { approved.add(video);requested.add(video);blockedAt.delete(video);playIntents.set(video,{}); }
  function rememberYouTubeStart(video) {
    if(youtube&&background&&video.tagName==='VIDEO'&&!inPiP(video)&&pageVisible&&!screenLocked&&!realHidden()){
      recentYouTubeStart={video,source:video.currentSrc,url:location.href,deadline:Date.now()+2500};
    }
  }
  function youTubeStartVideo() {
    if(!recentYouTubeStart||!background||!pageVisible)return null;
    const {video,source,url,deadline}=recentYouTubeStart;
    if(Date.now()>deadline||video.isConnected===false||video.ended||video.error||
       (source&&video.currentSrc!==source)||location.href!==url){
      recentYouTubeStart=null;
      return null;
    }
    return video;
  }
  function continueYouTubeStart() {
    if(!screenLocked&&!realHidden())return;
    const video=youTubeStartVideo();
    if(!video?.paused||!recentYouTubeStart.pauseObserved||recentYouTubeStart.retried||interruptedPlayback)return;
    // Retry only the recent Play, once, if WebKit paused it during the transition.
    recentYouTubeStart.retried=true;
    startPlayback(video).catch(()=>{}).finally(()=>report(true));
  }
  function youtubePlaylist() {
    if(!youtube||!background||!pageVisible||(!screenLocked&&!realHidden())||!location.href)return null;
    const url=new URL(location.href);
    const list=url.searchParams.get('list'), item=url.searchParams.get('v');
    return url.pathname==='/watch'&&list&&item?{list,item}:null;
  }
  function playlistPlayer(video) {
    return video.closest?.('ytm-player,#player-container-id')||
      video.closest?.('#movie_player,.html5-video-player,.player-container');
  }
  function rememberPlaylistEnd(video) {
    if(video.tagName!=='VIDEO'||!video.ended||!approved.has(video)||interruptedPlayback)return;
    const playlist=youtubePlaylist();
    if(playlist){
      // A native pause event can arrive before ended. Record the grant before revoking the old video.
      playlistHandoff={...playlist,video,player:playlistPlayer(video),source:video.currentSrc,duration:video.duration,deadline:Date.now()+15000};
    }
  }
  function takePlaylistHandoff(video) {
    if(!playlistHandoff||video.tagName!=='VIDEO'||video.ended||video.error)return false;
    const handoff=playlistHandoff, playlist=youtubePlaylist();
    if(Date.now()>handoff.deadline||playlist?.list!==handoff.list){
      playlistHandoff=null;
      return false;
    }
    if(video===handoff.video){
      // YouTube can reuse its video and MSE URL before updating the watch URL.
      const restarted=Number.isFinite(handoff.duration)&&video.currentTime<Math.min(2,handoff.duration/2);
      if(playlist.item===handoff.item&&video.currentSrc===handoff.source&&!restarted)return false;
    }else if(playlist.item===handoff.item||!handoff.player||playlistPlayer(video)!==handoff.player){
      return false;
    }
    playlistHandoff=null;
    return true;
  }
  function keepPiPAudio(video) {
    const leavingPiP=pipHandoff===video||(pipVideo===video&&!inPiP(video));
    return leavingPiP&&approved.has(video)&&!video.paused&&!video.ended;
  }
  function clearPiPHandoff(video) {
    if(pipHandoff!==video)return;
    clearTimeout(pipCloseTimer);
    pipHandoff=null;
    updateSiteVisibility();
  }
  function revoke(video, keepRecentStart = false) {
    if(!keepRecentStart&&recentYouTubeStart?.video===video)recentYouTubeStart=null;
    if(interruptedPlayback?.video===video)interruptedPlayback=null;
    if(!screenLocked)clearPiPHandoff(video);
    approved.delete(video);blockedAt.set(video,gesture);
  }
  function pauseFromGuard(video) {
    if(!video.paused){
      if(pipVideo===video||pipHandoff===video||presentations.get(video)==='pip'||enteringPiP(video)||fullscreenExitVideo()===video)tracePiP('pip-guard-pause');
      const pending=guardPauses.get(video)||[];pending.push(playIntents.get(video));guardPauses.set(video,pending);
    }
    video.pause();
  }
  // Only a previously playing item may continue its own transition. The
  // browser never calls play() on its behalf or reopens a closed window.
  function beginTransfer(video) {
    transferPause=youtube&&approved.has(video)&&!video.paused
      ?{video,source:video.currentSrc,url:location.href,gesture,deadline:Infinity}:null;
  }
  function transferMatches(video) {
    if(transferPause?.video!==video)return false;
    if(!currentEntry(transferPause)||transferPause.url!==location.href||transferPause.gesture!==gesture||
       !pageVisible||realHidden()||screenLocked||interruptedPlayback||video.ended||video.error||
       video.disablePictureInPicture||Date.now()>transferPause.deadline){
      transferPause=null;
      return false;
    }
    return true;
  }
  function enteringTransfer(video) {
    if(!transferMatches(video)||transferPause.entered)return;
    // A pause long before the first PiP signal is a normal fullscreen pause.
    // Once the transition has started, use player events, not elapsed time.
    if(transferPause.beforeEntry!=null&&Date.now()-transferPause.beforeEntry>450){
      transferPause=null;
      return;
    }
    transferPause.entered=true;
    transferPause.position=video.currentTime;
    transferPause.advances=0;
    // If the player stops reporting progress entirely, the same deadline as
    // the native request bounds this one-shot permission.
    transferPause.deadline=Date.now()+pipTransitionMs;
  }
  function settleTransfer(video,event) {
    if(transferPause?.video!==video||!transferPause.entered||!inPiP(video))return;
    if(video.paused&&event!=='seeked')return;
    if(event==='timeupdate'){
      // A single timeupdate can still be queued by the fullscreen player.
      // Count distinct forward samples in PiP, not duplicate notifications.
      if(video.seeking||!(video.currentTime>transferPause.position))return;
      transferPause.position=video.currentTime;
      if(++transferPause.advances<3)return;
    }
    transferPause=null;
    tracePiP('pip-transfer-settled');
  }
  function didPause(video) {
    const pending=guardPauses.get(video),guarded=Boolean(pending?.length),intent=guarded?pending.shift():undefined;
    // Media events are queued. A guard pause from an older request must not
    // revoke a newer explicit Play; real system/site pauses still revoke it.
    const systemPause=interruptedPlayback?.video===video&&interruptedPlayback.gesture===gesture;
    if(!guarded&&video.paused&&approved.has(video)&&
       (fullscreenVideo===video||fullscreenExitVideo()===video||enteringPiP(video)||inPiP(video))){
      tracePiP('pip-pause-event');
      if(transferMatches(video)){
        if(!transferPause.entered)transferPause.beforeEntry=Date.now();
        transferPause.waiting=true;
        tracePiP('pip-transfer-wait');
      }
    }
    // WebKit may queue a pause before delivering the fullscreen exit event.
    if(!guarded&&fullscreenVideo===video&&approved.has(video)&&!video.ended&&!inFullscreen(video)&&!inPiP(video)){
      beginFullscreenExit(video);
    }
    const transitioning=!guarded&&!inPiP(video)&&!inFullscreen(video)&&fullscreenExitVideo()===video;
    // During the intermediate inline frame, keep only the bounded transfer
    // permission. An unrestricted grant would survive even a source change.
    if(!systemPause&&transitioning&&youtube)revoke(video);
    else if(!systemPause&&!transitioning&&(!guarded||video.paused||intent===playIntents.get(video))){
      if(!guarded)rememberPlaylistEnd(video);
      // The pause may be delivered before the lock or visibility notification.
      // The inline startup retry must not undo a pause in the native player.
      const keepRecentStart=!guarded&&video.paused&&youTubeStartVideo()===video&&
        !recentYouTubeStart.retried&&!inFullscreen(video)&&!inPiP(video);
      revoke(video,keepRecentStart);
      if(keepRecentStart){
        recentYouTubeStart.pauseObserved=true;
        continueYouTubeStart();
      }
    }
    report(true);
  }
  function stop(video) {
    clearFullscreenOrigin(video);
    if(transferPause?.video===video)transferPause=null;
    playlistHandoff=null;
    if(fullscreenExit?.video===video){fullscreenExit=null;updateSiteVisibility();}
    revoke(video);
    pauseFromGuard(video);
  }
  function allowPlay(video,fromSite=false) {
    if(fromSite&&!approved.has(video)&&transferMatches(video)&&transferPause.waiting&&
       (enteringPiP(video)||inPiP(video)||transferPause.entered&&fullscreenExitVideo()===video)){
      enteringTransfer(video);
      if(!transferPause)return false;
      transferPause=null;
      tracePiP('pip-transition-pause');
      approve(video);
    }
    if(!approved.has(video)&&takePlaylistHandoff(video))approve(video);
    const freshGesture=Date.now()<=gestureUntil && (!blockedAt.has(video)||gesture>blockedAt.get(video));
    if (fromSite && !approved.has(video) && allowVKClipStart(video, freshGesture)) approve(video);
    // WKWebView's native JS evaluation forces transient activation even for
    // state reads. Only actual trusted page input grants first-play intent.
    const stream=video.srcObject,localCapture=stream && capturedStreams.has(stream) && stream.getTracks().some(track=>track.readyState==='live');
    const firstCapture=localCapture && seenCaptures.get(video)!==stream;
    // A permission dialog can outlast the short playback gesture. A granted local
    // capture may start once while visible; later user pauses still require Play.
    if (!approved.has(video) && (freshGesture || firstCapture)) {
      // YouTube can call play() from its visible poster before revealing the video.
      const tappedPlayer = freshGesture && video.tagName==='VIDEO' && pageVisible && !realHidden() &&
        gesturePlayer?.contains(video) && elementOnScreen(gesturePlayer);
      if (tappedPlayer || inlineVisible(video)) {
        approve(video);
        if(tappedPlayer)rememberYouTubeStart(video);
      }
    }
    if (approved.has(video) && localCapture) seenCaptures.set(video,stream);
    return approved.has(video);
  }
  function enforcePlay(video,event) {
    // Native controls do not call the page's JavaScript play() method.
    // Scripted calls are checked before WebKit receives them below.
    const systemControl=inPiP(video)||enteringPiP(video)||inFullscreen(video)||fullscreenExitVideo()===video||
      (screenLocked&&pipHandoff===video&&navigator.userActivation?.isActive===true);
    if(!allowPlay(video) && playWrapped && event?.isTrusted && requested.has(video) && systemControl){
      if(transferPause?.video===video)transferPause=null;
      tracePiP('pip-native-play');
      approve(video);
    }
    if(!approved.has(video))pauseFromGuard(video);
  }
  const mediaPrototype=window.HTMLMediaElement?.prototype;
  const playDescriptor=mediaPrototype&&Object.getOwnPropertyDescriptor(mediaPrototype,'play');
  if(playDescriptor?.value)try{
    const originalPlay=playDescriptor.value;
    Object.defineProperty(mediaPrototype,'play',{...playDescriptor,value:function play(...args){
      if(!allowPlay(this,true)){
        if(requested.has(this)&&(inPiP(this)||enteringPiP(this)||fullscreenVideo===this||fullscreenExitVideo()===this))tracePiP('pip-play-blocked');
        return Promise.reject(new DOMException('Press Play to start this media.','NotAllowedError'));
      }
      watchMedia(this);
      const playback=originalPlay.apply(this,args);
      if(recentYouTubeStart?.video===this&&!this.paused)report(true);
      return playback;
    }});
    playWrapped=true;
  }catch{}
  function presentationChanged(video,type) {
    if(video.isConnected===false)return;
    if(type==='webkitbeginfullscreen')staleFullscreen=null;
    else if((pipVideo===video||type==='webkitendfullscreen')&&video.webkitPresentationMode==='inline'&&
            video.webkitDisplayingFullscreen===true&&!inPiP(video)&&staleFullscreen?.video!==video){
      staleFullscreen={video,source:video.currentSrc};
      tracePiP('pip-fullscreen-stale');
    }
    const mode=inPiP(video)?'pip':inFullscreen(video)?'fullscreen':'inline';
    const previous=presentations.get(video)??'inline';
    // Ignore late reports from a superseded PiP element.
    if(mode==='pip'&&previous==='pip'&&pipVideo!==video&&standardPiP()!==video)return;
    if(fullscreenPiPGuard)trackFullscreenOrigin(video,type,previous,mode);
    if(modeCheck&&(mode==='pip'&&modeCheck.video!==video||
       modeCheck.video===video&&mode!==previous&&(!modeCheck.enter||mode==='pip')))modeCheck=null;
    presentations.set(video,mode);
    if(mode==='inline'&&previous==='fullscreen'&&requested.has(video))beginFullscreenExit(video);
    else if(mode!=='inline'&&fullscreenExit?.video===video)fullscreenExit=null;
    if(pipVideo===video&&mode!=='pip'){
      traceTargetUntil=Date.now()+3000;
      legacyPiP=null;
      if(transferPause?.video===video)transferPause=null;
    }
    if(mode==='fullscreen'){
      fullscreenVideo=video;
      if(previous!=='fullscreen')beginTransfer(video);
      if(pipVideo===video)pipVideo=null;
      clearPiPHandoff(video);
    }else if(fullscreenVideo===video)fullscreenVideo=null;
    if(mode==='pip'){
      if(video.webkitPresentationMode==='picture-in-picture')legacyPiP={video,source:video.currentSrc};
      else if(type==='enterpictureinpicture'||pipVideo!==video)legacyPiP=null;
      if(previous!=='pip')enteringTransfer(video);
      if(pipVideo!==video){pipTargetTrace='pip-target-active';tracePiP(pipTargetTrace);}
      if(recentYouTubeStart?.video===video)recentYouTubeStart=null;
      pipVideo=video;
      if(pipHandoff)clearPiPHandoff(pipHandoff);
    }else if(pipVideo===video){
      pipVideo=null;
      if((screenLocked&&requested.has(video))||
         (approved.has(video)&&(interruptedPlayback?.video===video||!video.paused&&(realHidden()||pageVisible)))){
        // The system can dismiss PiP before delivering either visibility or lock events.
        clearTimeout(pipCloseTimer);
        pipHandoff=video;
        const deadline=Date.now()+2400;
        let waitingForLock=realHidden();
        function finishHandoff(){
          if(pipHandoff!==video||screenLocked||interruptedPlayback?.video===video)return;
          const remaining=deadline-Date.now();
          if(!waitingForLock&&realHidden()&&remaining>0){
            waitingForLock=true;
            pipCloseTimer=setTimeout(finishHandoff,remaining);
            return;
          }
          clearPiPHandoff(video);
          if(!inPiP(video)&&!inFullscreen(video)&&!inlineVisible(video))stop(video);
          report(true);
        }
        if(!screenLocked)pipCloseTimer=setTimeout(finishHandoff,waitingForLock?2400:1200);
      }else if(!inlineVisible(video))stop(video);
    }
    updatePiPSeekHandler();
    updateSiteVisibility();
    report(true,mode===previous?undefined:`presentation-${mode}`);
    if(mode==='pip'&&pendingPiP?.video===video)pendingPiP.finish();
  }
  function presentationEvent(video,type) {
    if(video.isConnected===false)return;
    const enter=type==='enterpictureinpicture',leave=type==='leavepictureinpicture';
    if(type==='webkitbeginfullscreen'&&inlineRetry?.video===video)retireInlineOwner(video);
    if((enter||leave)&&inlineRetry?.video===video)inlineRetry=null;
    if(type==='webkitendfullscreen')tracePiP('pip-webkit-end-fullscreen');
    if(type==='webkitpresentationmodechanged'&&video.webkitPresentationMode==='inline'&&
       (pipVideo===video||fullscreenVideo===video))tracePiP('pip-webkit-inline');
    if(enter&&dismissedOwner?.video===video)dismissedOwner=null;
    if(leave){
      if(transferPause?.video===video)transferPause=null;
      if(pendingPiP?.video===video)pendingPiP.finish(new Error('Picture in Picture was dismissed.'));
    }
    if(enter||leave)tracePiP(enter?'pip-entry-event':'pip-leave-event');
    if(modeCheck?.video===video&&(enter||leave))modeCheck=null;
    // Publish the reservation with the very first snapshot, before the native
    // host can mistake the intermediate inline frame for a hidden page.
    const earlyEntry=enter&&!inPiP(video)&&(!pipVideo||pipVideo===video)&&!standardPiP();
    const check={video,source:video.currentSrc,enter};
    if(earlyEntry){modeCheck=check;enteringTransfer(video);}
    // The change event can precede the property update. A recheck is only
    // relevant after this element has actually been seen in both APIs.
    const inlineReturn=!inlineRetry&&confirmedLegacyPiP(video)&&standardPiP()===video&&
      (type==='webkitpresentationmodechanged'||type==='webkitendfullscreen'||type===undefined);
    presentationChanged(video,type);
    // Safari can dispatch the event before its mode properties settle. Reconcile
    // only after rechecking this same player, without reopening PiP or playing it.
    const pending=enter||leave?inPiP(video)!==enter:inlineReturn||type==='webkitendfullscreen'&&inFullscreen(video);
    if(!pending||modeCheck?.video===video&&modeCheck!==check||pipVideo&&pipVideo!==video)return;
    if(!inlineReturn||returnedInline(video))tracePiP('pip-mode-pending');
    modeCheck=check;
    // WebKit can deliver both event families before either property is
    // current. Re-read for a bounded window without ever requesting PiP.
    const delays=[100,250,550];
    function settle(){
      if(modeCheck!==check)return;
      const owner=standardPiP();
      if(video.isConnected===false||video.currentSrc!==check.source||
         pipVideo&&pipVideo!==video||owner&&owner!==video){
        modeCheck=null;
        if(enter)report(true);
        return;
      }
      if(inlineReturn&&returnedInline(video)&&!delays.length){
        // A fullscreen exit may put the legacy API back in inline while
        // the document still owns PiP. A timer may offer a retry, but it
        // cannot prove dismissal or tear down the system's seek handler.
        modeCheck=null;
        inlineRetry=check;
        if(video.webkitDisplayingFullscreen)staleFullscreen=check;
        tracePiP('pip-standard-held');
        traceTargetUntil=Date.now()+3000;
        window.__atmaVideoControls?.refresh();
        report(true);
        return;
      }else if(leave&&pipVideo===video&&inPiP(video)&&(!delays.length||
          video.webkitPresentationMode==='inline'&&!video.webkitDisplayingFullscreen)){
        tracePiP('pip-mode-conflict');
        dismissedOwner={video,source:check.source,standard:owner===video,legacy:video.webkitPresentationMode==='picture-in-picture'};
        tracePiP('pip-mode-reconciled');
      }
      const unsettled=enter||leave?inPiP(video)!==enter:inlineReturn?returnedInline(video):inFullscreen(video);
      if(unsettled&&delays.length){setTimeout(settle,delays.shift());return;}
      modeCheck=null;
      presentationChanged(video);
      if(enter&&unsettled&&!fullscreenExitVideo()&&!inFullscreen(video)){
        if(!pageVisible)stopWhenHidden(video);
        else if(video.paused)revoke(video);
      }
      window.__atmaVideoControls?.refresh();
    }
    setTimeout(settle,delays.shift());
  }
  function stopWhenHidden(video) {
    const lockedHandoff=screenLocked&&pipHandoff===video;
    const interruptedInBackground=interruptedPlayback?.video===video&&realHidden();
    const nativeFullscreen=requested.has(video)&&(inFullscreen(video)||fullscreenExitVideo()===video);
    if(!inPiP(video)&&!enteringPiP(video)&&!lockedHandoff&&!interruptedInBackground&&!nativeFullscreen&&!(keepPiPAudio(video)&&realHidden()))stop(video);
  }
  function setPageVisible(visible) {
    const next=visible===true;if(next===pageVisible)return;pageVisible=next;
    if(!pageVisible){
      // Switching tabs must not leave a stale inline player audible.
      if(inlineRetry&&!screenLocked&&!realHidden())retireInlineOwner(inlineRetry.video);
      transferPause=null;
      gesturePlayer=null;
      recentYouTubeStart=null;
      playlistHandoff=null;
      for(const video of document.querySelectorAll('video,audio'))stopWhenHidden(video);
    }
    report(true);
  }
  function setScreenLocked(locked) {
    screenLocked=locked===true;
    if(screenLocked)transferPause=null;
    if(screenLocked&&pipHandoff)clearTimeout(pipCloseTimer);
    if(screenLocked)continueYouTubeStart();
    else finishVisibleHandoff();
  }
  function finishVisibleHandoff(){
    if(pipHandoff&&!screenLocked&&pageVisible&&!realHidden()){
      clearPiPHandoff(pipHandoff);
      report(true);
    }
  }
  document.addEventListener('visibilitychange',()=>{
    if(realHidden())transferPause=null;
    finishVisibleHandoff();
    continueYouTubeStart();
  });
  for(const event of ['pointerdown','pointerup','mousedown','touchend','click','keydown'])document.addEventListener(event,e=>{
    if(!e.isTrusted||!pageVisible)return;
    if(event==='pointerdown'||event==='keydown')recentYouTubeStart=null;
    gesture++;
    gestureUntil=Date.now()+2000;
    gesturePlayer=youtube ? e.target?.closest?.('ytm-player,#player-container-id,.player-container,#player,#movie_player,.html5-video-player') : null;
  },true);
  function watchMedia(video) {
    if(watched.has(video))return;
    watched.add(video);
    if(inPiP(video)||inFullscreen(video))presentationChanged(video);
    video.addEventListener('play',event=>{enforcePlay(video,event);report(true);});
    video.addEventListener('playing',()=>settleTransfer(video,'playing'));
    video.addEventListener('pause',()=>didPause(video));
    for(const event of ['loadstart','error','seeking','ended'])video.addEventListener(event,()=>{
      if(event!=='seeking')clearFullscreenOrigin(video);
      if(transferPause?.video===video)transferPause=null;
    });
    video.addEventListener('ended',()=>{
      // An earlier handler can already have loaded the next playlist video.
      if(video.ended){rememberPlaylistEnd(video);revoke(video);}
      report(true);
    });
    for (const event of ['loadedmetadata','durationchange','seeked','ratechange']) video.addEventListener(event,()=>{
      if(event==='seeked')settleTransfer(video,event);
      if(video===pipVideo)updatePiPSeekHandler();
      report(true,event==='seeked'&&inPiP(video)?'pip-seeked':undefined);
    });
    video.addEventListener('emptied',()=>{
      clearFullscreenOrigin(video);
      if(transferPause?.video===video)transferPause=null;
      if(legacyPiP?.video===video)legacyPiP=null;
      if(inlineRetry?.video===video)inlineRetry=null;
      if(staleFullscreen?.video===video)staleFullscreen=null;
      if(pipVideo===video||pendingPiP?.video===video||pipHandoff===video)tracePiP('pip-source-changed');
      if(pendingPiP?.video===video)pendingPiP.finish(new Error('Picture in Picture source changed.'));
      if(modeCheck?.video===video)modeCheck=null;
      clearPiPHandoff(video);
      if(interruptedPlayback?.video===video)interruptedPlayback=null;
      if(recentYouTubeStart?.video===video&&recentYouTubeStart.source)recentYouTubeStart=null;
    });
    video.addEventListener(modeEvent,event=>handleModeEvent(video,event));
    for (const event of ['webkitbeginfullscreen','webkitendfullscreen','enterpictureinpicture','leavepictureinpicture']) video.addEventListener(event,()=>presentationEvent(video,event));
    if(!video.paused)enforcePlay(video);
    for(const event of ['progress','timeupdate'])video.addEventListener(event,()=>{
      if(event==='timeupdate')settleTransfer(video,event);
      if(video===pipVideo)updatePiPSeekHandler();
      report();
    });
  }
  function scan() {
    if(fullscreenOrigin&&(!matchesFullscreenExit(fullscreenOrigin)||Date.now()>=fullscreenOrigin.deadline))clearFullscreenOrigin();
    if(playlistHandoff&&Date.now()>playlistHandoff.deadline)playlistHandoff=null;
    for(const video of document.querySelectorAll('video,audio'))watchMedia(video);
    if(fullscreenVideo?.isConnected===false)fullscreenVideo=null;
    if(pipHandoff?.isConnected===false)clearPiPHandoff(pipHandoff);
    if(pipVideo?.isConnected===false){
      traceTargetUntil=Date.now()+3000;
      pipVideo=null;
      updatePiPSeekHandler();
      updateSiteVisibility();
      report(true,'pip-element-detached');
    }else if(pipVideo&&!inPiP(pipVideo)){
      presentationChanged(pipVideo);
    }else if(pipVideo){
      if(!modeCheck&&!inlineRetry&&returnedInline(pipVideo))presentationEvent(pipVideo);
      else if(!confirmedLegacyPiP(pipVideo)&&pipVideo.webkitPresentationMode==='picture-in-picture')
        legacyPiP={video:pipVideo,source:pipVideo.currentSrc};
      updatePiPSeekHandler();
    }
    report();
  }
  function setBackground(value) {
    background = value === true;
    if(!background){recentYouTubeStart=null;playlistHandoff=null;}
    updateSiteVisibility();
    report(true);
  }
  function updateSiteVisibility() {
    const keepVisible=youtube&&(background||(!options.diagnosePiP&&
      (pipVideo!==null||pipHandoff!==null||fullscreenVideo!==null||fullscreenExitVideo()!==null)));
    if (keepVisible && !visibilityPatched) {
      visibilityOriginal=Object.getOwnPropertyDescriptor(document,'visibilityState');hiddenOriginal=Object.getOwnPropertyDescriptor(document,'hidden');
      try {Object.defineProperty(document,'visibilityState',{configurable:true,get:()=> 'visible'});Object.defineProperty(document,'hidden',{configurable:true,get:()=>false});visibilityPatched=true;}catch{}
    } else if (visibilityPatched && !keepVisible) {
      if (visibilityOriginal) Object.defineProperty(document,'visibilityState',visibilityOriginal);else delete document.visibilityState;
      if (hiddenOriginal) Object.defineProperty(document,'hidden',hiddenOriginal);else delete document.hidden;
      visibilityPatched=false;
    }
  }
  function beginInterruption(){
    const video=select();
    if(video&&!video.ended&&(approved.has(video)||inPiP(video)||pipHandoff===video)&&!interruptedPlayback){
      interruptedPlayback={video,src:video.currentSrc,gesture};
    }
  }
  function canResumeInterruption(){
    const pending=interruptedPlayback;
    if(!pending)return false;
    const {video,src}=pending;
    return video.isConnected!==false&&video.currentSrc===src&&!video.ended&&!video.error&&
      (inPiP(video)||pipHandoff===video||inlineVisible(video)||(pageVisible&&background));
  }
  async function endInterruption(resume, explicitlyRequested=false){
    const video=explicitlyRequested?select():canResumeInterruption()?interruptedPlayback.video:null;
    interruptedPlayback=null;
    if(resume&&video?.paused)await startPlayback(video);
    report(true);return state();
  }
  async function startPlayback(video, explicit = false) {
    if(!video.paused)return;
    approve(video);
    if(explicit)rememberYouTubeStart(video);
    await video.play();
  }
  function seekPosition(video, seconds){
    const position=Math.max(0,Math.min(video.duration,seconds));
    const ranges=video.seekable;
    if(!ranges)return position;
    if(!ranges.length)throw new Error('Seeking is not available for this video yet.');
    let closest=ranges.start(0);
    for(let i=0;i<ranges.length;i++){
      const start=ranges.start(i),end=ranges.end(i);
      if(position>=start&&position<=end)return position;
      const edge=position<start?start:end;
      if(Math.abs(edge-position)<Math.abs(closest-position))closest=edge;
    }
    return closest;
  }
  function retireInlineOwner(video) {
    if(document.pictureInPictureElement!==video||inlineRetry?.video!==video||!currentEntry(inlineRetry))return;
    inlineRetry=null;
    dismissedOwner={video,source:video.currentSrc,standard:true,legacy:false};
    legacyPiP=null;
    pipVideo=null;
    presentations.set(video,'inline');
    updatePiPSeekHandler();
  }
  function requestPiP(video) {
    const owner=hasActivePiP();
    const retry=inlineRetry?.video===video&&returnedInline(video);
    if(video.isConnected===false||(!retry&&(owner||inPiP(video)))||!canUsePiP(video)||fullscreenExitVideo()||systemEntry())
      throw new Error('Picture in Picture is not available for this video.');
    if(pendingPiP?.video===video&&pendingPiP.source===video.currentSrc){
      if(!pendingPiP.repeated){pendingPiP.repeated=true;tracePiP('pip-request-coalesced');}
      return pendingPiP.promise;
    }
    if(pendingPiP&&enteringPiP(pendingPiP.video))throw new Error('Picture in Picture is already opening.');
    pendingPiP?.finish(new Error('Picture in Picture request was replaced.'));
    clearFullscreenOrigin();
    if(retry){
      tracePiP('pip-explicit-retry');
      retireInlineOwner(video);
    }
    watchMedia(video);
    beginTransfer(video);
    enteringTransfer(video);
    const promise=new Promise((resolve,reject)=>{
      const request={video,source:video.currentSrc,finish(error,event){
        if(pendingPiP!==request)return;
        pendingPiP=null;
        clearTimeout(timer);
        if(!error&&(video.isConnected===false||video.currentSrc!==request.source))error=new Error('Picture in Picture source changed.');
        if(error){
          if(transferPause?.video===video)transferPause=null;
          if(!pageVisible&&currentEntry(request))stopWhenHidden(video);
          report(true,event);
          reject(error);
        }else{
          if(video.paused)requested.add(video);else approve(video);
          resolve();
        }
      }};
      pendingPiP=request;
      const timer=setTimeout(()=>{
        if(video.isConnected!==false&&inPiP(video)){
          presentationChanged(video);
        }
        if(pendingPiP===request)request.finish(new Error('Picture in Picture did not open.'),'pip-request-timeout');
      },pipTransitionMs);
      report(true);
      try{
        if(video.webkitSupportsPresentationMode?.('picture-in-picture')&&video.webkitSetPresentationMode){
          video.webkitSetPresentationMode('picture-in-picture');
          if(inPiP(video))presentationChanged(video);
        }else if(document.pictureInPictureEnabled&&video.requestPictureInPicture){
          video.requestPictureInPicture().then(()=>{if(pendingPiP===request)presentationChanged(video);},
            error=>request.finish(error,'pip-request-rejected'));
        }else throw new Error('Picture in Picture is not available for this video.');
      }catch(error){
        request.finish(error,'pip-request-rejected');
      }
    });
    if(pendingPiP?.video===video)pendingPiP.promise=promise;
    return promise;
  }
  async function command(body, video = select()) {
    if (!video) throw new Error('No playable video or audio on this page.');
    switch (body?.type) {
      case 'toggle': if(video.paused)await startPlayback(video,true);else stop(video);break;
      case 'play': interruptedPlayback=null;await startPlayback(video,true);break;
      case 'pause': stop(video); break;
      case 'seek': case 'skip': {
        if (typeof body.seconds !== 'number' || !Number.isFinite(body.seconds)) throw new Error('Invalid playback position.');
        if (!Number.isFinite(video.duration)) throw new Error('Seeking is not available for this live stream.');
        const seconds=body.type==='skip'?video.currentTime+Math.max(-600,Math.min(600,body.seconds)):body.seconds;
        const position=seekPosition(video,seconds);
        if(transferPause?.video===video)transferPause=null;
        if(body.type==='seek'&&body.preview===true&&typeof video.fastSeek==='function')video.fastSeek(position);
        else video.currentTime=position;
        if(body.type==='seek'&&body.resume===true&&!video.ended)await startPlayback(video);
        break;
      }
      case 'pip':
        await requestPiP(video);
        break;
      default: throw new Error('Unsupported media command.');
    }
    report(true); return state();
  }
  async function release() {
    if(pipVideo||fullscreenVideo)tracePiP('pip-page-release');
    modeCheck=null;
    pendingPiP?.finish(new Error('Picture in Picture request was cancelled.'));
    const standardOwner=document.exitPictureInPicture&&standardPiP();
    for (const video of document.querySelectorAll('video,audio')) {
      stop(video);
      if (!standardOwner&&video.webkitPresentationMode === 'picture-in-picture') {
        releasing=true;
        try{video.webkitSetPresentationMode?.('inline');}finally{releasing=false;}
      }
    }
    if (standardOwner&&standardPiP()===standardOwner) {
      let result;
      releasing=true;
      try{result=document.exitPictureInPicture();}finally{releasing=false;}
      await result;
    }
    report(true); return state();
  }
  window.__atmaMediaPage={state,element:select,pictureInPictureTarget,downloadURL,command,setBackground,setFullscreenPiPGuard,setPageVisible,setScreenLocked,beginInterruption,canResumeInterruption,endInterruption,release};
  const observer = new MutationObserver(mutations=>{
    if(scanTimer!==undefined||!mutations.some(change=>[...change.addedNodes].some(node=>
      node.nodeType===1&&(node.matches('video,audio')||node.querySelector('video,audio')))))return;
    scanTimer=setTimeout(()=>{scanTimer=undefined;scan();},100);
  });
  observer.observe(document,{childList:true,subtree:true});
  setFullscreenPiPGuard(options.fullscreenPiPGuard);
  setBackground(background); scan(); setInterval(scan,1500);
  window.addEventListener('pagehide',()=>{clearFullscreenOrigin();report(true);});
}
