import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';
const source=new URL('../BrowserUI/assets/site-video-controls.js',import.meta.url);

function fixture({supported=true,fullscreen=true,trustedTypes=false,accent,reducedMotion=false,hostname}={}){
 const nodes=[],calls=[],animations=[],timers=new Map();let counter=0, layoutReads=0;
 class Element extends EventTarget{
  constructor(tag){super();this.tagName=tag.toUpperCase();this.style={setProperty(name,value){this[name]=value;}};this.attributes={};this.children=[];this.hidden=false;this.isConnected=true;}
  setAttribute(name,value){this.attributes[name]=value;}getAttribute(name){return this.attributes[name]||null;}
  append(...children){this.children.push(...children);for(const child of children)child.parentElement=this;}
  attachShadow(){this.shadowRoot=new Element('shadow');return this.shadowRoot;}
  set innerHTML(value){if(trustedTypes)throw new TypeError('This document requires TrustedHTML assignment');this.markup=value;}
  remove(){this.isConnected=false;this.parentElement?.children.splice(this.parentElement.children.indexOf(this),1);}
  getBoundingClientRect(){layoutReads++;return this.rect||{x:0,y:0,left:0,top:0,right:0,bottom:0,width:0,height:0};}
  animate(frames){const animation={target:this,frames,cancel(){this.cancelled=true;}};animations.push(animation);return animation;}
  querySelectorAll(){return this===player&&fullscreen?anchors:[];}
  closest(){return this===video?player:null;}
 }
 const player=new Element('div'),anchor=new Element('button'),video=new Element('video');
 const anchors=[anchor];
 video.rect={x:0,y:40,left:0,top:40,right:390,bottom:260,width:390,height:220};
 anchor.rect={x:346,y:216,left:346,top:216,right:390,bottom:260,width:44,height:44};
 Object.assign(video,{readyState:4,paused:true,ended:false,webkitPresentationMode:'inline',disablePictureInPicture:false});
 anchor.setAttribute('aria-label','Full screen');video.parentElement=player;anchor.parentElement=player;
 const document=new Element('document');document.documentElement=new Element('html');document.documentElement.lang='ru';document.body=new Element('body');
 document.createElement=tag=>{const e=new Element(tag);nodes.push(e);return e;};document.querySelectorAll=selector=>selector.includes('video')?[video]:[];
 document.createElementNS=(_namespace,tag)=>document.createElement(tag);
 const api={pictureInPictureTarget:()=>supported&&video.webkitPresentationMode==='inline'?video:null,async command(body,target){assert.equal(target,video);calls.push(body);video.webkitPresentationMode='picture-in-picture';}};
 const context={document,navigator:{language:'ru'},innerWidth:390,innerHeight:844,Event,console,Date,getComputedStyle:e=>({visibility:'visible',display:'block',opacity:'1',...e.computed}),MutationObserver:class{observe(){}disconnect(){}},setInterval:callback=>{timers.set(++counter,callback);return counter;},clearInterval:id=>timers.delete(id),setTimeout:callback=>{timers.set(++counter,callback);return counter;},clearTimeout:id=>timers.delete(id),requestAnimationFrame:callback=>{callback();return 1;},cancelAnimationFrame(){}};
 context.window=context;context.location={hostname};context.matchMedia=()=>({matches:reducedMotion});context.addEventListener=()=>{};context.removeEventListener=()=>{};context.__atmaMediaPage=api;
 vm.createContext(context);const run=(nextAccent=accent,label)=>{if(fs.existsSync(source))vm.runInContext(`(${fs.readFileSync(source,'utf8')})(${JSON.stringify({accent:nextAccent,label})})`,context);};run();
 return{context,api,video,anchor,nodes,calls,animations,run,layoutReads:()=>layoutReads,tick(){for(const callback of [...timers.values()])callback();},button:()=>nodes.find(n=>n.tagName==='BUTTON'),
  retainHiddenFullscreenButton(){const stale=new Element('button');stale.setAttribute('aria-label','Full screen');stale.parentElement=player;stale.rect=anchor.rect;stale.computed={visibility:'hidden'};anchors.unshift(stale);}};
}

