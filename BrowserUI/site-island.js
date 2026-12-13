// Only the bundled browser chrome sends geometry. The website has a separate WKWebView.
export function observeSiteIsland(api) {
  const island=document.getElementById('site-island');
  if(!island)return;
  const body=document.body, overlay=document.getElementById('overlay');
  const opaque=matchMedia('(prefers-reduced-transparency: reduce)');
  let revision=0,frame=0,last='',retries=0;
  function measure(){
    frame=0;
    const show=body.dataset.surface==='site'&&body.dataset.webApp!=='true'&&
      overlay.hidden&&document.activeElement!==document.getElementById('address')&&!opaque.matches;
    const bounds=show?island.getBoundingClientRect():null;
    const visible=Boolean(bounds?.width&&bounds.height);
    const geometry=visible?{visible,x:bounds.x,y:bounds.y,width:bounds.width,height:bounds.height,
      viewportWidth:innerWidth,viewportHeight:innerHeight,radius:parseFloat(getComputedStyle(island).borderTopLeftRadius)||30}:{visible};
    const key=JSON.stringify([geometry,body.dataset.theme,body.dataset.glass]);
    if(last===key)return;
    if(last)retries=0;
    last=key;
    const request=++revision;
    delete body.dataset.nativeIsland;
    api('appearance/island',geometry).then(active=>{
      if(request!==revision||!visible)return;
      if(active===true)body.dataset.nativeIsland='true';
      else if(active==='deferred'&&retries++<3){
        last='';
        schedule();
      }
    }).catch(()=>{if(request===revision)last='';});
  }
  function schedule(){if(!frame)frame=requestAnimationFrame(measure);}
  const changes=new MutationObserver(schedule);
  changes.observe(body,{attributes:true,attributeFilter:['data-surface','data-theme','data-glass','data-web-app']});
  changes.observe(overlay,{attributes:true,attributeFilter:['hidden']});
  new ResizeObserver(schedule).observe(island);
  for(const name of ['focusin','focusout','resize','pageshow'])window.addEventListener(name,schedule);
  opaque.addEventListener('change',schedule);
  schedule();
}
