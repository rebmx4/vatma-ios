// Only the bundled browser chrome sends geometry. The website has a separate WKWebView.
export function observeSiteIsland(api) {
  const island=document.getElementById('site-island');
  if(!island)return;
  const body=document.body, overlay=document.getElementById('overlay');
  const pill=document.getElementById('shortcut-domain');
  const opaque=matchMedia('(prefers-reduced-transparency: reduce), (prefers-contrast: more)');
  let revision=0,frame=0,last='',retries=0;
  function measure(){
    frame=0;
    const webApp=body.dataset.webApp==='true', collapsed=webApp&&body.dataset.controlsCollapsed==='true';
    const show=body.dataset.surface==='site'&&overlay.hidden&&document.activeElement!==document.getElementById('address');
    const target=collapsed?pill:island;
    // Press feedback briefly scales the button. A state poll during that
    // animation must not resize the underlying material or its touch region.
    if(show&&collapsed&&pill.hasAttribute('data-press-active'))return;
    const bounds=show?target.getBoundingClientRect():null;
    const visible=Boolean(bounds?.width&&bounds.height);
    // Even an opaque fallback needs a hit region so the website receives taps outside it.
    const geometry=visible?{visible,webApp,collapsed,opaque:opaque.matches,
      x:bounds.x,y:bounds.y,width:bounds.width,height:bounds.height,
      viewportWidth:innerWidth,viewportHeight:innerHeight,radius:parseFloat(getComputedStyle(target).borderTopLeftRadius)}:{visible};
    if(visible&&webApp&&body.dataset.toolbarMoving==='true')geometry.moving=true;
    const key=JSON.stringify([geometry,body.dataset.theme,body.dataset.glass]);
    if(last===key)return;
    if(last)retries=0;
    last=key;
    const request=++revision;
    // Keep the native plate while its geometry is being adjusted.
    const useGlass=visible&&!opaque.matches&&!webApp;
    if(!useGlass)delete body.dataset.nativeIsland;
    api('appearance/island',geometry).then(active=>{
      if(request!==revision||!visible)return;
      if(active===true&&useGlass)body.dataset.nativeIsland='true';
      else{
        delete body.dataset.nativeIsland;
        if(active==='deferred'){
          // A rotation or keyboard change can take more than three frames.
          // Leave the next resize or state notification free to try again.
          last='';
          if(retries++<3)schedule();
        }
      }
    }).catch(()=>{if(request===revision){delete body.dataset.nativeIsland;last='';}});
  }
  function schedule(){if(!frame)frame=requestAnimationFrame(measure);}
  const changes=new MutationObserver(schedule);
  changes.observe(body,{attributes:true,attributeFilter:['data-surface','data-theme','data-glass','data-web-app','data-controls-collapsed','data-toolbar-moving','class']});
  changes.observe(overlay,{attributes:true,attributeFilter:['hidden']});
  changes.observe(pill,{attributes:true,attributeFilter:['data-press-active']});
  new ResizeObserver(schedule).observe(island);
  new ResizeObserver(()=>{if(body.dataset.controlsCollapsed==='true')schedule();}).observe(pill);
  for(const name of ['focusin','focusout','resize','pageshow'])window.addEventListener(name,schedule);
  opaque.addEventListener('change',schedule);
  schedule();
}