test('PiP pointer feedback scales evenly and preserves synchronous activation',()=>{
 const f=fixture(),button=f.button();
 const press=()=>Object.assign(new Event('pointerdown'),{isPrimary:true,button:0});
 button.dispatchEvent(press());
 assert.equal(f.animations[0].target,button);
 assert.deepEqual(Array.from(f.animations[0].frames,frame=>frame.scale),['1','1.43','1']);
 button.dispatchEvent(new Event('pointercancel'));
 assert.equal(f.animations[0].cancelled,true);
 button.dispatchEvent(press());
 button.dispatchEvent(new Event('click',{cancelable:true}));
 assert.equal(f.calls.length,1);
 const reduced=fixture({reducedMotion:true});
 reduced.button().dispatchEvent(press());
 assert.equal(reduced.animations.length,0);
});

test('rapid pointer moves and scroll events share one positioning pass',()=>{
 const f=fixture();
 let now=1000;
 f.context.Date={now:()=>now};
 const initial=f.layoutReads();
 for(let i=0;i<40;i++){
  f.context.document.dispatchEvent(new Event('pointermove'));
  f.context.document.dispatchEvent(new Event('scroll'));
 }
 assert.equal(f.layoutReads()-initial,2);
 now+=130;
 f.context.document.dispatchEvent(new Event('pointermove'));
 assert.equal(f.layoutReads()-initial,4);
});

test('window button sits immediately left of fullscreen and sends only PiP without resuming a paused video',async()=>{
 const f=fixture(),button=f.button();assert.ok(button,'ATMA window button must be installed');assert.equal(button.hidden,false);
 assert.equal(Number.parseFloat(button.style.left)+44,f.anchor.rect.left);assert.equal(Number.parseFloat(button.style.top),f.anchor.rect.top);
 assert.match(button.getAttribute('aria-label'),/окно|картинк/i);
 button.dispatchEvent(new Event('click',{cancelable:true}));await Promise.resolve();
 assert.deepEqual(JSON.parse(JSON.stringify(f.calls)),[{type:'pip'}]);assert.equal(f.video.paused,true);
 f.tick();assert.equal(button.hidden,true,'Hide the entry button after actual PiP starts');
});

test('PiP uses the ATMA interface language independently of the website',()=>{
 const f=fixture(),button=f.button();
 f.run(undefined,'Bild-in-Bild');
 assert.equal(f.button(),button);
 assert.equal(button.getAttribute('aria-label'),'Bild-in-Bild');
 f.context.__atmaVideoControls.setLabel('画中画');
 assert.equal(button.title,'画中画');
 f.run();
 assert.equal(button.getAttribute('aria-label'),'画中画');
});

test('hide PiP with site controls and restore it when controls return',()=>{
 const f=fixture({supported:false});assert.ok(f.button());assert.equal(f.button().hidden,true);
 const visible=fixture();visible.video.paused=false;visible.context.Date={now:()=>Number.MAX_SAFE_INTEGER};
 visible.anchor.computed={visibility:'hidden'};visible.tick();assert.equal(visible.button().hidden,true);
 visible.anchor.computed={};visible.retainHiddenFullscreenButton();visible.tick();assert.equal(visible.button().hidden,false);
 assert.equal(Number.parseFloat(visible.button().style.left)+44,visible.anchor.rect.left);
 visible.anchor.computed={};visible.video.rect={...visible.video.rect,top:-400,bottom:-180};visible.tick();assert.equal(visible.button().hidden,true);
});

test('mobile YouTube keeps PiP aligned to the bottom control row after hiding its controls',()=>{
 const f=fixture({hostname:'m.youtube.com'}),button=f.button();
 const assertPosition=()=>{
  assert.equal(button.hidden,false);
  assert.equal(button.style.left,'274px');
  assert.equal(button.style.top,'186px');
 };
 assertPosition();
 f.video.paused=false;
 f.context.Date={now:()=>Number.MAX_SAFE_INTEGER};
 f.anchor.computed={visibility:'hidden'};
 f.tick();assertPosition();
 f.anchor.computed={};
 f.context.document.dispatchEvent(new Event('touchstart'));
 assertPosition();
});

