import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';
const path=new URL('../BrowserUI/assets/site-media.js',import.meta.url);
test('download offers a direct media file and skips live, protected or manifest sources',()=>{
 const {api,video}=setup();
 Object.assign(video,{currentSrc:'https://cdn.example/video?id=123',querySelectorAll:()=>[],getAttribute:()=>null});
 assert.equal(api.downloadURL(),video.currentSrc);
 assert.equal(api.state().downloadable,true);
 for(const currentSrc of ['blob:https://example/id','https://cdn.example/live.m3u8?token=1','https://example/video.mpd','file:///video']){
  video.currentSrc=currentSrc;
  assert.equal(api.state().downloadable,false);
 }
 video.currentSrc='https://example/live';
 video.querySelectorAll=()=>[{src:video.currentSrc,type:'application/vnd.apple.mpegurl'}];
 assert.equal(api.downloadURL(),null);
 video.querySelectorAll=()=>[];video.mediaKeys={};
 assert.equal(api.downloadURL(),null);
});
function setup({queuedMediaEvents=false,mediaDevices,mediaSession,hostname='example.invalid',diagnosePiP=false,fullscreenPiPGuard=false,exitPiP}={}){
 const listeners=new Map(),pendingMediaEvents=[],timers=new Map();
 let nextTimer=0, observer;
 const drainTimers=(maxDelay=Infinity)=>{for(const [id,{callback,delay}] of [...timers]){
  if(delay>maxDelay||!timers.delete(id))continue;
  callback();
 }};
 const emit=(target,type)=>{const fire=()=>target.dispatchEvent(new Event(type));if(queuedMediaEvents)pendingMediaEvents.push(fire);else fire();};
 class Media extends EventTarget {addEventListener(type,callback,...args){if(!listeners.has(type))listeners.set(type,[]);listeners.get(type).push(callback);super.addEventListener(type,callback,...args);}play(){const changed=this.paused;this.paused=false;if(changed)emit(this,'play');return Promise.resolve();}pause(){if(this.paused)return;this.paused=true;emit(this,'pause');}}
 const video=new Media();Object.assign(video,{tagName:'VIDEO',paused:true,ended:false,currentTime:20,duration:100,readyState:4,videoWidth:640,videoHeight:360,webkitPresentationMode:'inline',getBoundingClientRect:()=>({width:640,height:360}),webkitSupportsPresentationMode:()=>true,webkitSetPresentationMode(mode){this.webkitPresentationMode=mode;}});
 const inputs=new Map(),document=new EventTarget(),addInput=document.addEventListener.bind(document);document.addEventListener=(type,callback,...args)=>{if(!inputs.has(type))inputs.set(type,[]);inputs.get(type).push(callback);addInput(type,callback,...args);};Object.assign(document,{title:'Fixture video',readyState:'complete',querySelectorAll:()=>[video],pictureInPictureEnabled:false});
 let hidden=false;
 if(hostname==='m.youtube.com')Object.defineProperty(document,'hidden',{configurable:true,get:()=>hidden});
 const context={document,HTMLMediaElement:Media,DOMException,navigator:{userActivation:{isActive:false},mediaDevices,mediaSession},location:{hostname},MutationObserver:class{constructor(callback){observer=callback;}observe(){}disconnect(){}},setInterval:()=>1,clearInterval(){},setTimeout(callback,delay=0){timers.set(++nextTimer,{callback,delay});return nextTimer;},clearTimeout(id){timers.delete(id);},Event,URL,console};context.window=context;context.addEventListener=()=>{};context.removeEventListener=()=>{};
 if(exitPiP)document.exitPictureInPicture=exitPiP;
 if(diagnosePiP){
   context.HTMLVideoElement=Media;
   Media.prototype.webkitSetPresentationMode=video.webkitSetPresentationMode;
   delete video.webkitSetPresentationMode;
 }
 vm.createContext(context);if(fs.existsSync(path))vm.runInContext(`(${fs.readFileSync(path,'utf8')})({background:true,diagnosePiP:${diagnosePiP},fullscreenPiPGuard:${fullscreenPiPGuard}})`,context);
 return{context,document,video,drainTimers,api:context.__atmaMediaPage,setHidden(value){hidden=value;document.dispatchEvent(new Event('visibilitychange'));},mutate(...addedNodes){observer([{addedNodes}]);},trustedInput(target,type='pointerup'){for(const callback of inputs.get(type)||[])callback({isTrusted:true,target});},nativePlay(){video.paused=false;const fire=()=>{for(const callback of listeners.get('play')||[])callback({isTrusted:true});};if(queuedMediaEvents)pendingMediaEvents.push(fire);else fire();},nativePause(){video.paused=true;emit(video,'pause');},flushNextMediaEvent(){pendingMediaEvents.shift()?.();},flushMediaEvents(){let count=0;while(pendingMediaEvents.length){if(++count>30)throw Error('Media event loop did not settle');pendingMediaEvents.shift()();}} };
}

test('VK Clips starts the current clip under its poster and keeps adjacent clips paused', async () => {
 const {api,context,document,video}=setup({hostname:'m.vk.ru'});
 Object.assign(context,{innerWidth:390,innerHeight:660});
 context.location.pathname='/clip-12_34';
 const rect = top => ({width:390,height:660,top,left:0,right:390,bottom:top+660});
 const root = (id, active, top) => ({
  parentElement:null, active, id, top,
  getAttribute(name){return name==='data-active' ? String(this.active) : this.id;},
  getBoundingClientRect(){return rect(this.top);}
 });
 const first=root('-12_34',true,0), next=root('-12_35',false,660);
 const nextVideo=new context.HTMLMediaElement();
 for (const [element, player] of [[video,first],[nextVideo,next]]) {
  Object.assign(element,{tagName:'VIDEO',paused:true,currentSrc:'blob:'+player.id,parentElement:player,
   closest:()=>player,getBoundingClientRect:()=>player.getBoundingClientRect()});
 }
 // The poster exposes the player container, but the video has opacity 0.
 context.getComputedStyle=e=>({opacity:e===video||e===nextVideo?'0':'1',visibility:'visible',display:'block'});
 document.querySelectorAll=()=>[video,nextVideo];
 await assert.rejects(nextVideo.play(),{name:'NotAllowedError'});
 await video.play();
 assert.equal(video.paused,false);
 video.pause();
 await assert.rejects(video.play(),{name:'NotAllowedError'});
 await api.command({type:'play'});
 context.location.pathname='/clip-12_35';
 Object.assign(first,{active:false,top:-660});
 Object.assign(next,{active:true,top:0});
 await nextVideo.play();
 assert.equal(nextVideo.paused,false);
 assert.equal(video.paused,true);
 api.setPageVisible(false);
 await assert.rejects(nextVideo.play(),{name:'NotAllowedError'});
});

test('VK Clips playback requires the confirmed host, route and active player', async () => {
 for (const [hostname,pathname,active,locked] of [
  ['vk.ru.example.org','/clips',true,false],
  ['m.vk.ru','/video-12_34',true,false],
  ['m.vk.ru','/clips',false,false],
  ['m.vk.ru','/clips',true,true]
 ]) {
  const {api, context,video}=setup({hostname});
  Object.assign(context,{innerWidth:390,innerHeight:660});
  context.location.pathname=pathname;
  const player={getBoundingClientRect:()=>({width:390,height:660,left:0,right:390,top:0,bottom:660}),
   getAttribute:name=>name==='data-active'?String(active):'-12_34'};
  Object.assign(video,{currentSrc:'blob:-12_34',closest:()=>player});
  api.setScreenLocked(locked);
  await assert.rejects(video.play(),{name:'NotAllowedError'},hostname+pathname);
 }
});

function fullscreenFixture(options={}) {
 const f=setup({hostname:'m.youtube.com',fullscreenPiPGuard:true,...options});
 const messages=[];
 f.context.webkit={messageHandlers:{atmaMedia:{postMessage:m=>messages.push(m.pipTrace||m.mediaEvent)}}};
 f.video.currentSrc='blob:current';
 function fire(type,mode){
  if(mode)f.video.webkitPresentationMode=mode;
  const event=new Event(type,{bubbles:true,cancelable:true});
  let stopped=false;
  event.stopPropagation=()=>{
   assert.equal(type,'webkitpresentationmodechanged');
   assert.equal(f.api.state().pip,true);
   assert.ok(messages.includes('presentation-pip'));
   stopped=true;
   Event.prototype.stopPropagation.call(event);
  };
  f.video.dispatchEvent(event);
  assert.equal(event.defaultPrevented,false);
  return stopped;
 }
 return {...f,fire,messages};
}

test('YouTube only filters the confirmed WebKit entry of the same fullscreen video after ATMA reads it',async()=>{
 for(const order of ['direct','before-mode','after-mode','inline','early-fullscreen','early-enter','end-first']){
  const {video,document,api,fire,messages}=fullscreenFixture();
  await api.command({type:'play'});
  assert.equal(fire('webkitbeginfullscreen',order==='early-fullscreen'?'inline':'fullscreen'),false);
  if(order==='before-mode'){
   document.pictureInPictureElement=video;
   assert.equal(fire('enterpictureinpicture','picture-in-picture'),false);
  }
  if(order==='early-enter')assert.equal(fire('enterpictureinpicture'),false);
  if(order==='inline')assert.equal(fire('webkitendfullscreen','inline'),false);
  if(order==='end-first')assert.equal(fire('webkitendfullscreen','picture-in-picture'),false);
  assert.equal(fire('webkitpresentationmodechanged','picture-in-picture'),true,order);
  if(order==='after-mode')assert.equal(fire('enterpictureinpicture'),false);
  assert.equal(fire('webkitpresentationmodechanged'),false);
  assert.equal(messages.filter(m=>m==='presentation-pip').length,1);
  assert.equal(messages.filter(m=>m==='pip-fullscreen-capture').length,1);
  assert.equal(fire('webkitpresentationmodechanged','inline'),false);
  document.pictureInPictureElement=null;
  assert.equal(fire('leavepictureinpicture'),false);
  assert.equal(api.state().pip,false);
  assert.equal(video.paused,false);
  assert.equal(video.currentTime,20);
 }
});

test('the fullscreen guard never claims unrelated, stale, prohibited or diagnostic entries',async()=>{
 for(const reason of ['disabled','diagnostic','other-site','inline','different-source','url','emptied','error','leave','disconnected','other-owner','blocked','manual']){
  const {api,video,document,context,fire,messages}=fullscreenFixture({
   hostname:reason==='other-site'?'youtube.com.invalid':'m.youtube.com',
   diagnosePiP:reason==='diagnostic',fullscreenPiPGuard:reason!=='disabled'
  });
  await api.command({type:'play'});
  if(reason!=='inline')fire('webkitbeginfullscreen','fullscreen');
  if(reason==='different-source')video.currentSrc='blob:other';
  if(reason==='url')context.location.href='https://m.youtube.com/watch?v=next';
  if(reason==='emptied'||reason==='error')fire(reason);
  if(reason==='leave')fire('leavepictureinpicture','inline');
  if(reason==='disconnected')video.isConnected=false;
  if(reason==='other-owner')document.pictureInPictureElement={isConnected:true};
  if(reason==='blocked')video.disablePictureInPicture=true;
  if(reason==='manual')await api.command({type:'pip'});
  assert.equal(fire('webkitpresentationmodechanged','picture-in-picture'),false,reason);
  assert.equal(messages.includes('pip-fullscreen-capture'),false,reason);
 }
});

