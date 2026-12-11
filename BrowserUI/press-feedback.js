const controlSelector='button,select,summary,[role="button"],[role="tab"],[role="menuitem"],[role="switch"],input[type="button"],input[type="submit"],input[type="reset"]';
const light='brightness(1.14) drop-shadow(0 1px 5px rgba(255,255,255,.26))';
const glass='brightness(1.32) drop-shadow(0 1px 7px rgba(255,255,255,.52))';
const easeOut='cubic-bezier(.16,1,.3,1)';

export function installPressFeedback({menuDelay, editDelay}) {
  const reduceMotion=matchMedia('(prefers-reduced-motion: reduce)');
  const releases=new WeakMap();
  let press;

  function release(immediate=false) {
    if(!press)return;
    const {button,animation,started,scale,filter}=press;
    press=null;
    const settle=()=>{
      releases.delete(button);
      const style=getComputedStyle(button);
      const from={scale:style.scale,filter:style.filter};
      animation.cancel();
      if(button.isConnected&&!reduceMotion.matches){
        const rebound=button.animate([from,{scale,filter}],{duration:195,easing:easeOut});
        const clear=()=>{button.removeAttribute('data-press-active');releases.delete(button);};
        const cancel=()=>{rebound.cancel();clear();};
        releases.set(button,cancel);
        rebound.onfinish=()=>{if(releases.get(button)===cancel)clear();};
      }else button.removeAttribute('data-press-active');
    };
    const delay=immediate?0:Math.max(0,86-(performance.now()-started));
    if(delay){
      const timer=setTimeout(settle,delay);
      releases.set(button,()=>{clearTimeout(timer);animation.cancel();button.removeAttribute('data-press-active');releases.delete(button);});
    }else settle();
  }

  document.addEventListener('pointerdown',event=>{
    if(!event.isPrimary||event.button!==0||reduceMotion.matches)return;
    const target=event.target;
    const linked=target.closest?.('label')?.control;
    const control=target.closest?.(controlSelector)||(linked?.matches(controlSelector)?linked:null);
    const field=!control&&target.closest?.('[data-press-input]');
    // A transformed text field moves the native selection and edit-menu anchor.
    if(field&&target.matches('input,textarea,[contenteditable]'))return;
    const button=control||field||target.closest?.('.app-item')?.querySelector('.app-tile');
    if(!button?.animate||button.matches(':disabled,[aria-disabled="true"],.scrim,.desktop-search-dismiss'))return;
    release(true);
    releases.get(button)?.();
    const {scale,filter}=getComputedStyle(button);
    const icon=button.matches('.app-tile')&&!button.closest('.desktop-suggestions-grid');
    const width=button.offsetWidth||44;
    const peak=field?Math.min(1.13,1+22/width):Math.min(1.43,1+31/width);
    const frames=icon?[
      {scale,filter,offset:0,easing:easeOut},
      {scale:'1.05',filter:light,offset:0.10,easing:'ease'},
      {scale:'1.16',filter:light,offset:menuDelay/editDelay,easing:'ease-out'},
      {scale:'1.22',filter:glass,offset:1}
    ]:[
      {scale,filter,offset:0,easing:easeOut},
      {scale:String(peak),filter:glass,offset:0.66},
      {scale:String(1+(peak-1)*.79),filter:light,offset:1}
    ];
    const animation=button.animate(frames,{duration:icon?editDelay:126,fill:'forwards'});
    button.setAttribute('data-press-active','');
    press={button,animation,scale,filter,started:performance.now(),pointerId:event.pointerId,x:event.clientX,y:event.clientY};
  },true);
  document.addEventListener('pointermove',event=>{
    if(event.pointerId===press?.pointerId&&Math.hypot(event.clientX-press.x,event.clientY-press.y)>(event.pointerType==='touch'?13:7))release(true);
  },true);
  document.addEventListener('pointerup',event=>{if(event.pointerId===press?.pointerId)release();},true);
  document.addEventListener('pointercancel',event=>{if(event.pointerId===press?.pointerId)release(true);},true);
  window.addEventListener('blur',()=>release(true));
  document.addEventListener('visibilitychange',()=>{if(document.hidden)release(true);});
}
