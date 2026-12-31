import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';
import {freezeSlots,removeEntry} from '../BrowserUI/workspace-model.js';
function tileFixture({editing=true,app={id:'custom-image',name:'Saved website',type:'website'},scope='public'}={}){
 const source=fs.readFileSync(new URL('../BrowserUI/app.js',import.meta.url),'utf8');
 class Element{constructor(){this.dataset={};this.events=new Map();this.children=[];this.style={setProperty(){}};this.classList={toggle(){}};}setAttribute(){}addEventListener(name,handler){this.events.set(name,handler);}append(...children){this.children.push(...children);}}
 const opened=[];
 const viewport={scrollLeft:0,clientWidth:360,children:[{}, {}, {}],attributes:new Set(),
  toggleAttribute(){},setAttribute(name){this.attributes.add(name);},removeAttribute(name){this.attributes.delete(name);},
  scrollTo({left}){this.scrollLeft=left;}};
 const page={Element,document:{events:new Map(),addEventListener(name,handler){this.events.set(name,handler);},createElement:()=>new Element(),body:{setPointerCapture(){}}},gesture:null,editing,suppressClickUntil:0,DESKTOP_HOLD_MS:Number(source.match(/DESKTOP_HOLD_MS\s*=\s*(\d+)/)[1]),
  $:()=>viewport,isFolder:()=>false,usesTranslatedShortcutLabel:()=>false,appLabel:app=>app.name,brand:()=>'',watchShortcutArtwork(){},paintShortcutIcon(){},icon:()=>'',setTimeout:()=>1,navigator:{},shortcutMessageCount:()=>0,messageCounts:{},
  showDesktopPage:index=>{viewport.scrollLeft=index*viewport.clientWidth;},hasPrivateWorkspace:()=>false,panel:null,
  poolFor:()=>[app],findEntry:(apps,id)=>({entry:apps.find(app=>app.id===id)}),activate:app=>opened.push(app.id),
  clearTimeout(){},clearHover(){},removeEntry(){},updatePool(){},freezeSlots(){},gridMetrics:()=>({columns:4}),reducedMotion:{matches:true}};
 vm.createContext(page);
 page.ICON_MENU_HOLD_MS=Number(source.match(/ICON_MENU_HOLD_MS\s*=\s*(\d+)/)[1]);
 page.ICON_EDIT_HOLD_MS=Number(source.match(/ICON_EDIT_HOLD_MS\s*=\s*(\d+)/)[1]);
 const itemBegin=source.indexOf('function createItem('),itemEnd=source.indexOf('function activate(',itemBegin);
 const holdBegin=source.indexOf('function beginGesture('),holdEnd=source.indexOf('function clearHover(',holdBegin);
 const swipeBegin=source.indexOf('function swipeDesktopDragPage('),swipeEnd=source.indexOf("document.addEventListener('pointermove'",swipeBegin);
 const releaseBegin=source.indexOf('async function endGesture('),releaseEnd=source.indexOf("document.addEventListener('pointerup', event=>endGesture(event))",releaseBegin);
 vm.runInContext(source.slice(itemBegin,itemEnd)+source.slice(holdBegin,holdEnd)+source.slice(swipeBegin,swipeEnd)+source.slice(releaseBegin,releaseEnd),page);
 const item=page.createItem(app,null,0,scope);
 const event=target=>({button:0,pointerId:1,clientX:20,clientY:30,target:{closest:selector=>selector===target?{}:null},preventDefault(){}});
 return{page,item,event,opened,viewport};
}
test('the remove control never starts the icon hold or drag session',()=>{
 const f=tileFixture();f.item.events.get('pointerdown')(f.event('.app-remove'));assert.equal(f.page.gesture,null);
});
test('the icon label participates in the same desktop hold as the artwork',()=>{
 const f=tileFixture();f.item.events.get('pointerdown')(f.event());assert.equal(f.page.gesture.id,'custom-image');
});
test('a shortcut tap opens once when the button loses its click during a redraw',async()=>{
 const f=tileFixture({editing:false});
 f.item.events.get('pointerdown')(f.event('.app-tile'));
 await f.page.endGesture(f.event());
 assert.deepEqual(f.opened,['custom-image']);
 f.item.children[0].events.get('click')({detail:1});
 assert.deepEqual(f.opened,['custom-image']);
});
test('keyboard activation still opens the shortcut',()=>{
 const f=tileFixture({editing:false});
 f.item.children[0].events.get('click')({detail:0});
 assert.deepEqual(f.opened,['custom-image']);
});
test('holding, cancelling, or moving away does not launch a shortcut',async()=>{
 const f=tileFixture({editing:false});
 const press=()=>f.item.events.get('pointerdown')(f.event('.app-tile'));
 press();f.page.gesture.held=true;await f.page.endGesture(f.event('.app-tile'));
 f.page.suppressClickUntil=0;
 press();await f.page.endGesture(f.event('.app-tile'),true);
 press();await f.page.endGesture({...f.event(),clientX:40});
 assert.deepEqual(f.opened,[]);
});
test('the first horizontal swipe movement follows the finger and a short release turns a page in either direction',async()=>{
 const f=tileFixture({editing:false});
 for(const [start,dx,destination] of [[0,-46,1],[1,46,0]]){
  f.viewport.scrollLeft=start*360;
  const down={...f.event('.app-tile'),pointerType:'touch',timeStamp:100};
  f.page.beginGesture(down,{id:'custom-image'},null);
  const move={...down,clientX:down.clientX+dx,timeStamp:200};
  f.page.moveIconPage(f.page.gesture,move);
  assert.equal(f.viewport.scrollLeft,start*360-dx);
  assert.ok(f.viewport.attributes.has('data-icon-swipe'));
  await f.page.endGesture(move);
  assert.equal(f.viewport.scrollLeft,destination*360);
  assert.equal(f.viewport.attributes.has('data-icon-swipe'),false);
 }
 assert.deepEqual(f.opened,[]);
});
test('a quick swipe recognized only on release turns a page, while a cancelled swipe returns',async()=>{
 const f=tileFixture({editing:false});
 const down={...f.event('.app-tile'),pointerType:'touch',timeStamp:100};
 f.page.beginGesture(down,{id:'custom-image'},null);
 await f.page.endGesture({...down,clientX:-3,timeStamp:145});
 assert.equal(f.viewport.scrollLeft,360);
 f.page.beginGesture(down,{id:'custom-image'},null);
 const move={...down,clientX:-80,timeStamp:250};
 f.page.moveIconPage(f.page.gesture,move);
 await f.page.endGesture(move,true);
 assert.equal(f.viewport.scrollLeft,360);
 assert.equal(f.viewport.attributes.has('data-icon-swipe'),false);
 assert.deepEqual(f.opened,[]);
});
test('private swipe exits only on a completed gesture and the dock stays fixed',async()=>{
 const f=tileFixture({editing:false,scope:'private'});
 let locked=0;
 Object.assign(f.page,{hasPrivateWorkspace:()=>true,privatePageStart:1,desktopPage:1,lockVault:()=>locked++});
 const down={...f.event('.app-tile'),pointerType:'touch',timeStamp:100};
 const move={...down,clientX:100,timeStamp:200};
 f.viewport.scrollLeft=360;
 f.page.beginGesture(down,{id:'custom-image'},null,'private');
 f.page.moveIconPage(f.page.gesture,move);
 assert.equal(f.viewport.scrollLeft,360);
 await f.page.endGesture(move,true);
 assert.equal(locked,0);
 f.page.beginGesture(down,{id:'custom-image'},null,'private');
 await f.page.endGesture(move);
 assert.equal(locked,1);
 assert.equal(f.page.desktopPage,0);
 f.page.beginGesture({...down,target:{closest:selector=>selector==='.desktop-dock'?{}:null}},{id:'custom-image'},null,'private');
 await f.page.endGesture(move);
 assert.equal(locked,1);
 assert.equal(f.viewport.scrollLeft,360);
});
function blankFixture(){
 const f=tileFixture({editing:false});
 const source=fs.readFileSync(new URL('../BrowserUI/app.js',import.meta.url),'utf8');
 const downStart=source.indexOf("document.querySelector('.home').addEventListener('pointerdown',event=>{");
 const downEnd=source.indexOf('function beginGesture(',downStart);
 const page={dataset:{page:'0',scope:'public'},scrollTop:50,scrollHeight:700,clientHeight:500};
 f.viewport.children[0]=page;
 f.page.document.querySelector=()=>f.viewport;
 f.viewport.contains=()=>true;
 f.viewport.addEventListener=(type,handler)=>{f.viewport[type]=handler;};
 let alignments=0;
 Object.assign(f.page,{desktopPage:0,toggleDesktopAlignment:()=>alignments++});
 vm.runInContext('let blankPointer=null,lastBlankTap=null;'+source.slice(downStart,downEnd),f.page);
 const event={...f.event(),pointerType:'touch',isPrimary:true,timeStamp:100};
 return {...f,event,desktop:page,alignments:()=>alignments};
}
test('a swipe from a vacant slot or the viewport follows the same first horizontal motion',async()=>{
 for(const onPage of [true,false]){
  const f=blankFixture();
  const press={...f.event,target:{closest:selector=>onPage&&selector==='.desktop-page'?f.desktop:null}};
  f.viewport.pointerdown(press);
  const diagonal={...press,clientX:12,clientY:40,timeStamp:110};
  f.page.beginBlankSwipe(diagonal);
  assert.equal(f.viewport.scrollLeft,0);
  const horizontal={...press,clientX:-40,clientY:43,timeStamp:180};
  f.page.beginBlankSwipe(horizontal);
  assert.equal(f.viewport.scrollLeft,60);
  await f.page.endGesture(horizontal);
  assert.equal(f.viewport.scrollLeft,360);
  assert.deepEqual(f.opened,[]);
 }
});
test('free padding outside the grid turns the page but cannot align the icons',async()=>{
 const f=blankFixture();
 f.viewport.contains=()=>false;
 for(let n=0;n<2;n++){f.viewport.pointerdown(f.event);f.page.document.events.get('pointerup')(f.event);}
 assert.equal(f.alignments(),0);
 f.viewport.pointerdown(f.event);
 const move={...f.event,clientX:-42,timeStamp:170};
 f.page.beginBlankSwipe(move);
 await f.page.endGesture(move);
 assert.equal(f.viewport.scrollLeft,360);
});
test('vertical blank scrolling works on an overflowing page and does not turn it',async()=>{
 const f=blankFixture();
 f.viewport.pointerdown(f.event);
 const move={...f.event,clientX:22,clientY:2,timeStamp:160};
 f.page.beginBlankSwipe(move);
 assert.equal(f.desktop.scrollTop,78);
 await f.page.endGesture(move);
 assert.equal(f.viewport.scrollLeft,0);
 assert.deepEqual(f.opened,[]);
});
test('a blank single tap stays on the current page and the second tap aligns',()=>{
 const f=blankFixture();
 const release=f.page.document.events.get('pointerup');
 f.viewport.pointerdown(f.event);
 release(f.event);
 assert.equal(f.alignments(),0);
 assert.equal(f.viewport.scrollLeft,0);
 f.viewport.pointerdown(f.event);
 release(f.event);
 assert.equal(f.alignments(),1);
});
test('a 350 ms hold opens the folder icon menu on release; a 750 ms hold edits directly',async()=>{
 const f=tileFixture({editing:false,app:{id:'custom-image',url:'https://example.com',name:'Saved website'}});
 const shown=[],timers=[];
 f.page.setTimeout=(callback,delay)=>{timers.push({callback,delay});return timers.length;};
 f.page.showShortcutMenu=(app,press)=>shown.push([app.id,press.parentId]);
 f.page.setEditing=value=>{f.page.editing=value;};
 const down={...f.event('.app-tile'),pointerType:'touch',timeStamp:100};
 f.page.beginGesture(down,{id:'custom-image',url:'https://example.com'},'folder');
 assert.deepEqual(timers.map(timer=>timer.delay),[750]);
 assert.deepEqual(shown,[]);
 await f.page.endGesture({...down,clientX:29,timeStamp:450});
 assert.deepEqual(shown,[['custom-image','folder']]);
 assert.equal(f.page.editing,false);
 f.page.beginGesture(down,{id:'custom-image',url:'https://example.com'},'folder');
 timers.at(-1).callback();
 assert.equal(f.page.editing,true);
 await f.page.endGesture({...down,clientX:29,timeStamp:850});
 assert.deepEqual(shown,[['custom-image','folder']]);
 assert.deepEqual(f.opened,[]);
});