test('a long fullscreen playback stays eligible but an expired handoff cannot filter a later inline request',async()=>{
 for(const expired of [false,true]){
  const {api,context,fire}=fullscreenFixture();
  let now=1000;
  context.Date={now:()=>now};
  await api.command({type:'play'});
  fire('webkitpresentationmodechanged','fullscreen');
  now+=60000;
  fire('webkitendfullscreen','inline');
  now+=expired?1801:100;
  assert.equal(fire('webkitpresentationmodechanged','picture-in-picture'),!expired);
 }
});

for(const owner of ['held','cleared','leave'])test('repeated YouTube fullscreen entry when the standard owner is '+owner,async()=>{
 for(const order of ['read-first','mode-first','mode-only','begin-first']){
  const {api,context,document,video,fire,drainTimers,messages}=fullscreenFixture();
  let now=1000,requests=0;
  context.Date={now:()=>now};
  document.exitPictureInPicture=video.webkitSetPresentationMode=()=>requests++;
  await api.command({type:'play'});
  for(let n=0;n<3;n++){
   if(n&&owner!=='held')document.pictureInPictureElement=null;
   if(n&&owner==='leave')assert.equal(fire('leavepictureinpicture'),false);
   video.webkitPresentationMode='fullscreen';
   if(order==='read-first')api.state();
   if(order==='mode-first'||order==='mode-only')assert.equal(fire('webkitpresentationmodechanged'),false);
   if(order!=='mode-only')assert.equal(fire('webkitbeginfullscreen'),false);
   if(order==='read-first')assert.equal(fire('webkitpresentationmodechanged'),false);
   now+=100;drainTimers(100); // A poll while fullscreen should not start an exit timeout.
   now+=30000; // A real second fullscreen may outlast the transition deadline.
   document.pictureInPictureElement=video;
   assert.equal(fire('webkitpresentationmodechanged','picture-in-picture'),true,order+' #'+n);
   assert.equal(fire('webkitendfullscreen'),false);
   assert.equal(fire('enterpictureinpicture'),false);
   now+=90;
   assert.equal(fire('webkitpresentationmodechanged','inline'),false);
   for(const t of [100,250,550]){now+=t;drainTimers(t);}
   assert.equal(api.state().pip,true);
   assert.equal(api.pictureInPictureTarget(),video);
   assert.equal(messages.filter(m=>m==='pip-fullscreen-capture').length,n+1);
   assert.equal(requests,0);
   assert.equal(video.paused,false);
  }
 }
});

test('an owner update alone or a late begin in PiP never filters an unconfirmed WebKit entry',async()=>{
 const {api,video,document,fire,messages}=fullscreenFixture();
 await api.command({type:'play'});
 fire('webkitbeginfullscreen','fullscreen');
 document.pictureInPictureElement=video;
 assert.equal(fire('webkitpresentationmodechanged'),false); // Legacy property still fullscreen.
 assert.equal(messages.filter(m=>m==='pip-owner-first').length,1);
 fire('webkitendfullscreen','picture-in-picture');
 fire('enterpictureinpicture');
 assert.equal(fire('webkitpresentationmodechanged','inline'),false);
 fire('enterpictureinpicture','picture-in-picture');
 fire('webkitbeginfullscreen'); // A late begin must not arm while PiP is really active.
 assert.equal(fire('webkitpresentationmodechanged'),false);
 assert.equal(messages.includes('pip-fullscreen-capture'),false);
});

test('a system leave back to fullscreen arms the next entry without a second begin',async()=>{
 const {api,video,document,context,fire,messages,setHidden}=fullscreenFixture();
 let now=0;
 context.Date={now:()=>now};
 await api.command({type:'play'});
 fire('webkitbeginfullscreen','fullscreen');
 now=2235;document.pictureInPictureElement=video;
 assert.equal(fire('webkitpresentationmodechanged','picture-in-picture'),true);
 now=2237;fire('webkitendfullscreen');
 now=2247;fire('enterpictureinpicture');
 for(now of [2400,2600,2775]){video.currentTime+=.2;fire('timeupdate');}
 now=4255;setHidden(true);
 now=7308;api.setScreenLocked(true);
 now=10763;api.setScreenLocked(false);setHidden(false);
 now=15622;document.pictureInPictureElement=null;
 assert.equal(fire('leavepictureinpicture','fullscreen'),false);
 assert.equal(api.state().fullscreen,true);
 assert.equal(messages.filter(m=>m==='pip-fullscreen-rearm').length,1);
 assert.deepEqual(messages.filter(m=>m==='pip-leave-event'||m==='presentation-fullscreen').slice(-2),
  ['pip-leave-event','presentation-fullscreen']);
 // The second tap is 1839 ms later. The user stayed in fullscreen.
 now=17461;document.pictureInPictureElement=video;
 assert.equal(fire('webkitpresentationmodechanged','picture-in-picture'),true);
 assert.equal(messages.filter(m=>m==='pip-fullscreen-capture').length,2);
 assert.equal(video.paused,false);
 // An exit back to the page must not guard the next inline launch.
 fire('enterpictureinpicture');
 document.pictureInPictureElement=null;
 assert.equal(fire('leavepictureinpicture','inline'),false);
 assert.equal(fire('webkitpresentationmodechanged','picture-in-picture'),false);
 assert.equal(messages.filter(m=>m==='pip-fullscreen-capture').length,2);
});

test('the live fullscreen switch keeps the same page and leaves a normal exit and explicit pause intact',async()=>{
 const {api,video,fire,messages}=fullscreenFixture({fullscreenPiPGuard:false});
 await api.command({type:'play'});
 for(const on of [true,false,true]){
  fire('webkitbeginfullscreen','fullscreen');
  api.setFullscreenPiPGuard(on);
  assert.equal(fire('webkitpresentationmodechanged','picture-in-picture'),on);
  assert.equal(fire('leavepictureinpicture','inline'),false);
 }
 assert.equal(messages.filter(m=>m==='pip-fullscreen-capture').length,2);
 await api.command({type:'pause'});
 await assert.rejects(video.play(),{name:'NotAllowedError'});
 assert.equal(video.paused,true);
});

test('only the optional YouTube comparison reports script-requested exits without changing native calls',async()=>{
 for(const diagnosePiP of [true,false]){
  const traces=[],result=Promise.resolve();
  let calls=0;
  function exitPiP(){assert.equal(this,document);calls++;return result;}
  const {context,document,api,video}=setup({hostname:'m.youtube.com',diagnosePiP,exitPiP});
  context.webkit={messageHandlers:{atmaMedia:{postMessage:m=>{if(m.pipTrace)traces.push(m.pipTrace);}}}};
  if(!diagnosePiP)assert.equal(document.exitPictureInPicture,exitPiP);
  document.pictureInPictureElement=video;
  video.webkitSetPresentationMode('picture-in-picture');
  video.dispatchEvent(new Event('enterpictureinpicture'));
  video.webkitSetPresentationMode('inline');
  assert.equal(video.webkitPresentationMode,'inline');
  assert.equal(document.exitPictureInPicture('ignored'),result);
  await api.release();
  assert.equal(calls,2);
  assert.deepEqual(traces.filter(t=>t.startsWith('pip-script-')),diagnosePiP?['pip-script-inline','pip-script-exit']:[]);
 }
});

test('YouTube keeps the first requested video when locking before metadata and with reordered pause events',async()=>{
 for(const queuedMediaEvents of [false,true]){
  const f=setup({hostname:'m.youtube.com',queuedMediaEvents});
  f.video.readyState=0;
  const player={contains:video=>video===f.video,getBoundingClientRect:()=>({width:640,height:360})};
  f.trustedInput({closest:()=>player});
  await f.video.play();
  assert.equal(f.api.element(),f.video,'Track the requested playback before metadata loads');
  f.nativePause();
  f.api.setScreenLocked(true);
  f.flushMediaEvents();
  assert.equal(f.video.paused,false);
  assert.equal(f.api.element(),f.video,'Keep the same media in the lock-screen controls');
  assert.equal(f.video.currentTime,20);
  f.nativePause();
  f.flushMediaEvents();
  assert.equal(f.video.paused,true,'A retry must only happen once');
 }
});

function lockedPlaylist() {
 const f=setup({hostname:'m.youtube.com'});
 const url=new URL('https://m.youtube.com/watch?v=first&list=RDfirst');
 f.context.location.href=url.href;
 return {...f, selectItem(id,list='RDfirst'){
  url.searchParams.set('v',id);url.searchParams.set('list',list);
  f.context.location.href=url.href;
 }, finish({pauseFirst=true}={}){
  f.video.ended=true;f.video.currentTime=f.video.duration;
  if(pauseFirst)f.nativePause();
  f.video.dispatchEvent(new Event('ended'));
 }};
}

test('a YouTube playlist continues on the lock screen after the previous requested video ends',async()=>{
 for(const pauseFirst of [true,false]){
  const f=lockedPlaylist();
  await f.api.command({type:'play'});
  f.api.setScreenLocked(true);f.setHidden(true);
  f.finish({pauseFirst});
  f.selectItem('second');
  Object.assign(f.video,{ended:false,paused:true,currentTime:0,currentSrc:'blob:https://m.youtube.com/second'});
  await f.video.play();
  assert.equal(f.video.paused,false);
  f.finish();
  f.selectItem('third');
  Object.assign(f.video,{ended:false,paused:true,currentTime:0,currentSrc:'blob:https://m.youtube.com/third'});
  await f.video.play();
  assert.equal(f.video.paused,false);
 }
});

test('a reused video tolerates the late end event and a watch URL update after playback',async()=>{
 const f=lockedPlaylist();
 await f.api.command({type:'play'});
 f.api.setScreenLocked(true);
 f.video.ended=true;f.video.currentTime=f.video.duration;
 f.nativePause();
 Object.assign(f.video,{ended:false,currentTime:0});
 await f.video.play();
 f.video.dispatchEvent(new Event('ended'));
 await f.video.play();
 assert.equal(f.video.paused,false);
 f.selectItem('second');
});

test('a locked playlist can continue in a replacement video within the same YouTube player',async()=>{
 const f=lockedPlaylist(),player={};
 f.video.closest=()=>player;
 await f.api.command({type:'play'});
 f.api.setScreenLocked(true);
 f.finish();f.selectItem('second');
 const next=Object.assign(new f.context.HTMLMediaElement(),{
  tagName:'VIDEO',readyState:0,paused:true,ended:false,currentTime:0,closest:()=>player,
  getBoundingClientRect:()=>({width:640,height:360}),
 });
 f.document.querySelectorAll=()=>[next];
 await next.play();
 assert.equal(next.paused,false);
});

test('a finished playlist does not approve unrequested or unrelated playback on the lock screen',async()=>{
 for(const reason of ['manual pause','pause during transition','disabled','tab hidden','different playlist','different player','expired','no playlist']){
  const f=lockedPlaylist();
  let now=1000;f.context.Date={now:()=>now};
  const player={};f.video.closest=()=>player;
  if(reason==='no playlist')f.context.location.href='https://m.youtube.com/watch?v=first';
  await f.api.command({type:'play'});
  f.api.setScreenLocked(true);f.setHidden(true);
  if(reason==='manual pause')await f.api.command({type:'pause'});
  if(reason==='disabled')f.api.setBackground(false);
  if(reason==='tab hidden')f.api.setPageVisible(false);
  f.finish();
  if(reason==='pause during transition')await f.api.command({type:'pause'});
  if(reason==='expired')now+=16000;
  if(reason!=='no playlist')f.selectItem('second',reason==='different playlist'?'RDother':'RDfirst');
  const next=Object.assign(new f.context.HTMLMediaElement(),{
   tagName:'VIDEO',readyState:4,paused:true,ended:false,currentTime:0,closest:()=>reason==='different player'?{}:player,
   getBoundingClientRect:()=>({width:640,height:360}),
  });
  f.document.querySelectorAll=()=>[next];
  await assert.rejects(()=>next.play(),{name:'NotAllowedError'},reason);
  assert.equal(next.paused,true,reason);
 }
});