test('PiP repeatedly returns to the video even if only the stale fullscreen button remains',()=>{
 const f=fixture(),button=f.button();
 let now=Date.now();
 f.context.Date={now:()=>now};
 f.video.paused=false;
 for(let cycle=0;cycle<20;cycle++){
  button.dispatchEvent(new Event('click',{cancelable:true}));
  f.tick();
  assert.equal(button.hidden,true);
  now+=6000;
  f.anchor.computed={visibility:'hidden'};
  f.video.webkitPresentationMode='inline';
  f.context.document.dispatchEvent(new Event('webkitpresentationmodechanged'));
  assert.equal(button.hidden,false);
  assert.ok(Number.parseFloat(button.style.top)+44<=f.video.rect.bottom-72);
 }
 assert.equal(f.calls.length,20);
});

test('mobile YouTube restores one real button over the current video after native PiP returns',()=>{
 const f=fixture({hostname:'m.youtube.com'}),{context,video}=f;
 const {document}=context,button=f.button(),host=f.nodes.find(node=>node.id==='atma-video-controls');
 delete context.__atmaMediaPage;
 Object.assign(video,{webkitSupportsPresentationMode:()=>true,querySelectorAll:()=>[],getAttribute:()=>null});
 const media=new URL('../BrowserUI/assets/site-media.js',import.meta.url);
 vm.runInContext('('+fs.readFileSync(media,'utf8')+')()',context);
 const fire=type=>{video.dispatchEvent(new Event(type));document.dispatchEvent(new Event(type));};
 video.webkitPresentationMode='fullscreen';fire('webkitbeginfullscreen');
 assert.equal(button.hidden,true);
 video.webkitPresentationMode='picture-in-picture';fire('webkitpresentationmodechanged');
 assert.equal(button.hidden,true);
 document.pictureInPictureElement={isConnected:false};
 document.fullscreenElement=document.createElement('section');
 document.fullscreenElement.isConnected=false;
 video.webkitPresentationMode='inline';fire('leavepictureinpicture');
 assert.equal(button.hidden,false);
 assert.equal(host.parentElement,document.documentElement);
 assert.equal(button.style.left,'274px');
 assert.equal(button.style.top,'186px');
 assert.equal(f.nodes.filter(n=>n.tagName==='BUTTON').length,1);
 video.webkitSetPresentationMode=mode=>{f.calls.push(mode);video.webkitPresentationMode=mode;};
 button.dispatchEvent(new Event('click',{cancelable:true}));
 assert.deepEqual(f.calls,['picture-in-picture']);
 f.tick();
 assert.equal(button.hidden,true);
 assert.equal(video.paused,true);
});

test('native video controls get a nearby window button and reinstall does not duplicate controls',()=>{
 const f=fixture({fullscreen:false});assert.ok(f.button());assert.equal(f.button().hidden,false);
 const x=Number.parseFloat(f.button().style.left);assert.ok(x>=0&&x+44<=f.video.rect.right);
 assert.ok(Number.parseFloat(f.button().style.top)+44<=f.video.rect.bottom-72,'Do not cover the native control bar or timeline');
 f.run();assert.equal(f.nodes.filter(n=>n.tagName==='BUTTON').length,1);
});

test('a stale fullscreen video element never becomes the parent of the inline PiP button',()=>{
 const f=fixture({hostname:'m.youtube.com'}),host=f.nodes.find(node=>node.id==='atma-video-controls');
 f.context.document.fullscreenElement=f.video;
 f.tick();
 assert.equal(host.parentElement,f.context.document.documentElement);
 const player=f.video.parentElement;
 player.contains=element=>element===f.video;
 f.context.document.fullscreenElement=player;
 f.tick();
 assert.equal(host.parentElement,player);
 f.context.document.fullscreenElement=null;
 f.tick();
 assert.equal(host.parentElement,f.context.document.documentElement);
});

