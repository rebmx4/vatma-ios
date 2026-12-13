function installAtmaVideoControls({accent,shineCSS='',label}={}) {
  if (window.__atmaVideoControls?.version===4) {
    window.__atmaVideoControls.setAccent(accent);
    window.__atmaVideoControls.setLabel?.(label);
    window.__atmaVideoControls.refresh();
    return;
  }
  window.__atmaVideoControls?.dispose();
  const host=document.createElement('div'),root=host.attachShadow({mode:'open'});
  host.id='atma-video-controls';
  const style=document.createElement('style'),button=document.createElement('button');
  style.textContent=`${shineCSS}
    :host{all:initial!important;position:fixed!important;inset:0!important;pointer-events:none!important;z-index:2147483647!important;display:block!important}
    button{all:unset;box-sizing:border-box;position:fixed;width:44px;height:44px;display:flex;align-items:center;justify-content:center;border-radius:10px;--atma-pip-accent:#68b7ff;background:#0008;background:color-mix(in srgb,var(--atma-pip-accent) 30%,#000b);box-shadow:inset 0 0 0 1px color-mix(in srgb,var(--atma-pip-accent) 78%,white);color:white;cursor:pointer;pointer-events:auto;touch-action:manipulation;-webkit-tap-highlight-color:transparent}
    @media(prefers-color-scheme:dark){button{--atma-pip-accent:#444cc5}}
    .pip-shine{overflow:hidden;--shine-delay:220ms}
    button:focus-visible{outline:2px solid white;outline-offset:-3px}button:active{background:color-mix(in srgb,var(--atma-pip-accent) 48%,#000b)}button[hidden]{display:none!important}
    svg{width:34px;height:34px;fill:none;stroke:currentColor;stroke-width:2;stroke-linejoin:round;pointer-events:none;filter:drop-shadow(0 1px 2px #0009)}
  `;
  button.type='button';button.id='atma-pip-button';button.className='pip-shine';button.hidden=true;
  function setLabel(value){
    if(typeof value!=='string'||!value)return;
    button.setAttribute('aria-label',value);button.title=value;
  }
  const russian=/^ru\b/i.test(document.documentElement?.lang||navigator.language||'');
  setLabel(label||(russian?'Картинка в картинке':'Picture in Picture'));
  const svg=document.createElementNS('http://www.w3.org/2000/svg','svg');
  svg.setAttribute('viewBox','0 0 28 28');svg.setAttribute('aria-hidden','true');
  for(const attributes of [{x:3,y:5,width:22,height:18,rx:2.5},{x:13,y:13,width:9,height:7,rx:1,fill:'currentColor',stroke:'none'}]){
    const rect=document.createElementNS('http://www.w3.org/2000/svg','rect');
    for(const [key,value]of Object.entries(attributes))rect.setAttribute(key,String(value));svg.append(rect);
  }
  button.append(svg);
  root.append(style,button);
  function setAccent(color){
    if(typeof color==='string' && /^#[0-9a-f]{6}$/i.test(color))button.style.setProperty('--atma-pip-accent',color);
  }
  setAccent(accent);
  let lastInteraction=Date.now(),queued=false,frame,stopped=false,pressAnimation,positionedVideo;
  const presses=new WeakMap();
  const listeners=[];
  function listen(target,type,callback,capture=false){target.addEventListener(type,callback,{passive:true,capture});listeners.push(()=>target.removeEventListener(type,callback,capture));}
  function visible(element,stop){
    for(let e=element;e&&e!==stop;e=e.parentElement){const s=getComputedStyle(e);if(s.display==='none'||s.visibility==='hidden'||Number(s.opacity)===0)return false;}
    return true;
  }
  function placeButton(){
    const video=window.__atmaMediaPage?.pictureInPictureTarget?.();
    if(!video)return null;
    const r=video.getBoundingClientRect();
    if(r.width<100||r.height<64||r.bottom<=0||r.top>=innerHeight||r.right<=0||r.left>=innerWidth||!visible(video))return null;
    const player=video.closest('.player-container,#player-container-id,ytm-player')||video.closest('.html5-video-player,#player')||video.parentElement;
    const mobileYouTube=window.location?.hostname==='m.youtube.com';
    const candidates=mobileYouTube?[]:[...(player?.querySelectorAll('.ytp-fullscreen-button,.fullscreen-button,.player-controls-fullscreen-button,button[aria-label],[role="button"][aria-label],button[title]')||[])];
    const fullscreen=candidates.filter(e=>/fullscreen|full screen|полноэкран|на весь экран/i.test(`${e.className} ${e.getAttribute('aria-label')} ${e.getAttribute('title')}`));
    const f=fullscreen.filter(e=>visible(e)).map(e=>e.getBoundingClientRect()).find(rect=>{
      const x=rect.left+rect.width/2,y=rect.top+rect.height/2;
      return rect.width>0&&rect.height>0&&x>=r.left&&x<=r.right&&y>=r.top&&y<=r.bottom;
    });
    let left,top;
    if(mobileYouTube){
      // Match the mobile control row without jumping when YouTube hides or rebuilds it.
      left=Math.max(r.left,r.right-116);
      top=Math.max(r.top,r.bottom-74);
    }else if(f){
      left=f.left-44;top=f.top+(f.height-44)/2;
    }else{
      // YouTube may keep a stale fullscreen button. Anchor to the video until its controls return.
      if((!video.paused&&Date.now()-lastInteraction>3200)||r.height<128)return null;
      left=Math.max(r.left,r.right-136);top=r.bottom-122;
    }
    left=Math.max(0,Math.min(innerWidth-44,left));top=Math.max(0,Math.min(innerHeight-44,top));
    button.style.left=`${Math.round(left)}px`;button.style.top=`${Math.round(top)}px`;
    const fullscreenHost=document.fullscreenElement;
    // A video element does not render its children. On iOS a fullscreen
    // reference may also briefly point to an old, unrelated player.
    const container=fullscreenHost&&fullscreenHost!==video&&fullscreenHost.isConnected!==false&&
      fullscreenHost.contains?.(video)?fullscreenHost:document.documentElement;
    if(host.parentElement!==container)container.append(host);
    return video;
  }
  function render(){
    if(stopped)return;
    positionedVideo=placeButton();
    button.hidden=!positionedVideo;
  }
  function schedule(){if(!queued&&!stopped){queued=true;frame=requestAnimationFrame(()=>{queued=false;render();});}}
  function interact(){lastInteraction=Date.now();schedule();}
  function animatePress(){
    if(button.hidden||window.matchMedia?.('(prefers-reduced-motion: reduce)').matches)return;
    pressAnimation?.cancel();
    pressAnimation=button.animate?.([
      {scale:'1',filter:'brightness(1)',offset:0,easing:'cubic-bezier(.16,1,.3,1)'},
      {scale:'1.43',filter:'brightness(1.32) drop-shadow(0 1px 7px rgba(255,255,255,.52))',offset:0.30,easing:'cubic-bezier(.16,1,.3,1)'},
      {scale:'1',filter:'brightness(1)',offset:1}
    ],{duration:278});
  }
  listen(button,'pointerdown',event=>{if(event.isPrimary&&event.button===0)animatePress();});
  listen(button,'pointercancel',()=>pressAnimation?.cancel());
  listen(button,'keydown',event=>{if(!event.repeat&&(event.key==='Enter'||event.key===' '))animatePress();});
  button.addEventListener('click',event=>{
    event.preventDefault();event.stopPropagation();
    const target=window.__atmaMediaPage.pictureInPictureTarget();
    if(!target||target!==positionedVideo){schedule();return;}
    const now=Date.now(),lastPress=presses.get(target);
    if(lastPress&&lastPress.source===target.currentSrc&&now>=lastPress.time&&now-lastPress.time<450)return;
    presses.set(target,{source:target.currentSrc,time:now});
    // Call before yielding so the browser retains the actual user activation.
    const operation=window.__atmaMediaPage.command({type:'pip'},target);
    Promise.resolve(operation).catch(()=>{}).finally(schedule);
  });
  for(const event of ['pointerdown','touchstart'])listen(document,event,interact,true);
  // Layout reads are throttled while a scroll or drag produces many pointer moves.
  let lastPositionRefresh=0;
  function reposition(){
    const now=Date.now();
    if(now-lastPositionRefresh<120)return;
    lastPositionRefresh=now;
    schedule();
  }
  listen(document,'pointermove',()=>{lastInteraction=Date.now();reposition();},true);
  listen(document,'scroll',reposition,true);
  for(const event of ['fullscreenchange','visibilitychange'])listen(document,event,schedule);
  for(const event of ['webkitpresentationmodechanged','webkitendfullscreen','leavepictureinpicture'])listen(document,event,interact,true);
  for(const event of ['webkitbeginfullscreen','enterpictureinpicture','loadedmetadata'])listen(document,event,schedule,true);
  listen(window,'pageshow',interact);
  listen(window,'resize',reposition);
  const timer=setInterval(render,500);
  window.__atmaVideoControls={version:4,refresh:render,setAccent,setLabel,dispose(){stopped=true;clearInterval(timer);cancelAnimationFrame(frame);pressAnimation?.cancel();for(const remove of listeners)remove();host.remove();delete window.__atmaVideoControls;}};
  render();
}