test('the real visibility transition can recover YouTube before iOS delivers the lock notification',async()=>{
 const f=setup({hostname:'m.youtube.com'});
 await f.api.command({type:'play'});
 f.nativePause();
 assert.equal(f.video.paused,true);
 f.setHidden(true);
 assert.equal(f.video.paused,false);
});

test('YouTube never retries an intentional pause, a different source or a hidden tab on lock',async()=>{
 for(const reason of ['pause','site control','source changed','tab hidden','background disabled','expired']){
  const f=setup({hostname:'m.youtube.com'});
  let now=1000;
  f.context.Date={now:()=>now};
  f.video.currentSrc='blob:https://m.youtube.com/original';
  await f.api.command({type:'play'});
  if(reason==='pause')await f.api.command({type:'pause'});
  if(reason==='site control')f.trustedInput(null,'pointerdown');
  if(reason==='source changed')f.video.currentSrc='blob:https://m.youtube.com/next';
  if(reason==='tab hidden')f.api.setPageVisible(false);
  if(reason==='background disabled')f.api.setBackground(false);
  if(reason==='expired')now+=3000;
  f.nativePause();
  f.api.setScreenLocked(true);
  assert.equal(f.video.paused,true,reason);
 }
});

test('a playing PiP resumes at the same position when iOS permits after a temporary interruption',async()=>{
 const f=setup();await f.api.command({type:'play'});await f.api.command({type:'pip'});
 f.document.hidden=true;f.api.setPageVisible(false);
 f.api.beginInterruption();assert.equal(f.video.paused,false);
 f.nativePause();assert.equal(f.api.canResumeInterruption(),true);
 await f.api.endInterruption(true);
 assert.equal(f.video.paused,false);assert.equal(f.video.currentTime,20);
});

test('interruption recovery honors manual pause, source replacement and the system decision',async()=>{
 for(const reason of ['manual','source','system']){
  const f=setup();await f.api.command({type:'play'});await f.api.command({type:'pip'});
  f.api.beginInterruption();f.nativePause();
  if(reason==='manual')await f.api.command({type:'pause'});
  if(reason==='source')Object.assign(f.video,{currentSrc:'https://example.invalid/next',querySelectorAll:()=>[],getAttribute:()=>null});
  await f.api.endInterruption(reason!=='system');
  assert.equal(f.video.paused,true,reason);
 }
});

test('one explicit Play targets the paused PiP video on a locked screen',async()=>{
 const f=setup();await f.api.command({type:'play'});await f.api.command({type:'pip'});
 f.api.setScreenLocked(true);f.document.hidden=true;f.nativePause();
 f.video.webkitPresentationMode='inline';f.video.dispatchEvent(new Event('webkitpresentationmodechanged'));
 f.api.setPageVisible(false);
 const other=Object.assign(new f.context.HTMLMediaElement(),{
  tagName:'VIDEO',readyState:4,paused:true,duration:95,getBoundingClientRect:()=>({width:1200,height:900})
 });
 f.document.querySelectorAll=()=>[other,f.video];
 await f.api.command({type:'toggle'});
 assert.equal(f.video.paused,false);assert.equal(other.paused,true);
});

test('PiP absolute seeking uses the same media, and preserves an existing site handler',async()=>{
 const handlers=new Map(),mediaSession={setActionHandler(type,value){handlers.set(type,value);}};
 const f=setup({mediaSession});await f.api.command({type:'pip'});
 f.video.seekable={length:2,start:i=>[0,60][i],end:i=>[30,100][i]};
 handlers.get('seekto')({seekTime:49});await Promise.resolve();
 assert.equal(f.video.currentTime,60);assert.equal(f.video.paused,false);
 const positions=[],siteHandler=details=>positions.push(details.seekTime);
 mediaSession.setActionHandler('seekto',siteHandler);
 handlers.get('seekto')({seekTime:75});
 assert.deepEqual(positions,[75]);assert.equal(f.video.currentTime,60);
 f.video.webkitPresentationMode='inline';f.video.dispatchEvent(new Event('webkitpresentationmodechanged'));
 handlers.get('seekto')({seekTime:80});
 assert.deepEqual(positions,[75,80],'Closing PiP must leave the site handler in place');
});

test('fullscreen and PiP keep the same media before metadata and when the page is hidden',async()=>{
 const f=setup({hostname:'m.youtube.com'}),events=[];
 f.context.webkit={messageHandlers:{atmaMedia:{postMessage:message=>events.push(message.mediaEvent)}}};
 await f.api.command({type:'play'});
 f.video.webkitPresentationMode='fullscreen';
 f.video.dispatchEvent(new Event('webkitbeginfullscreen'));
 const other=Object.assign(new f.context.HTMLMediaElement(),{
  tagName:'VIDEO',readyState:4,paused:true,duration:100,getBoundingClientRect:()=>({width:1200,height:900})
 });
 f.document.querySelectorAll=()=>[other,f.video];
 f.video.readyState=0;
 assert.equal(f.api.element(),f.video);
 f.setHidden(true);
 f.api.setPageVisible(false);
 assert.equal(f.video.paused,false);
 f.video.webkitPresentationMode='picture-in-picture';
 f.video.dispatchEvent(new Event('webkitpresentationmodechanged'));
 assert.equal(f.api.element(),f.video);
 assert.equal(f.api.state().pip,true);
 f.video.webkitPresentationMode='fullscreen';
 f.video.dispatchEvent(new Event('webkitpresentationmodechanged'));
 f.drainTimers();
 assert.equal(f.api.state().fullscreen,true);
 assert.equal(f.video.paused,false);
 assert.equal(f.video.currentTime,20);
 assert.deepEqual(events.filter(Boolean),['presentation-fullscreen','presentation-pip','presentation-fullscreen']);
});

test('PiP registers seeking when a range becomes available and records the system command',async()=>{
 const handlers=new Map(),mediaSession={setActionHandler(type,value){handlers.set(type,value);}};
 const f=setup({mediaSession}),events=[];
 f.context.webkit={messageHandlers:{atmaMedia:{postMessage:message=>events.push(message.mediaEvent)}}};
 f.video.seekable={length:0};
 await f.api.command({type:'pip'});
 assert.equal(f.api.state().seekable,false);
 assert.equal(handlers.has('seekto'),false);
 f.video.seekable={length:1,start:()=>0,end:()=>100};
 f.video.dispatchEvent(new Event('progress'));
 handlers.get('seekto')({seekTime:75});
 assert.equal(f.video.currentTime,75);
 f.video.dispatchEvent(new Event('seeked'));
 assert.deepEqual(events.filter(Boolean),['presentation-pip','pip-seek-web','pip-seeked']);
});

test('fullscreen to PiP preserves the video through an intermediate inline event',async()=>{
 const f=setup({hostname:'m.youtube.com'});
 f.api.setBackground(false);
 await f.api.command({type:'play'});
 f.video.webkitPresentationMode='fullscreen';
 f.video.dispatchEvent(new Event('webkitbeginfullscreen'));
 f.video.webkitPresentationMode='inline';
 f.video.dispatchEvent(new Event('webkitpresentationmodechanged'));
 f.setHidden(true);
 f.api.setPageVisible(false);
 assert.equal(f.api.state().fullscreenHandoff,true);
 assert.equal(f.video.paused,false);
 f.nativePause();f.nativePlay();
 assert.equal(f.video.paused,false);
 f.video.webkitPresentationMode='picture-in-picture';
 f.video.dispatchEvent(new Event('webkitpresentationmodechanged'));
 f.drainTimers();
 assert.equal(f.api.state().fullscreenHandoff,false);
 assert.equal(f.api.state().pip,true);
 assert.equal(f.video.paused,false);
 assert.equal(f.video.currentTime,20);
});

test('an inline pause delivered before fullscreen exit allows the same player to resume into PiP',async()=>{
 const f=setup({hostname:'m.youtube.com'}),events=[];
 f.context.webkit={messageHandlers:{atmaMedia:{postMessage:message=>events.push(message.mediaEvent)}}};
 await f.api.command({type:'play'});
 f.video.webkitPresentationMode='fullscreen';
 f.video.dispatchEvent(new Event('webkitbeginfullscreen'));
 f.video.webkitPresentationMode='inline';
 f.nativePause();
 assert.equal(f.api.state().fullscreenHandoff,true);
 await f.video.play();
 f.video.dispatchEvent(new Event('webkitendfullscreen'));
 f.video.webkitPresentationMode='picture-in-picture';
 f.video.dispatchEvent(new Event('webkitpresentationmodechanged'));
 f.video.dispatchEvent(new Event('webkitendfullscreen'));
 f.drainTimers();
 assert.equal(f.api.state().pip,true);
 assert.equal(f.api.state().paused,false);
 assert.equal(f.video.currentTime,20);
 assert.deepEqual(events.filter(Boolean),['presentation-fullscreen','presentation-inline','presentation-pip']);
});

test('a manual fullscreen pause does not give the website permission to resume',async()=>{
 const f=setup();
 await f.api.command({type:'play'});
 f.video.webkitPresentationMode='fullscreen';
 f.video.dispatchEvent(new Event('webkitbeginfullscreen'));
 f.nativePause();
 f.video.webkitPresentationMode='inline';
 f.video.dispatchEvent(new Event('webkitendfullscreen'));
 await assert.rejects(()=>f.video.play(),{name:'NotAllowedError'});
});

test('a fullscreen pause just after YouTube Play survives Home or lock during system PiP entry',async()=>{
 for(const lock of [true,false]){
  const f=setup({hostname:'m.youtube.com'});
  await f.api.command({type:'play'});
  f.video.webkitPresentationMode='fullscreen';
  f.video.dispatchEvent(new Event('webkitbeginfullscreen'));
  f.nativePause();
  f.video.webkitPresentationMode='inline';
  f.video.dispatchEvent(new Event('webkitendfullscreen'));
  if(lock)f.api.setScreenLocked(true);else f.setHidden(true);
  assert.equal(f.video.paused,true);
  f.video.webkitPresentationMode='picture-in-picture';
  f.video.dispatchEvent(new Event('webkitpresentationmodechanged'));
  f.drainTimers();
  assert.equal(f.api.state().pip,true);
  assert.equal(f.video.paused,true);
  await assert.rejects(f.video.play(),{name:'NotAllowedError'});
  f.nativePlay();
  assert.equal(f.video.paused,false);
 }
});

test('ordinary fullscreen exit still pauses when the hidden page does not enter PiP',async()=>{
 const f=setup(),clock={time:10000};
 f.context.Date={now:()=>clock.time};
 await f.api.command({type:'play'});
 f.video.webkitPresentationMode='fullscreen';
 f.video.dispatchEvent(new Event('webkitbeginfullscreen'));
 f.api.setPageVisible(false);
 f.video.webkitPresentationMode='inline';
 f.video.dispatchEvent(new Event('webkitpresentationmodechanged'));
 assert.equal(f.api.state().fullscreenHandoff,true);
 clock.time+=1201;
 assert.equal(f.api.state().fullscreenHandoff,false);
 f.drainTimers();
 assert.equal(f.video.paused,true);
});