test('30 mobile YouTube system PiP and rapid-tap cycles keep one usable overlay and user playback intent',async()=>{
 const f=fixture({hostname:'m.youtube.com'}),{context,video}=f;
 const {document}=context,button=f.button(),host=f.nodes.find(node=>node.id==='atma-video-controls');
 let now=5000,plays=0,pauses=0;
 context.Date={now:()=>now};
 delete context.__atmaMediaPage;
 Object.assign(video,{duration:800,currentTime:10,webkitSupportsPresentationMode:()=>true,
    play(){plays++;this.paused=false;return Promise.resolve();},pause(){pauses++;this.paused=true;},
    webkitSetPresentationMode(mode){f.calls.push(mode);this.webkitPresentationMode=mode;}});
 const media=new URL('../BrowserUI/assets/site-media.js',import.meta.url);
 vm.runInContext('('+fs.readFileSync(media,'utf8')+')()',context);
 const api=context.__atmaMediaPage;
 const fire=type=>{video.dispatchEvent(new Event(type));document.dispatchEvent(new Event(type));};
 const tap=()=>button.dispatchEvent(new Event('click',{cancelable:true}));
 for(let cycle=0;cycle<30;cycle++){
   now+=2000;
   if(video.paused)await api.command({type:'play'});
   const paused=cycle%3===0;
   video.currentTime=cycle*10+12;
   video.webkitPresentationMode='fullscreen';fire('webkitbeginfullscreen');
   if(paused)await api.command({type:'pause'});
   const before=[plays,pauses];
   video.webkitPresentationMode='inline';fire('webkitendfullscreen');
   tap();tap();
   assert.equal(f.calls.length,cycle,'fullscreen exit must not race system PiP');
   video.webkitPresentationMode='picture-in-picture';document.pictureInPictureElement=video;
   fire('enterpictureinpicture');fire('webkitpresentationmodechanged');
   assert.equal(button.hidden,true);
   now+=700;
   if(cycle%2===0)document.pictureInPictureElement=null;
   video.webkitPresentationMode='inline';fire('leavepictureinpicture');
   now+=180;f.tick();
   assert.equal(button.hidden,false);
   assert.equal(host.parentElement,document.documentElement);
   assert.equal(f.nodes.filter(n=>n.tagName==='BUTTON').length,1);
   tap();tap();tap();
   assert.equal(f.calls.length,cycle+1);
   video.webkitPresentationMode='inline';document.pictureInPictureElement=null;
   fire('leavepictureinpicture');
   for(let i=0;i<4;i++){now+=48;tap();}
   assert.equal(f.calls.length,cycle+1,'ignore a burst of taps during the same launch');
   assert.equal(video.paused,paused);
   assert.equal(video.currentTime,cycle*10+12);
   assert.deepEqual([plays,pauses],before);
 }
});

test('the native fallback hides when idle and returns on input',()=>{
 const f=fixture({fullscreen:false});
 f.video.paused=false;
 f.context.Date={now:()=>Number.MAX_SAFE_INTEGER};
 f.tick();
 assert.equal(f.button().hidden,true);
 f.context.document.dispatchEvent(new Event('touchstart'));
 assert.equal(f.button().hidden,false);
});

test('strict Trusted Types pages install controls without unsafe HTML assignment',()=>{
 const f=fixture({trustedTypes:true});assert.ok(f.button());assert.equal(f.button().hidden,false);
 assert.equal(typeof f.context.__atmaVideoControls.refresh,'function');
});

test('the PiP button uses the app accent and updates existing controls without rebuilding',()=>{
 const f=fixture({accent:'#68b7ff'}),button=f.button();
 assert.equal(button.style['--atma-pip-accent'],'#68b7ff');
 f.context.__atmaVideoControls.setAccent('#444cc5');
 assert.equal(button.style['--atma-pip-accent'],'#444cc5');
 f.run('#e60218');
 assert.equal(button.style['--atma-pip-accent'],'#e60218');
 f.context.__atmaVideoControls.setAccent('url(https://example.invalid/)');
 assert.equal(button.style['--atma-pip-accent'],'#e60218');
 assert.equal(f.nodes.filter(n=>n.tagName==='BUTTON').length,1);
});
