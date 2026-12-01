function installAtmaVideoControls({accent,shineCSS=''}={}) {
  if (window.__atmaVideoControls?.version===2) {
    window.__atmaVideoControls.setAccent(accent);
    window.__atmaVideoControls.refresh();
    return;
  }
  window.__atmaVideoControls?.dispose();
  const host=document.createElement('div'),root=host.attachShadow({mode:'open'});
  host.id='atma-video-controls';
  const style=document.createElement('style'),button=document.createElement('button');
  const russian=/^ru\b/i.test(document.documentElement?.lang||navigator.language||'');
  style.textContent=`${shineCSS}
    :host{all:initial!important;position:fixed!important;inset:0!important;pointer-events:none!important;z-index:2147483647!important;display:block!important}
    button{all:unset;box-sizing:border-box;position:fixed;width:44px;height:44px;display:flex;align-items:center;justify-content:center;border-radius:10px;--atma-pip-accent:#68b7ff;background:#0008;background:color-mix(in srgb,var(--atma-pip-accent) 30%,#000b);box-shadow:inset 0 0 0 1px color-mix(in srgb,var(--atma-pip-accent) 78%,white);color:white;cursor:pointer;pointer-events:auto;touch-action:manipulation;-webkit-tap-highlight-color:transparent}
    @media(prefers-color-scheme:dark){button{--atma-pip-accent:#444cc5}}
    .pip-shine{overflow:hidden;--shine-delay:220ms}
    button:focus-visible{outline:2px solid white;outline-offset:-3px}button:active{background:color-mix(in srgb,var(--atma-pip-accent) 48%,#000b)}button[hidden]{display:none!important}
    svg{width:34px;height:34px;fill:none;stroke:currentColor;stroke-width:2;stroke-linejoin:round;pointer-events:none;filter:drop-shadow(0 1px 2px #0009)}
  `;
  button.type='button';button.id='atma-pip-button';button.className='pip-shine';button.hidden=true;
  button.setAttribute('aria-label',russian?'Маленькое окно — картинка в картинке':'Floating window — Picture in Picture');
  button.title=button.getAttribute('aria-label');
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
  let lastInteraction=Date.now(),queued=false,frame,stopped=false;
  const listeners=[];
  function listen(target,type,callback){target.addEventListener(type,callback,{passive:true});listeners.push(()=>target.removeEventListener(type,callback));}
  function visible(element,stop){
    for(let e=element;e&&e!==stop;e=e.parentElement){const s=getComputedStyle(e);if(s.display==='none'||s.visibility==='hidden'||Number(s.opacity)===0)return false;}
    return true;
  }
  function placeButton(){
    const media=window.__atmaMediaPage,video=media?.element?.(),state=media?.state();
    if(!video||video.tagName!=='VIDEO'||video.disablePictureInPicture||!state?.pipAvailable||state.pip||video.webkitDisplayingFullscreen)return false;
    const r=video.getBoundingClientRect();
    if(r.width<100||r.height<64||r.bottom<=0||r.top>=innerHeight||r.right<=0||r.left>=innerWidth||!visible(video))return false;
    const player=video.closest('.player-container,#player-container-id,ytm-player')||video.closest('.html5-video-player,#player')||video.parentElement;
    const candidates=[...player.querySelectorAll('.ytp-fullscreen-button,.fullscreen-button,.player-controls-fullscreen-button,button[aria-label],[role="button"][aria-label],button[title]')];
    const fullscreen=candidates.find(e=>/fullscreen|full screen|полноэкран|на весь экран/i.test(`${e.className} ${e.getAttribute('aria-label')} ${e.getAttribute('title')}`));
    let left,top;
    if(fullscreen){
      const f=fullscreen.getBoundingClientRect();
      if(f.width<1||f.height<1||!visible(fullscreen))return false;
      left=f.left-44;top=f.top+(f.height-44)/2;
    }else{
      // Native controls live in a closed shadow tree. Keep the fallback above
      // their control bar instead of covering playback or the seek timeline.
      if(!video.paused&&Date.now()-lastInteraction>3200)return false;
      if(r.height<128)return false;
      left=r.right-136;top=r.bottom-122;
    }
    left=Math.max(0,Math.min(innerWidth-44,left));top=Math.max(0,Math.min(innerHeight-44,top));
    button.style.left=`${Math.round(left)}px`;button.style.top=`${Math.round(top)}px`;
    const container=document.fullscreenElement||document.documentElement;
    if(host.parentElement!==container)container.append(host);
    return true;
  }
  function render(){
    if(!stopped)button.hidden=!placeButton();
  }
  function schedule(){if(!queued&&!stopped){queued=true;frame=requestAnimationFrame(()=>{queued=false;render();});}}
  function interact(){lastInteraction=Date.now();schedule();}
  button.addEventListener('click',event=>{
    event.preventDefault();event.stopPropagation();
    // Call before yielding so the browser retains the actual user activation.
    const operation=window.__atmaMediaPage.command({type:'pip'});
    Promise.resolve(operation).catch(()=>{}).finally(schedule);
  });
  for(const event of ['pointerdown','pointermove','touchstart'])listen(document,event,interact);
  for(const event of ['scroll','fullscreenchange'])listen(document,event,schedule);
  listen(window,'resize',schedule);
  const timer=setInterval(render,500);
  window.__atmaVideoControls={version:2,refresh:render,setAccent,dispose(){stopped=true;clearInterval(timer);cancelAnimationFrame(frame);for(const remove of listeners)remove();host.remove();delete window.__atmaVideoControls;}};
  render();
}