test('PiP uses fast seeks during an incoming scrub and resumes at the precise final position',async()=>{
 const handlers=new Map(),mediaSession={setActionHandler(type,value){handlers.set(type,value);}};
 const f=setup({mediaSession}),previews=[];
 f.video.fastSeek=position=>{previews.push(position);f.video.currentTime=position;};
 await f.api.command({type:'pip'});
 const seek=handlers.get('seekto');
 seek({seekTime:65,fastSeek:true});
 assert.deepEqual(previews,[65]);
 assert.equal(f.video.paused,true);
 seek({seekTime:70,fastSeek:false});
 await Promise.resolve();
 assert.deepEqual(previews,[65]);
 assert.equal(f.video.currentTime,70);
 assert.equal(f.video.paused,false);
});
test('unrelated page updates avoid rescanning and a burst of new media coalesces',()=>{
 const f=setup();
 let scans=0;
 f.document.querySelectorAll=()=>{scans++;return [f.video];};
 const unrelated={nodeType:1,matches:()=>false,querySelector:()=>null};
 for(let index=0;index<50;index++)f.mutate(unrelated);
 f.drainTimers();
 assert.equal(scans,0);
 const embeddedMedia={nodeType:1,matches:()=>false,querySelector:()=>f.video};
 for(let index=0;index<50;index++)f.mutate(embeddedMedia);
 f.drainTimers();
 assert.equal(scans,1);
});
test('media commands use the original element, preserve position and honor deliberate pause',async()=>{
 const f=setup();assert.ok(f.api,'Media controller must be installed');
 assert.equal(f.api.state().title,'Fixture video');await f.api.command({type:'play'});assert.equal(f.video.paused,false);
 await f.api.command({type:'skip',seconds:10});assert.equal(f.video.currentTime,30);
 await f.api.command({type:'seek',seconds:999});assert.equal(f.video.currentTime,100);
 await f.api.command({type:'pause'});assert.equal(f.video.paused,true);
});
test('PiP reports actual presentation and invalid commands/values reject',async()=>{
 const f=setup();assert.ok(f.api,'Media controller must be installed');
 await f.api.command({type:'pip'});assert.equal(f.api.state().pip,true);
 await assert.rejects(()=>f.api.command({type:'navigate',url:'https://example.invalid'}));
 await assert.rejects(()=>f.api.command({type:'seek',seconds:NaN}));
 f.video.webkitSupportsPresentationMode=()=>false;f.video.webkitSetPresentationMode=undefined;
 await assert.rejects(()=>f.api.command({type:'pip'}));
});

test('a declined PiP request times out and the same button can open and close PiP ten times',async()=>{
 const f=setup(),events=[];
 f.context.webkit={messageHandlers:{atmaMedia:{postMessage:message=>events.push(message.mediaEvent)}}};
 let calls=0;
 f.video.webkitSetPresentationMode=mode=>{assert.equal(mode,'picture-in-picture');calls++;};
 const failed=f.api.command({type:'pip'});
 const repeated=f.api.command({type:'pip'});
 assert.equal(calls,1);
 assert.equal(f.api.pictureInPictureTarget(),f.video);
 const rejection=assert.rejects(failed,/did not open/);
 const repeatedRejection=assert.rejects(repeated,/did not open/);
 f.drainTimers();
 await Promise.all([rejection,repeatedRejection]);
 assert.ok(events.includes('pip-request-timeout'));
 await assert.rejects(()=>f.video.play(),{name:'NotAllowedError'});
 for(let cycle=0;cycle<10;cycle++){
  const opened=f.api.command({type:'pip'},f.api.pictureInPictureTarget());
  f.video.webkitPresentationMode='picture-in-picture';
  f.video.dispatchEvent(new Event('webkitpresentationmodechanged'));
  assert.equal((await opened).pip,true);
  assert.equal(f.api.pictureInPictureTarget(),null);
  f.video.webkitPresentationMode='inline';
  f.video.dispatchEvent(new Event('webkitpresentationmodechanged'));
  assert.equal(f.api.pictureInPictureTarget(),f.video);
 }
});

function replacePlayer(f) {
 const next=Object.assign(new f.context.HTMLMediaElement(),{
  tagName:'VIDEO',readyState:4,isConnected:true,paused:true,duration:200,
  webkitPresentationMode:'inline',webkitSupportsPresentationMode:()=>true,
  webkitSetPresentationMode(mode){this.webkitPresentationMode=mode;},
  getBoundingClientRect:()=>({width:640,height:360}),
 });
 f.video.isConnected=false;
 f.document.querySelectorAll=()=>[next];
 f.mutate({nodeType:1,matches:()=>true});
 return next;
}

test('a detached standard PiP reference cannot hide the replacement or reclaim its session',async()=>{
 const f=setup({hostname:'m.youtube.com'}),traces=[];
 f.context.webkit={messageHandlers:{atmaMedia:{postMessage:value=>{if(value.pipTrace)traces.push(value);}}}};
 f.document.pictureInPictureElement=f.video;
 f.video.dispatchEvent(new Event('enterpictureinpicture'));
 const next=replacePlayer(f);
 f.video.dispatchEvent(new Event('leavepictureinpicture'));
 f.drainTimers();
 assert.equal(f.api.element(),next);
 assert.equal(f.api.state().pip,false);
 for(let i=0;i<5;i++)assert.equal(f.api.pictureInPictureTarget(),next);
 assert.equal((await f.api.command({type:'pip'},next)).pip,true);
 f.video.webkitPresentationMode='picture-in-picture';
 f.video.dispatchEvent(new Event('webkitpresentationmodechanged'));
 assert.equal(f.api.element(),next);
 assert.equal(f.api.pictureInPictureTarget(),null);
 assert.equal(traces.filter(m=>m.pipTrace==='pip-stale-reference').length,1);
 for(const message of traces)assert.deepEqual(Object.keys(message).sort(),['pipTrace','version']);
});

test('a connected standard PiP owner blocks duplicate entry and a site opt-out is respected',async()=>{
 const f=setup();
 let calls=0;
 f.video.webkitSetPresentationMode=mode=>{calls++;f.video.webkitPresentationMode=mode;};
 const other={isConnected:true,tagName:'VIDEO',webkitPresentationMode:'inline'};
 f.document.pictureInPictureElement=other;
 assert.equal(f.api.pictureInPictureTarget(),null);
 assert.equal(f.api.element(),other);
 await assert.rejects(f.api.command({type:'pip'},f.video));
 f.document.pictureInPictureElement=null;
 f.video.disablePictureInPicture=true;
 assert.equal(f.api.pictureInPictureTarget(),null);
 await assert.rejects(f.api.command({type:'pip'},f.video));
 assert.equal(calls,0);
});

test('after PiP exit, diagnostics distinguish a late opt-out from unsupported playback without repeated reports',()=>{
 const f=setup({hostname:'m.youtube.com'}),traces=[];
 f.context.webkit={messageHandlers:{atmaMedia:{postMessage:m=>{if(m.pipTrace?.startsWith('pip-target-'))traces.push(m.pipTrace);}}}};
 f.video.webkitPresentationMode='picture-in-picture';
 f.video.dispatchEvent(new Event('webkitpresentationmodechanged'));
 f.video.webkitPresentationMode='inline';
 f.video.dispatchEvent(new Event('webkitpresentationmodechanged'));
 assert.equal(f.api.pictureInPictureTarget(),f.video);
 f.video.disablePictureInPicture=true;
 for(let i=0;i<5;i++)assert.equal(f.api.pictureInPictureTarget(),null);
 f.video.disablePictureInPicture=false;
 f.video.webkitSupportsPresentationMode=()=>false;
 assert.equal(f.api.pictureInPictureTarget(),null);
 f.video.webkitSupportsPresentationMode=()=>true;
 assert.equal(f.api.pictureInPictureTarget(),f.video);
 assert.deepEqual(traces,['pip-target-active','pip-target-available','pip-target-blocked','pip-target-unsupported','pip-target-available']);
});

test('a live WebKit window prevents a larger visible player taking over its PiP button',async()=>{
 const f=setup();
 f.video.webkitPresentationMode='picture-in-picture';
 f.video.dispatchEvent(new Event('webkitpresentationmodechanged'));
 const other=Object.assign(new f.context.HTMLMediaElement(),{
  tagName:'VIDEO',paused:true,readyState:4,webkitSupportsPresentationMode:()=>true,
  getBoundingClientRect:()=>({width:980,height:600}),webkitSetPresentationMode(mode){this.webkitPresentationMode=mode;},
 });
 f.document.querySelectorAll=()=>[f.video,other];
 assert.equal(f.api.pictureInPictureTarget(),null);
 await assert.rejects(f.api.command({type:'pip'},other));
 f.video.webkitPresentationMode='inline';
 f.video.dispatchEvent(new Event('webkitpresentationmodechanged'));
 assert.equal(f.api.pictureInPictureTarget(),other);
});

test('system PiP from fullscreen preserves playback or pause, clears old timers, then permits one tap',async()=>{
 for(const paused of [true,false])for(const inline of [true,false]){
  const f=setup({hostname:'m.youtube.com'}),{video,api,document}=f;
  let requests=0;
  video.webkitSetPresentationMode=mode=>{requests++;video.webkitPresentationMode=mode;};
  await api.command({type:'play'});
  video.webkitPresentationMode='fullscreen';
  video.dispatchEvent(new Event('webkitbeginfullscreen'));
  if(paused)f.nativePause();
  if(inline){video.webkitPresentationMode='inline';video.dispatchEvent(new Event('webkitendfullscreen'));}
  document.pictureInPictureElement=video;
  video.dispatchEvent(new Event('enterpictureinpicture'));
  video.webkitPresentationMode='picture-in-picture';
  video.dispatchEvent(new Event('webkitpresentationmodechanged'));
  f.drainTimers();
  assert.equal(api.state().pip,true);
  assert.equal(api.state().paused,paused);
  assert.equal(api.state().currentTime,20);
  assert.equal(api.pictureInPictureTarget(),null);
  document.pictureInPictureElement=null;
  video.dispatchEvent(new Event('leavepictureinpicture'));
  assert.equal(api.pictureInPictureTarget(),null,'do not override a still active WebKit mode');
  video.webkitPresentationMode='inline';
  video.webkitDisplayingFullscreen=true;
  assert.equal(api.pictureInPictureTarget(),null);
  video.webkitDisplayingFullscreen=false;
  f.drainTimers();
  assert.equal(requests,0);
  assert.equal(api.pictureInPictureTarget(),video);
  assert.equal((await api.command({type:'pip'},video)).pip,true);
  assert.equal(requests,1);
  assert.equal(video.paused,paused);
  if(paused)await assert.rejects(video.play(),{name:'NotAllowedError'});
 }
});

test('a late native mode change after leave is re-read despite duplicate WebKit events',()=>{
 const f=setup({hostname:'m.youtube.com'}),events=[];
 f.context.webkit={messageHandlers:{atmaMedia:{postMessage:m=>events.push(m.mediaEvent||m.pipTrace)}}};
 f.video.webkitPresentationMode='picture-in-picture';
 f.video.dispatchEvent(new Event('webkitpresentationmodechanged'));
 f.video.dispatchEvent(new Event('leavepictureinpicture'));
 f.video.dispatchEvent(new Event('webkitpresentationmodechanged'));
 assert.equal(f.api.state().pip,true);
 f.video.webkitPresentationMode='inline';
 f.drainTimers();
 assert.ok(events.includes('presentation-inline'));
 assert.ok(events.includes('pip-mode-pending'));
 assert.equal(f.api.pictureInPictureTarget(),f.video);
});

test('system leave and settled inline recover a connected stale PiP reference without a new play',async()=>{
 const f=setup({hostname:'m.youtube.com'}),{api,video,document}=f;
 const fire=name=>video.dispatchEvent(new Event(name));
 await api.command({type:'play'});
 video.webkitPresentationMode='fullscreen';fire('webkitbeginfullscreen');
 video.webkitPresentationMode='picture-in-picture';document.pictureInPictureElement=video;fire('enterpictureinpicture');
 fire('leavepictureinpicture');
 f.drainTimers();
 assert.equal(api.state().pip,true,'still in both presentations');
 video.webkitPresentationMode='inline';
 f.drainTimers();
 assert.equal(api.state().pip,false);
 assert.equal(api.pictureInPictureTarget(),video);
 assert.equal(video.currentTime,20);
 assert.equal(video.paused,false);
 let requests=0;
 video.webkitSetPresentationMode=mode=>{requests++;video.webkitPresentationMode=mode;};
 assert.equal((await api.command({type:'pip'})).pip,true);
 assert.equal(requests,1);
 f.drainTimers();
 assert.equal(api.state().pip,true);
 assert.equal(api.pictureInPictureTarget(),null);
});