test('a late edit timer does not turn a 750 ms hold into a menu or a launch',async()=>{
 const f=tileFixture({editing:false});
 const down={...f.event('.app-tile'),pointerType:'touch',timeStamp:100};
 f.page.showShortcutMenu=()=>assert.fail('A continuous hold must bypass the menu');
 f.page.setEditing=value=>{f.page.editing=value;};
 f.item.events.get('pointerdown')(down);
 await f.page.endGesture({...down,timeStamp:850});
 assert.equal(f.page.editing,true);
 assert.deepEqual(f.opened,[]);
});
test('a completed drop removes the dragged artwork before rendering its new slot',async()=>{
 const f=tileFixture(),order=[];
 f.item.events.get('pointerdown')(f.event('.app-tile'));
 f.page.gesture.active=true;
 f.page.gesture.ghost={remove:()=>order.push('remove')};
 f.page.panel=null;
 f.page.updateDropTarget=()=>{f.page.gesture.targetSlot=10;};
 f.page.placeEntry=()=>({changed:true,items:[]});
 f.page.updatePool=async()=>{order.push('render');assert.equal(f.page.gesture,null);};
 await f.page.endGesture(f.event('.app-tile'));
 assert.deepEqual(order,['remove','render']);
});

test('a second finger turns one page and lifting it preserves the first finger’s drag',async()=>{
 const f=tileFixture(),turns=[];
 const current=f.page.gesture={pointerId:1,active:true,pageSwipe:{pointerId:2,x:140,y:80}};
 f.page.turnDesktopDragPage=(drag,direction)=>{assert.equal(drag,current);turns.push(direction);};
 const swipe={pointerId:2,clientX:70,clientY:81,preventDefault(){}};
 f.page.swipeDesktopDragPage(current,swipe);
 f.page.swipeDesktopDragPage(current,{...swipe,clientX:10});
 await f.page.endGesture(swipe);
 assert.deepEqual(turns,[1]);
 assert.equal(current.pageSwipe,null);
 assert.equal(f.page.gesture,current);
 current.pageSwipe={pointerId:3,x:30,y:60};
 await f.page.endGesture({...swipe,pointerId:3,clientX:120,clientY:61});
 assert.deepEqual(turns,[1,-1]);
 assert.equal(f.page.gesture,current);
});