test('ordinary inline reports never override a live standard PiP owner without a leave',()=>{
 const f=setup(),{video,document,api}=f;
 document.pictureInPictureElement=video;
 video.dispatchEvent(new Event('enterpictureinpicture'));
 for(let i=0;i<4;i++){
   video.dispatchEvent(new Event('webkitpresentationmodechanged'));
   f.drainTimers();
 }
 assert.equal(api.pictureInPictureTarget(),null);
 assert.equal(api.state().pip,true);
});

test('legacy inline without leave offers a retry and preserves standard PiP until a new system event',async()=>{
 const f=setup({hostname:'m.youtube.com'}),{video,document,api}=f;
 const fire=type=>video.dispatchEvent(new Event(type)),traces=[];
 f.context.webkit={messageHandlers:{atmaMedia:{postMessage:m=>{if(m.pipTrace)traces.push(m.pipTrace);}}}};
 await api.command({type:'play'});
 video.webkitPresentationMode='fullscreen';fire('webkitbeginfullscreen');
 document.pictureInPictureElement=video;video.webkitPresentationMode='picture-in-picture';fire('enterpictureinpicture');
 video.webkitPresentationMode='inline';fire('webkitpresentationmodechanged');
 for(let i=0;i<4;i++)f.drainTimers();
 assert.equal(api.state().pip,true);
 assert.equal(api.state().pipRetry,true);
 assert.equal(api.pictureInPictureTarget(),video);
 assert.equal(traces.filter(t=>t==='pip-standard-held').length,1);
 assert.equal(video.paused,false);
 fire('enterpictureinpicture');
 assert.equal(api.state().pip,true);
 assert.equal(api.state().pipRetry,false);
 assert.equal(api.pictureInPictureTarget(),null);
});

test('fullscreen PiP keeps seek and never exits or retries by itself during conflicting WebKit reports',async()=>{
 for(const fullscreenPiPGuard of [false,true])for(const outcome of ['leave','retry','switch','background']){
  const handlers=new Map(),messages=[];
  const f=setup({hostname:'m.youtube.com',fullscreenPiPGuard,mediaSession:{setActionHandler:(key,fn)=>handlers.set(key,fn)}});
  const {video,document,api}=f;
  f.context.webkit={messageHandlers:{atmaMedia:{postMessage:m=>messages.push(m.pipTrace||m.mediaEvent)}}};
  let exits=0,requests=0;
  document.exitPictureInPicture=()=>exits++;
  video.webkitSetPresentationMode=mode=>{requests++;video.webkitPresentationMode=mode;};
  const fire=type=>video.dispatchEvent(new Event(type));
  await api.command({type:'play'});
  video.webkitPresentationMode='fullscreen';fire('webkitbeginfullscreen');
  document.pictureInPictureElement=video;video.webkitPresentationMode='picture-in-picture';
  fire('webkitpresentationmodechanged');fire('enterpictureinpicture');
  video.webkitPresentationMode='inline';fire('webkitpresentationmodechanged');
  f.drainTimers(100);f.drainTimers(250);
  assert.equal(api.pictureInPictureTarget(),null);
  f.drainTimers(550);f.drainTimers();
  assert.equal(api.pictureInPictureTarget(),video);
  assert.equal(typeof handlers.get('seekto'),'function');
  assert.equal(messages.includes('presentation-inline'),false);
  assert.equal(messages.filter(m=>m==='pip-fullscreen-capture').length,fullscreenPiPGuard?1:0);
  assert.equal(video.paused,false);
  assert.equal(video.currentTime,20);
  assert.equal(requests,0);
  if(outcome==='leave'){
   document.pictureInPictureElement=null;fire('leavepictureinpicture');
   assert.equal(api.state().pip,false);
   assert.equal(handlers.get('seekto'),null);
   assert.equal(api.pictureInPictureTarget(),video);
  }else if(outcome==='retry'){
   await api.command({type:'pip'});
   assert.equal(requests,1);
   assert.equal(api.state().pip,true);
   assert.equal(api.state().pipRetry,false);
   assert.equal(messages.filter(m=>m==='pip-explicit-retry').length,1);
  }else if(outcome==='switch'){
   api.setPageVisible(false);
   assert.equal(video.paused,true);
  }else{
   f.setHidden(true);api.setScreenLocked(true);api.setPageVisible(false);
   assert.equal(video.paused,false);
  }
  assert.equal(exits,0);
 }
});

test('a temporary inline mode, a new enter or a changed owner cannot dismiss a live PiP',()=>{
 for(const event of ['reverted','reentered','owner']){
  const f=setup(),{video,document,api}=f;
  const fire=type=>video.dispatchEvent(new Event(type));
  document.pictureInPictureElement=video;video.webkitPresentationMode='picture-in-picture';fire('enterpictureinpicture');
  video.webkitPresentationMode='inline';fire('webkitpresentationmodechanged');
  if(event==='reverted')video.webkitPresentationMode='picture-in-picture';
  if(event==='reentered')fire('enterpictureinpicture');
  if(event==='owner')document.pictureInPictureElement={isConnected:true,tagName:'VIDEO',webkitPresentationMode:'inline'};
  for(let i=0;i<4;i++)f.drainTimers();
  assert.equal(api.pictureInPictureTarget(),null,event);
  assert.equal(api.element(),document.pictureInPictureElement);
 }
});

test('WebKit may announce its return inline before the legacy mode property actually changes',()=>{
 for(const type of ['webkitpresentationmodechanged','webkitendfullscreen']){
  const f=setup(),{video,document,api}=f;
  document.pictureInPictureElement=video;video.webkitPresentationMode='picture-in-picture';
  video.dispatchEvent(new Event('enterpictureinpicture'));
  video.dispatchEvent(new Event(type));
  assert.equal(api.state().pip,true);
  video.webkitPresentationMode='inline';
  for(let i=0;i<4;i++)f.drainTimers();
  assert.equal(api.pictureInPictureTarget(),video,type);
 }
});

test('a stale fullscreen flag after an inline PiP return cannot hide the control or override a real new fullscreen',()=>{
 for(const leave of [false,true]){
  const f=setup({hostname:'m.youtube.com'}),{video,document,api}=f;
  const fire=type=>video.dispatchEvent(new Event(type));
  video.webkitDisplayingFullscreen=true;video.webkitPresentationMode='fullscreen';fire('webkitbeginfullscreen');
  document.pictureInPictureElement=video;video.webkitPresentationMode='picture-in-picture';fire('enterpictureinpicture');
  video.webkitPresentationMode='inline';
  if(leave)document.pictureInPictureElement=null;
  fire(leave?'leavepictureinpicture':'webkitpresentationmodechanged');
  for(let i=0;i<4;i++)f.drainTimers();
  assert.equal(api.state().fullscreen,false);
  assert.equal(api.pictureInPictureTarget(),video);
  fire('webkitbeginfullscreen');
  assert.equal(api.state().fullscreen,true);
  assert.equal(api.pictureInPictureTarget(),null);
 }
});

test('a confirmed leave outlives stale standard, WebKit or both PiP properties until a fresh entry',async()=>{
 for(const stale of ['standard','legacy','both','lateInline']){
  const f=setup({hostname:'m.youtube.com'}),{document,api,video}=f;
  const fire=name=>video.dispatchEvent(new Event(name));
  let calls=0;
  await api.command({type:'play'});
  video.webkitPresentationMode='fullscreen';fire('webkitbeginfullscreen');
  document.pictureInPictureElement=video;video.webkitPresentationMode='picture-in-picture';
  fire('enterpictureinpicture');
  if(stale==='legacy')document.pictureInPictureElement=null;
  if(stale==='standard')video.webkitPresentationMode='inline';
  fire('leavepictureinpicture');
  if(stale!=='standard')assert.equal(api.state().pip,true,'let native properties settle first');
  for(let i=0;i<4;i++)f.drainTimers();
  if(stale==='lateInline'){video.webkitPresentationMode='inline';fire('webkitpresentationmodechanged');}
  assert.equal(api.state().pip,false,stale);
  assert.equal(api.pictureInPictureTarget(),video,stale);
  assert.equal(video.currentTime,20);assert.equal(video.paused,false);
  video.webkitSetPresentationMode=mode=>{calls++;video.webkitPresentationMode=mode;};
  const next=api.command({type:'pip'});
  document.pictureInPictureElement=video;fire('enterpictureinpicture');
  assert.equal((await next).pip,true,stale);
  assert.equal(calls,1);
  assert.equal(api.pictureInPictureTarget(),null);
 }
});

test('a pending request cannot keep swallowing taps after a native cancellation',async()=>{
 const f=setup({hostname:'m.youtube.com'}),{api,video}=f;
 let calls=0;
 video.webkitSetPresentationMode=mode=>{if(++calls===2)video.webkitPresentationMode=mode;};
 const first=assert.rejects(api.command({type:'pip'}));
 video.dispatchEvent(new Event('leavepictureinpicture'));
 assert.equal(api.state().pipPending,false);
 assert.equal((await api.command({type:'pip'})).pip,true);
 assert.equal(calls,2);
 await first;
});

test('a new enter while both PiP properties stay true supersedes a pending leave',()=>{
 const f=setup({hostname:'m.youtube.com'}),{api,document,video}=f;
 video.webkitPresentationMode='picture-in-picture';document.pictureInPictureElement=video;
 video.dispatchEvent(new Event('enterpictureinpicture'));
 video.dispatchEvent(new Event('leavepictureinpicture'));
 f.drainTimers();
 video.dispatchEvent(new Event('enterpictureinpicture'));
 for(let i=0;i<4;i++)f.drainTimers();
 assert.equal(api.state().pip,true);
 assert.equal(api.pictureInPictureTarget(),null);
});

test('trusted Play during a delayed system entry survives the previous fullscreen deadline',async()=>{
 for(const changeURL of [false,true]){
  const f=setup({hostname:'m.youtube.com'}),{api,video}=f;
  let now=0;f.context.Date={now:()=>now};
  await api.command({type:'play'});
  video.webkitPresentationMode='fullscreen';video.dispatchEvent(new Event('webkitbeginfullscreen'));
  video.webkitPresentationMode='inline';video.dispatchEvent(new Event('webkitendfullscreen'));
  f.nativePause();
  now=1700;
  if(changeURL)f.context.location.href='https://m.youtube.com/watch?v=1&t=20';
  video.dispatchEvent(new Event('enterpictureinpicture'));
  now=1800;f.drainTimers();
  assert.equal(api.state().pipPending,true);
  now=1850;f.nativePlay();
  assert.equal(video.paused,false);
  video.webkitPresentationMode='picture-in-picture';
  f.drainTimers();
  assert.equal(api.state().pip,true);
  assert.equal(video.paused,false);
 }
});

test('a hidden YouTube fullscreen handoff tolerates a late first PiP signal, but eventually releases a plain exit',async()=>{
 for(const opens of [false,true]){
  const f=setup({hostname:'m.youtube.com'}),{api,video}=f;
  let now=0;f.context.Date={now:()=>now};
  await api.command({type:'play'});
  video.webkitPresentationMode='fullscreen';video.dispatchEvent(new Event('webkitbeginfullscreen'));
  video.webkitPresentationMode='inline';video.dispatchEvent(new Event('webkitendfullscreen'));
  api.setPageVisible(false);
  now=1450;f.drainTimers(1450);assert.equal(video.paused,false);
  if(opens){video.webkitPresentationMode='picture-in-picture';video.dispatchEvent(new Event('enterpictureinpicture'));}
  now=1800;f.drainTimers();
  assert.equal(video.paused,!opens);
 }
});

test('a delayed system PiP entry never briefly publishes an unprotected inline report',async()=>{
 const f=setup({hostname:'m.youtube.com'}),{api,video}=f,reports=[];
 await api.command({type:'play'});
 f.context.webkit={messageHandlers:{atmaMedia:{postMessage:m=>{if(m.available)reports.push(m);}}}};
 video.dispatchEvent(new Event('enterpictureinpicture'));
 assert.ok(reports.length);
 assert.equal(reports.every(m=>m.pip||m.pipPending||m.fullscreenHandoff),true);
});

test('a playing YouTube fullscreen transfer can accept one site continuation across reordered native pauses',async()=>{
 for(const order of ['pause-first','mode-first','event-first','pending']){
  const f=setup({hostname:'m.youtube.com'}),{api,video}=f;
  const fire=name=>video.dispatchEvent(new Event(name));
  await api.command({type:'play'});
  video.webkitPresentationMode='fullscreen';fire('webkitbeginfullscreen');
  if(order==='pending')fire('enterpictureinpicture');
  if(order==='mode-first'||order==='event-first')video.webkitPresentationMode='picture-in-picture';
  if(order==='event-first')fire('enterpictureinpicture');
  f.nativePause();
  if(order==='pause-first'){video.webkitPresentationMode='picture-in-picture';fire('enterpictureinpicture');}
  assert.equal(video.paused,true,'ATMA must never restart on its own');
  await video.play();
  assert.equal(video.paused,false,order);
  video.webkitPresentationMode='picture-in-picture';fire('webkitpresentationmodechanged');
  f.nativePause();
  await assert.rejects(video.play(),{name:'NotAllowedError'});
  assert.equal(video.currentTime,20);
 }
});

test('PiP continuation depends on playback progress rather than 250 and 450 ms cutoffs',async()=>{
 for(const origin of ['fullscreen','button'])for(const [pauseDelay,playDelay] of [[251,30],[30,451],[310,110],[575,610],[750,900]]){
  const f=setup({hostname:'m.youtube.com'}),{api,document,video}=f,traces=[];
  let now=4000;f.context.Date={now:()=>now};
  f.context.webkit={messageHandlers:{atmaMedia:{postMessage:m=>{if(m.pipTrace)traces.push(m.pipTrace);}}}};
  await api.command({type:'play'});
  if(origin==='button')await api.command({type:'pip'});
  else{
   video.webkitPresentationMode='fullscreen';video.dispatchEvent(new Event('webkitbeginfullscreen'));
   document.pictureInPictureElement=video;video.webkitPresentationMode='picture-in-picture';
   video.dispatchEvent(new Event('enterpictureinpicture'));
  }
  for(const sample of [242,484])if(sample<pauseDelay){
   video.currentTime=20+sample/1000;
   for(let i=0;i<5;i++)video.dispatchEvent(new Event('timeupdate'));
  }
  const position=video.currentTime;
  now+=pauseDelay;f.nativePause();
  now+=playDelay;
  assert.equal(video.paused,true);
  await video.play();
  assert.equal(video.paused,false);
  assert.equal(video.currentTime,position);
  assert.equal(traces.filter(t=>t==='pip-transfer-wait').length,1);
  assert.equal(traces.filter(t=>t==='pip-pause-event').length,1);
  assert.equal(traces.filter(t=>t==='pip-transition-pause').length,1);
  f.nativePause();
  await assert.rejects(video.play(),{name:'NotAllowedError'});
  f.nativePlay();
  assert.equal(video.paused,false);
  assert.equal(traces.filter(t=>t==='pip-native-play').length,1);
 }
});

test('after confirmed PiP playback a pause cannot be undone by the site, even in the first 250 ms',async()=>{
 for(const origin of ['fullscreen','button'])for(const event of ['playing','timeupdate','seeked','explicit']){
  const f=setup({hostname:'m.youtube.com'}),{api,video}=f;
  await api.command({type:'play'});
  if(origin==='button')await api.command({type:'pip'});
  else{
    video.webkitPresentationMode='fullscreen';video.dispatchEvent(new Event('webkitbeginfullscreen'));
    video.webkitPresentationMode='picture-in-picture';video.dispatchEvent(new Event('enterpictureinpicture'));
  }
  if(event==='explicit')await api.command({type:'pause'});
  else{
    if(event==='timeupdate'){
      for(let i=0;i<3;i++){video.currentTime+=0.1;video.dispatchEvent(new Event(event));}
    }else video.dispatchEvent(new Event(event));
    f.nativePause();
  }
  await assert.rejects(video.play(),{name:'NotAllowedError'});
  assert.equal(video.paused,true);
 }
});

test('a cancelled or expired transfer cannot restart a paused or reused player',async()=>{
 for(const action of ['error','ended','seeking','seeked','loadstart','emptied','latePause','latePlay']){
  const f=setup({hostname:'m.youtube.com'}),{api,video}=f;
  let now=5000;f.context.Date={now:()=>now};
  video.currentSrc='blob:reused-player';
  await api.command({type:'play'});await api.command({type:'pip'});
  if(action==='latePause')now+=60000;
  f.nativePause();
  if(action==='latePlay')now+=60000;
  if(action==='ended')video.ended=true;
  if(action==='error')video.error={code:3};
  video.dispatchEvent(new Event(action));
  video.error=null;video.ended=false;
  await assert.rejects(video.play(),{name:'NotAllowedError'},action);
  assert.equal(video.paused,true);
 }
});

test('an intermediate inline pause has only one bounded continuation for the subsequent system PiP',async()=>{
 for(const action of ['continue','late','reuse','explicit','source']){
  const f=setup({hostname:'m.youtube.com'}),{api,video}=f;
  let now=5000;f.context.Date={now:()=>now};
  await api.command({type:'play'});
  video.webkitPresentationMode='fullscreen';video.dispatchEvent(new Event('webkitbeginfullscreen'));
  video.webkitPresentationMode='inline';video.dispatchEvent(new Event('webkitendfullscreen'));
  now+=50;f.nativePause();
  if(action==='explicit')await api.command({type:'pause'});
  if(action==='source')video.currentSrc='blob:other';
  if(action==='reuse')video.dispatchEvent(new Event('emptied'));
  now+=650;video.webkitPresentationMode='picture-in-picture';video.dispatchEvent(new Event('enterpictureinpicture'));
  now+=action==='late'?60000:510;
  if(action==='continue'){
   await video.play();
   assert.equal(video.paused,false);
   f.nativePause();
  }
  await assert.rejects(video.play(),{name:'NotAllowedError'},action);
  assert.equal(video.paused,true);
 }
});

test('after a missing leave a fresh standard owner is recognized even on the original node',async()=>{
 const f=setup(),{api,video,document}=f;
 const fire=type=>video.dispatchEvent(new Event(type));
 for(let cycle=0;cycle<3;cycle++){
  document.pictureInPictureElement=video;video.webkitPresentationMode='picture-in-picture';fire('enterpictureinpicture');
  assert.equal(api.state().pip,true);
  video.webkitPresentationMode='inline';fire('webkitpresentationmodechanged');
  for(let i=0;i<4;i++)f.drainTimers();
  assert.equal(api.pictureInPictureTarget(),video);
  document.pictureInPictureElement=null;
  assert.equal(api.state().pip,false);
  document.pictureInPictureElement=video;
  assert.equal(api.state().pip,true);
  fire('enterpictureinpicture');
  assert.equal(api.pictureInPictureTarget(),null);
  await assert.rejects(api.command({type:'pip'}));
 }
});

test('explicit pauses, a changed source, hidden pages and pauses before a later PiP session remain paused',async()=>{
 for(const action of ['explicit','source','hidden','later','cancel']){
  const f=setup({hostname:'m.youtube.com'}),{api,video}=f;
  const fire=name=>video.dispatchEvent(new Event(name));
  let now=3000;f.context.Date={now:()=>now};
  video.currentSrc='blob:old';
  await api.command({type:'play'});
  video.webkitPresentationMode='fullscreen';fire('webkitbeginfullscreen');
  if(action==='explicit')await api.command({type:'pause'});else f.nativePause();
  if(action==='source')video.currentSrc='blob:new';
  if(action==='hidden')f.setHidden(true);
  if(action==='later')now+=900;
  if(action==='cancel')fire('leavepictureinpicture');
  video.webkitPresentationMode='picture-in-picture';fire('enterpictureinpicture');
  await assert.rejects(video.play(),{name:'NotAllowedError'});
  assert.equal(video.paused,true,action);
 }
});

test('a hidden PiP dismissal gives iOS time to deliver a late lock without losing audio',async()=>{
 const f=setup({hostname:'m.youtube.com'}),{api,video}=f;
 await api.command({type:'play'});await api.command({type:'pip'});
 f.setHidden(true);
 video.webkitPresentationMode='inline';video.dispatchEvent(new Event('leavepictureinpicture'));
 f.drainTimers(1300);
 assert.equal(video.paused,false);
 api.setScreenLocked(true);
 f.drainTimers();
 assert.equal(video.paused,false);
 assert.equal(video.currentTime,20);
});

test('PiP may close before visibility changes, without extending the total lock grace or overriding pause',async()=>{
 for(const action of ['lock','pause','close']){
  const f=setup({hostname:'m.youtube.com'}),{api,video}=f;
  let now=0;f.context.Date={now:()=>now};
  await api.command({type:'play'});await api.command({type:'pip'});
  video.webkitPresentationMode='inline';video.dispatchEvent(new Event('leavepictureinpicture'));
  now=50;f.setHidden(true);
  // The first timer may itself arrive late. Only the remaining budget is allowed.
  now=action==='close'?1750:1200;f.drainTimers(now);
  assert.equal(video.paused,false,action);
  if(action==='close'){
   now=2399;f.drainTimers(649);assert.equal(video.paused,false);
   now=2400;f.drainTimers(650);assert.equal(video.paused,true);
   assert.equal(api.state().pipHandoff,false);
  }else{
   if(action==='pause'){now=1250;await api.command({type:'pause'});}
   now=1300;api.setScreenLocked(true);
   now=3000;f.drainTimers();
   assert.equal(video.paused,action==='pause');
   assert.equal(video.currentTime,20);
  }
 }
});

test('late system entry reserves the current player and cancels the transient fullscreen timer',async()=>{
 const f=setup({hostname:'m.youtube.com'}),{api,video}=f;
 await api.command({type:'play'});
 video.webkitPresentationMode='fullscreen';video.dispatchEvent(new Event('webkitbeginfullscreen'));
 video.webkitPresentationMode='inline';video.dispatchEvent(new Event('webkitendfullscreen'));
 assert.equal(api.pictureInPictureTarget(),null);
 await assert.rejects(api.command({type:'pip'}));
 video.dispatchEvent(new Event('enterpictureinpicture'));
 assert.equal(api.state().pipPending,true);
 f.drainTimers();
 assert.equal(api.pictureInPictureTarget(),null);
 video.webkitPresentationMode='picture-in-picture';
 f.drainTimers();
 assert.equal(api.state().pipPending,false);
 assert.equal(api.state().pip,true);
 assert.equal(api.state().fullscreenHandoff,false);
 assert.equal(video.paused,false);
});