test('opening the editor consumes its release click and accepts the next deliberate press',async()=>{
 const f=tileFixture();
 f.item.events.get('pointerdown')(f.event('.app-tile'));
 await f.page.endGesture(f.event('.app-tile'));
 let blocked=0;
 const click={detail:1,preventDefault(){},stopImmediatePropagation(){blocked++;}};
 f.page.document.events.get('click')(click);
 assert.equal(blocked,1);
 f.page.document.events.get('pointerdown')();
 f.page.document.events.get('click')(click);
 assert.equal(blocked,1);
});

test('removing Mail changes only the current desktop and cancels a pending move of the removed public shortcut',()=>{
 const mail={id:'mail',name:'Почта Mail',url:'https://e.mail.ru/',dockSlot:3};
 const privateMail={id:'mail',name:'Личная почта',url:'https://e.mail.ru/'};
 const f=tileFixture({app:mail}),pools={public:[mail],private:[privateMail]};
 Object.assign(f.page,{pendingVaultMove:'mail',vaultKey:{},freezeSlots,removeEntry,poolFor:scope=>pools[scope],updatePool:async(scope,entries)=>{pools[scope]=entries;}});
 let stopped=0;
 const event={stopPropagation(){stopped++;}};
 f.item.children.at(-1).events.get('pointerdown')(event);
 f.item.children.at(-1).events.get('click')(event);
 assert.equal(stopped,2);
 assert.equal(f.page.pendingVaultMove,null);
 assert.deepEqual(pools.public,[]);
 assert.deepEqual(pools.private,[privateMail]);
 assert.deepEqual(f.opened,[]);
});