test('a pending PiP request survives transient invisibility without seeking or starting playback',async()=>{
 const f=setup({hostname:'m.youtube.com'}),{api,video}=f;
 await api.command({type:'play'});
 const events=[];f.context.webkit={messageHandlers:{atmaMedia:{postMessage:m=>events.push(m)}}};
 let calls=0;video.webkitSetPresentationMode=()=>calls++;
 const requests=Array.from({length:8},()=>api.command({type:'pip'}));
 assert.equal(calls,1);
 assert.equal(api.state().pipPending,true);
 assert.equal(api.state().pip,false);
 assert.equal(events.some(m=>m.pipPending===true),true);
 api.setPageVisible(false);
 assert.equal(video.paused,false);
 video.webkitPresentationMode='picture-in-picture';video.dispatchEvent(new Event('webkitpresentationmodechanged'));
 await Promise.all(requests);
 api.setPageVisible(true);
 f.drainTimers();
 assert.equal(calls,1);
 assert.equal(api.state().pip,true);
 assert.equal(api.state().pipPending,false);
 assert.equal(video.paused,false);
 assert.equal(video.currentTime,20);
});

test('a denied request releases its reservation and cannot leave an invisible player running',async()=>{
 const f=setup({hostname:'m.youtube.com'}),{api,video}=f;
 await api.command({type:'play'});
 video.webkitSetPresentationMode=()=>{};
 const failed=assert.rejects(api.command({type:'pip'}),/did not open/);
 api.setPageVisible(false);
 assert.equal(video.paused,false);
 f.drainTimers();
 await failed;
 assert.equal(api.state().pipPending,false);
 assert.equal(video.paused,true);
 api.setPageVisible(true);
 assert.equal(api.pictureInPictureTarget(),video);
 await assert.rejects(video.play(),{name:'NotAllowedError'});
});

test('a manual pause while PiP opens stays paused even after a delayed native confirmation',async()=>{
 const f=setup({hostname:'m.youtube.com'}),{api,video}=f;
 await api.command({type:'play'});
 video.webkitSetPresentationMode=()=>{};
 const request=api.command({type:'pip'});
 await api.command({type:'pause'});
 video.webkitPresentationMode='picture-in-picture';
 video.dispatchEvent(new Event('webkitpresentationmodechanged'));
 assert.equal((await request).paused,true);
 assert.equal(api.state().pipPending,false);
 api.setScreenLocked(true);
 f.drainTimers();
 assert.equal(video.currentTime,20);
 await assert.rejects(video.play(),{name:'NotAllowedError'});
});

test('native enter before fullscreen exit survives a temporary inline frame and duplicate events',async()=>{
 const f=setup({hostname:'m.youtube.com'}),{api,video}=f;
 await api.command({type:'play'});
 video.webkitPresentationMode='fullscreen';video.dispatchEvent(new Event('webkitbeginfullscreen'));
 video.dispatchEvent(new Event('enterpictureinpicture'));
 video.webkitPresentationMode='inline';video.dispatchEvent(new Event('webkitendfullscreen'));
 video.dispatchEvent(new Event('webkitpresentationmodechanged'));
 assert.equal(api.state().pipPending,true);
 api.setPageVisible(false);
 f.drainTimers();
 assert.equal(video.paused,false);
 video.webkitPresentationMode='picture-in-picture';
 f.drainTimers();
 assert.equal(api.state().pip,true);
 assert.equal(api.state().pipPending,false);
 assert.equal(video.paused,false);
});

test('fullscreen through inline to system PiP tolerates a hidden page and immediate lock',async()=>{
 for(const lockFirst of [true,false]){
  const f=setup({hostname:'m.youtube.com'});
  f.api.setBackground(false);
  await f.api.command({type:'play'});
  f.video.webkitPresentationMode='fullscreen';
  f.video.dispatchEvent(new Event('webkitbeginfullscreen'));
  f.video.webkitPresentationMode='inline';
  f.video.dispatchEvent(new Event('webkitendfullscreen'));
  f.setHidden(true);
  if(lockFirst)f.api.setScreenLocked(true);
  f.api.setPageVisible(false);
  if(!lockFirst)f.api.setScreenLocked(true);
  assert.equal(f.api.state().fullscreenHandoff,true);
  f.document.pictureInPictureElement=f.video;
  f.video.dispatchEvent(new Event('enterpictureinpicture'));
  f.drainTimers();
  assert.equal(f.api.state().pip,true);
  assert.equal(f.api.state().fullscreenHandoff,false);
  assert.equal(f.video.paused,false);
  assert.equal(f.video.currentTime,20);
 }
});

test('a stale leave cannot displace a newer system PiP session or cancel its seek handler',()=>{
 const handlers=new Map(),mediaSession={setActionHandler(type,value){handlers.set(type,value);}};
 const f=setup({mediaSession});
 f.video.webkitPresentationMode='picture-in-picture';
 f.video.dispatchEvent(new Event('webkitpresentationmodechanged'));
 f.video.dispatchEvent(new Event('leavepictureinpicture'));
 f.video.webkitPresentationMode='inline';
 f.document.pictureInPictureElement=f.video;
 f.video.dispatchEvent(new Event('enterpictureinpicture'));
 f.drainTimers();
 assert.equal(f.api.state().pip,true);
 assert.equal(typeof handlers.get('seekto'),'function');
 assert.equal(f.api.pictureInPictureTarget(),null);
});

test('WebKit mode can settle after system enter without a subsequent event',()=>{
 const handlers=new Map(),mediaSession={setActionHandler(type,value){handlers.set(type,value);}};
 const f=setup({mediaSession});
 f.video.dispatchEvent(new Event('enterpictureinpicture'));
 f.video.dispatchEvent(new Event('webkitpresentationmodechanged'));
 assert.equal(f.api.state().pip,false);
 f.document.pictureInPictureElement=f.video;
 f.drainTimers();
 assert.equal(f.api.state().pip,true);
 assert.equal(typeof handlers.get('seekto'),'function');
});

test('a late check from an earlier video cannot reclaim a newer player after its exit',async()=>{
 const f=setup();
 f.video.dispatchEvent(new Event('enterpictureinpicture'));
 const next=replacePlayer(f);
 await f.api.command({type:'pip'},next);
 next.webkitPresentationMode='inline';
 next.dispatchEvent(new Event('webkitpresentationmodechanged'));
 f.video.isConnected=true;
 f.video.webkitPresentationMode='picture-in-picture';
 f.drainTimers();
 assert.equal(f.api.element(),next);
 assert.equal(f.api.pictureInPictureTarget(),next);
});

test('replacing a pending source allows a fresh request while the old request rejects',async()=>{
 const f=setup();
 let requests=0;
 f.video.currentSrc='blob:first';
 f.video.webkitSetPresentationMode=mode=>{if(++requests===2)f.video.webkitPresentationMode=mode;};
 const old=assert.rejects(f.api.command({type:'pip'}));
 f.video.currentSrc='blob:second';
 f.video.dispatchEvent(new Event('emptied'));
 const next=f.api.command({type:'pip'});
 assert.equal(requests,2);
 f.drainTimers();
 await old;
 assert.equal((await next).pip,true);
 assert.equal(f.video.paused,true);
});

test('cancelling an unresolved request prevents its late completion from reclaiming PiP',async()=>{
 const f=setup();
 f.video.webkitSupportsPresentationMode=()=>false;
 f.document.pictureInPictureEnabled=true;
 let complete;
 f.video.requestPictureInPicture=()=>new Promise(resolve=>{complete=resolve;});
 const cancelled=assert.rejects(f.api.command({type:'pip'}),/cancelled/);
 await f.api.release();
 const next=replacePlayer(f);
 f.drainTimers();
 await f.api.command({type:'pip'},next);
 f.video.webkitPresentationMode='picture-in-picture';
 complete();
 await cancelled;
 assert.equal(f.api.element(),next);
 assert.equal(f.api.pictureInPictureTarget(),null);
});

test('a hidden old PiP element does not block the visible player or reclaim its presentation',async()=>{
 const f=setup(),Media=f.context.HTMLMediaElement;
 await f.api.command({type:'pip'});
 f.video.getBoundingClientRect=()=>({width:640,height:360,top:-800,bottom:-440});
 const replacement=Object.assign(new Media(),{
  tagName:'VIDEO',readyState:4,paused:true,duration:200,
  webkitPresentationMode:'inline',webkitSupportsPresentationMode:()=>true,
  webkitSetPresentationMode(mode){this.webkitPresentationMode=mode;},
  getBoundingClientRect:()=>({width:640,height:360}),
 });
 f.document.querySelectorAll=()=>[f.video,replacement];
 assert.equal(f.api.pictureInPictureTarget(),replacement);
 assert.equal((await f.api.command({type:'pip'},replacement)).pip,true);
 f.video.dispatchEvent(new Event('webkitpresentationmodechanged'));
 assert.equal(f.api.element(),replacement);
});

test('the PiP overlay targets the displayed video when another media element is playing offscreen',()=>{
 const f=setup(),Media=f.context.HTMLMediaElement;
 const hidden=Object.assign(new Media(),{
  tagName:'VIDEO',readyState:4,paused:false,ended:false,webkitSupportsPresentationMode:()=>true,
  getBoundingClientRect:()=>({width:1000,height:600,top:-800,bottom:-200})
 });
 const audio=Object.assign(new Media(),{tagName:'AUDIO',readyState:4,paused:false,getBoundingClientRect:()=>({width:0,height:0})});
 f.document.querySelectorAll=selector=>selector==='video'?[hidden,f.video]:[hidden,f.video,audio];
 assert.equal(f.api.element(),hidden);
 assert.equal(f.api.pictureInPictureTarget(),f.video);
});
test('releasing a media page pauses playback and closes the page presentation',async()=>{
 const f=setup();await f.api.command({type:'play'});await f.api.command({type:'pip'});
 assert.equal(typeof f.api.release,'function');await f.api.release();assert.equal(f.video.paused,true);assert.equal(f.video.webkitPresentationMode,'inline');
});

test('release asks only one API to close a window advertised by both APIs',async()=>{
 const f=setup(),calls=[];
 await f.api.command({type:'play'});
 f.document.pictureInPictureElement=f.video;
 f.video.webkitPresentationMode='picture-in-picture';
 f.video.dispatchEvent(new Event('enterpictureinpicture'));
 f.video.webkitSetPresentationMode=mode=>calls.push(mode);
 f.document.exitPictureInPicture=async()=>{calls.push('exit');f.document.pictureInPictureElement=null;f.video.webkitPresentationMode='inline';};
 await f.api.release();
 assert.deepEqual(calls,['exit']);
 assert.equal(f.video.paused,true);
});

test('pending ownership stays with the selected visible video and cannot jump to a larger hidden one',async()=>{
 const f=setup(),{api,video}=f;
 const other=Object.assign(new f.context.HTMLMediaElement(),{tagName:'VIDEO',readyState:4,paused:false,
   getBoundingClientRect:()=>({width:1280,height:720,top:-900,bottom:-180})});
 f.document.querySelectorAll=()=>[other,video];
 video.webkitSetPresentationMode=()=>{};
 const target=api.pictureInPictureTarget();
 assert.equal(target,video);
 const request=api.command({type:'pip'},target);
 assert.equal(api.element(),video);
 assert.equal(api.state().pipPending,true);
 video.webkitPresentationMode='picture-in-picture';
 video.dispatchEvent(new Event('webkitpresentationmodechanged'));
 assert.equal((await request).pip,true);
});

test('a website cannot start video before the user requests playback',async()=>{
 const f=setup();await f.video.play().catch(()=>{});assert.equal(f.video.paused,true);
 await f.api.command({type:'play'});assert.equal(f.video.paused,false);
});
test('closing a hidden PiP pauses and blocks automatic resume until explicit Play',async()=>{
 const f=setup();await f.api.command({type:'play'});await f.api.command({type:'pip'});
 f.video.dispatchEvent(new Event('webkitpresentationmodechanged'));
 f.api.setPageVisible?.(false);assert.equal(f.video.paused,false,'A visible PiP may play outside its website tab');
 f.video.webkitPresentationMode='inline';f.video.dispatchEvent(new Event('webkitpresentationmodechanged'));
 assert.equal(f.video.paused,true,'Closing PiP must not leave hidden audio');
 await f.video.play().catch(()=>{});assert.equal(f.video.paused,true,'The website must not undo the closure');
 await f.api.command({type:'play'});assert.equal(f.video.paused,false,'An explicit Play can resume background listening');
});
test('hiding an inline page revokes its playback rather than leaving invisible audio',async()=>{
 const f=setup();await f.api.command({type:'play'});f.api.setPageVisible?.(false);
 assert.equal(f.video.paused,true);await f.video.play().catch(()=>{});assert.equal(f.video.paused,true);
 f.api.setPageVisible?.(true);await f.api.command({type:'play'});assert.equal(f.video.paused,false);
});
test('locking the screen preserves an intentionally started player',async()=>{
 const f=setup();await f.api.command({type:'play'});await f.api.command({type:'pip'});
 f.video.dispatchEvent(new Event('webkitpresentationmodechanged'));f.api.setScreenLocked?.(true);
 f.document.hidden=true;f.document.dispatchEvent(new Event('visibilitychange'));
 assert.equal(f.video.paused,false);
 f.video.webkitPresentationMode='inline';f.video.dispatchEvent(new Event('webkitpresentationmodechanged'));
 assert.equal(f.video.paused,false,'Locking may hide the system window but must keep intentional audio');
});

test('closing PiP outside the app pauses even when its tab remains selected',async()=>{
 const f=setup();await f.api.command({type:'play'});await f.api.command({type:'pip'});
 f.video.dispatchEvent(new Event('webkitpresentationmodechanged'));
 f.document.hidden=true;f.video.webkitPresentationMode='inline';f.video.dispatchEvent(new Event('webkitpresentationmodechanged'));
 assert.equal(f.api.state().pipHandoff,true);
 f.drainTimers();
 assert.equal(f.api.state().pipHandoff,false);assert.equal(f.video.paused,true);
});

test('a lock notification arriving after PiP dismissal keeps the already playing audio',async()=>{
 const f=setup();await f.api.command({type:'play'});await f.api.command({type:'pip'});
 f.video.dispatchEvent(new Event('webkitpresentationmodechanged'));
 f.document.hidden=true;f.video.webkitPresentationMode='inline';
 f.video.dispatchEvent(new Event('webkitpresentationmodechanged'));
 f.api.setScreenLocked(true);f.api.setPageVisible(false);f.drainTimers();
 assert.equal(f.video.paused,false);assert.equal(f.api.state().pipHandoff,true);
 await f.api.command({type:'pause'});assert.equal(f.api.state().pipHandoff,false);
 await f.video.play().catch(()=>{});assert.equal(f.video.paused,true);
});

test('playing PiP survives a lock even when ordinary background playback is off',async()=>{
 const f=setup();f.api.setBackground(false);
 await f.api.command({type:'play'});await f.api.command({type:'pip'});
 f.video.webkitPresentationMode='inline';f.video.dispatchEvent(new Event('webkitpresentationmodechanged'));
 f.document.hidden=true;f.document.dispatchEvent(new Event('visibilitychange'));
 f.api.setScreenLocked(true);f.api.setPageVisible(false);f.drainTimers();
 assert.equal(f.video.paused,false);assert.equal(f.api.state().pipHandoff,true);
 await f.api.command({type:'pause'});
 assert.equal(f.video.paused,true);assert.equal(f.api.state().pipHandoff,false);
});

test('a paused PiP does not start playing when the screen locks',async()=>{
 const f=setup();await f.api.command({type:'pip'});f.video.dispatchEvent(new Event('webkitpresentationmodechanged'));
 f.api.setScreenLocked(true);f.document.hidden=true;f.video.webkitPresentationMode='inline';
 f.video.dispatchEvent(new Event('webkitpresentationmodechanged'));f.drainTimers();
 assert.equal(f.video.paused,true);assert.equal(f.api.state().pipHandoff,false);
});

test('hiding the page during lock does not pause PiP before the presentation event arrives',async()=>{
 const f=setup();f.api.setBackground(false);
 await f.api.command({type:'play'});await f.api.command({type:'pip'});
 f.api.setScreenLocked(true);f.document.hidden=true;f.video.webkitPresentationMode='inline';
 f.api.setPageVisible(false);
 assert.equal(f.api.state().pipHandoff,true);assert.equal(f.video.paused,false);
 f.video.dispatchEvent(new Event('webkitpresentationmodechanged'));f.drainTimers();
 assert.equal(f.video.paused,false);
});

test('a website cannot undo a pause made in the system PiP controls',async()=>{
 const f=setup();await f.api.command({type:'play'});await f.api.command({type:'pip'});
 f.video.dispatchEvent(new Event('webkitpresentationmodechanged'));f.api.setPageVisible(false);
 f.video.pause();await f.video.play().catch(()=>{});assert.equal(f.video.paused,true);
 await f.api.command({type:'play'});assert.equal(f.video.paused,false);
});
test('a user can play audio from a custom button without a visible audio rectangle',async()=>{
 const f=setup();f.video.tagName='AUDIO';f.video.getBoundingClientRect=()=>({width:0,height:0});
 f.trustedInput();await f.video.play().catch(()=>{});
 assert.equal(f.video.paused,false);
});

test('an internal autoplay event is rejected before the first user playback request',()=>{
 const f=setup();f.nativePlay();assert.equal(f.video.paused,true);
});
test('native PiP Play remains available after a deliberate system pause',async()=>{
 const f=setup();await f.api.command({type:'play'});await f.api.command({type:'pip'});
 f.video.dispatchEvent(new Event('webkitpresentationmodechanged'));f.api.setPageVisible(false);
 f.video.pause();assert.equal(f.video.paused,true);f.nativePlay();assert.equal(f.video.paused,false);
});

test('native JavaScript activation without actual page input cannot authorize playback',async()=>{
 const f=setup();f.context.navigator.userActivation.isActive=true;await f.video.play().catch(()=>{});assert.equal(f.video.paused,true,'WKWebView script evaluation can force activation without a real user request');
});

test('an internal inline play event cannot undo a user pause',async()=>{
 const f=setup();await f.api.command({type:'play'});f.video.pause();f.nativePlay();assert.equal(f.video.paused,true);
});

test('a queued autoplay-denial pause cannot cancel a newer explicit Play',async()=>{
 const f=setup({queuedMediaEvents:true});f.nativePlay();f.flushNextMediaEvent();assert.equal(f.video.paused,true,'Unrequested autoplay must stop immediately');
 await f.api.command({type:'play'});f.flushMediaEvents();assert.equal(f.video.paused,false,'The old guard pause must not revoke the newer user Play');
});
test('a genuine system pause still defeats an automatic restart before its pause event arrives',async()=>{
 const f=setup({queuedMediaEvents:true});await f.api.command({type:'play'});f.flushMediaEvents();
 f.nativePause();f.nativePlay();f.flushMediaEvents();assert.equal(f.video.paused,true,'A real pause must revoke the existing playback even when website events are queued');
});

function captureFixture(){
 let finish,clock=1000,requests=[];const stream={getTracks:()=>[{readyState:'live',kind:'video'}]};
 const devices={getUserMedia(constraints){requests.push({receiver:this,constraints});return new Promise(resolve=>{finish=()=>resolve(stream);});}};
 const f=setup({mediaDevices:devices});f.context.Date={now:()=>clock};
 return {...f,stream,devices,requests,finish:()=>finish(),advance:ms=>clock+=ms};
}
test('an approved camera preview can start after the permission prompt outlasts the playback gesture',async()=>{
 const f=captureFixture();f.trustedInput();const constraints={video:true,audio:false},permission=f.context.navigator.mediaDevices.getUserMedia(constraints);f.advance(5000);f.finish();f.video.srcObject=await permission;
 await f.video.play();assert.equal(f.video.paused,false);assert.equal(f.requests.length,1);assert.equal(f.requests[0].constraints,constraints);assert.equal(f.requests[0].receiver,f.devices);
});
test('camera approval never authorizes an unrelated or hidden media stream',async()=>{
 const f=captureFixture();f.trustedInput();const permission=f.context.navigator.mediaDevices.getUserMedia({video:true});f.advance(5000);f.finish();await permission;
 f.video.srcObject={getTracks:()=>[{readyState:'live',kind:'audio'}]};await assert.rejects(()=>f.video.play(),{name:'NotAllowedError'});
 f.video.srcObject=f.stream;f.trustedInput();await f.video.play();f.api.setPageVisible(false);assert.equal(f.video.paused,true);await assert.rejects(()=>f.video.play(),{name:'NotAllowedError'});
 f.api.setPageVisible(true);await assert.rejects(()=>f.video.play(),{name:'NotAllowedError'});f.trustedInput();await f.video.play();assert.equal(f.video.paused,false);
});
test('camera permission denials remain unchanged and never start capture automatically',async()=>{
 const denial=new DOMException('Permission denied','NotAllowedError');let calls=0;const devices={getUserMedia(){calls++;return Promise.reject(denial);}},f=setup({mediaDevices:devices});
 assert.equal(calls,0);await assert.rejects(()=>f.context.navigator.mediaDevices.getUserMedia({audio:true}),error=>error===denial);assert.equal(calls,1);await assert.rejects(()=>f.video.play(),{name:'NotAllowedError'});
});

test('a newly permitted camera can reuse an element that was deliberately paused for ordinary media',async()=>{
 const f=captureFixture();await f.api.command({type:'play'});await f.api.command({type:'pause'});f.trustedInput();const permission=f.context.navigator.mediaDevices.getUserMedia({video:true});f.advance(5000);f.finish();f.video.srcObject=await permission;await f.video.play();assert.equal(f.video.paused,false);
});
test('a user pause of a granted camera preview cannot be undone automatically',async()=>{
 const f=captureFixture();const permission=f.context.navigator.mediaDevices.getUserMedia({video:true});f.advance(5000);f.finish();f.video.srcObject=await permission;await f.video.play();f.nativePause();await assert.rejects(()=>f.video.play(),{name:'NotAllowedError'});f.trustedInput();await f.video.play();assert.equal(f.video.paused,false);
});

test('the first YouTube player tap starts video before the site reveals the video element',async()=>{
 const f=setup({hostname:'m.youtube.com'});
 const player={contains:video=>video===f.video,getBoundingClientRect:()=>({width:360,height:220})};
 const play={closest:()=>player};
 f.video.getBoundingClientRect=()=>({width:0,height:0});
 await assert.rejects(()=>f.video.play(),{name:'NotAllowedError'});
 f.trustedInput(play);
 await f.video.play();
 assert.equal(f.video.paused,false);
});

test('a tap away from the YouTube player cannot start hidden video',async()=>{
 const f=setup({hostname:'m.youtube.com'});
 const player={contains:()=>false,getBoundingClientRect:()=>({width:360,height:220})};
 f.video.getBoundingClientRect=()=>({width:0,height:0});
 f.trustedInput({closest:()=>player});
 await assert.rejects(()=>f.video.play(),{name:'NotAllowedError'});
 const offscreenPlayer={contains:()=>true,getBoundingClientRect:()=>({width:360,height:220,bottom:0})};
 f.trustedInput({closest:()=>offscreenPlayer});
 await assert.rejects(()=>f.video.play(),{name:'NotAllowedError'});
 f.api.setPageVisible(false);
 f.trustedInput({closest:()=>({...player,contains:()=>true})});
 await assert.rejects(()=>f.video.play(),{name:'NotAllowedError'});
});
