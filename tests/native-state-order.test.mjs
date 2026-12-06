import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';
function setup(){
 const source=fs.readFileSync(new URL('../BrowserUI/app.js',import.meta.url),'utf8');
 const begin=source.indexOf('function consume(next)'),end=source.indexOf('async function newBrowserTab()',begin);
 assert.ok(begin>0&&end>begin);
 const nodes=new Map(),get=id=>{
  if(!nodes.has(id))nodes.set(id,{dataset:{},value:'',attributes:new Map(),css:new Map(),
   setAttribute(name,value){this.attributes.set(name,value);}});
  const node=nodes.get(id);
  node.style??={setProperty:(name,value)=>node.css.set(name,value)};
  return node;
 };
 const context={URL,vaultKey:null,messageCounts:{},$:get,icon:name=>name,escape:value=>String(value??''),profiles:[],state:undefined,panel:null,pendingPanelRequest:null,renderedPanels:[],location:{origin:'http://127.0.0.1:9999'},
  document:{body:{dataset:{}},documentElement:{style:{setProperty(){}}},activeElement:null},
  chooseDesktopSurface(){},updateTabSurface(){},renderApps(){},updateQuickAdd(){},renderTabs(){}};
 context.renderPanel=()=>context.renderedPanels.push(context.panel);
 vm.createContext(context);
 vm.runInContext(source.slice(source.indexOf('function workspaceTabs('),source.indexOf('\nconst reducedMotion',source.indexOf('function workspaceTabs('))),context);vm.runInContext(source.slice(begin,end),context);
 const snapshot=(sequence,extra={})=>({sequence,profileId:'actual-device',mode:'home',panel:null,width:440,height:894,footerHeight:128,activeTabId:'a',tabs:[{id:'a',url:''}],...extra});
 return{context,consume:context.consume,snapshot,get};
}
test('an older native push cannot reopen Settings after its close reply',()=>{
 const f=setup();f.consume(f.snapshot(10,{panel:'settings'}));f.consume(f.snapshot(12));
 f.consume(f.snapshot(11,{panel:'settings'}));
 assert.equal(f.context.panel,null);assert.equal(f.context.state.sequence,12);
 assert.deepEqual(f.context.renderedPanels,['settings',null]);
});
test('out-of-order native state cannot undo a newer tab or its compact toolbar',()=>{
 const f=setup();f.consume(f.snapshot(30,{mode:'browse',activeTabId:'b',url:'https://example.invalid/new',webApp:true,footerHeight:86}));
 f.consume(f.snapshot(29,{activeTabId:'a',url:'https://example.invalid/old'}));
 assert.equal(f.context.state.activeTabId,'b');assert.equal(f.context.state.url,'https://example.invalid/new');
 assert.equal(f.context.document.body.dataset.webApp,'true');
 f.consume(f.snapshot(31,{mode:'browse',activeTabId:'b',url:'https://example.invalid/new',webApp:true,footerHeight:86,media:{playing:true}}));
 assert.equal(f.context.state.media.playing,true,'Newer media updates must still arrive');
});
test('a native sequence cannot be replaced by an unsequenced stale message',()=>{
 const f=setup();f.consume(f.snapshot(20));f.consume(f.snapshot(undefined,{panel:'settings'}));
 assert.equal(f.context.panel,null);assert.equal(f.context.state.sequence,20);
});
test('reload and progress track the active load and ignore older snapshots',()=>{
 const f=setup(),button=f.get('refresh'),progress=f.get('page-load-progress');
 const browse={mode:'browse',url:'https://example.invalid/'};
 f.consume(f.snapshot(20,browse));
 assert.equal(button.innerHTML,'refresh');
 assert.equal(progress.hidden,true);
 f.consume(f.snapshot(22,{...browse,loading:true,loadProgress:0.34}));
 f.consume(f.snapshot(21,{...browse,loading:false}));
 assert.equal(button.innerHTML,'close');
 assert.equal(progress.hidden,false);
 assert.equal(progress.css.get('--page-load-progress'),'34%');
 assert.equal(progress.attributes.get('aria-valuenow'),'34');
 f.consume(f.snapshot(23,{...browse,loading:true,loadProgress:0.71}));
 assert.equal(progress.css.get('--page-load-progress'),'71%');
 f.consume(f.snapshot(24,{...browse,activeTabId:'b',loading:false}));
 assert.equal(button.innerHTML,'refresh');
 assert.equal(progress.hidden,true);
 assert.equal(progress.css.get('--page-load-progress'),'0%');
});
test('the main toolbar caps its visible tab counter at 99',()=>{
 const f=setup();
 const tabs=Array.from({length:105},(_,index)=>({id:String(index),url:''}));
 f.consume(f.snapshot(40,{tabs}));
 const counter=f.get('tabs-button');
 assert.match(counter.innerHTML,/>99<\/span>/);
 assert.equal(counter.dataset.count,'105');
});
test('shortcut history adds Start and Forward only when appropriate and shows the compact domain',()=>{
 const f=setup();
 const shortcut={mode:'browse',webApp:true,atTabStart:true,url:'https://vatma.ru/feed/?saved=1'};
 f.consume(f.snapshot(40,shortcut));
 assert.equal(f.get('go-start').hidden,true);
 assert.equal(f.get('go-forward').hidden,true);
 f.consume(f.snapshot(41,{...shortcut,atTabStart:false,canGoBack:true}));
 assert.equal(f.get('go-start').hidden,false);
 assert.equal(f.get('go-forward').hidden,true);
 f.consume(f.snapshot(42,{...shortcut,canGoForward:true,controlsCollapsed:true}));
 assert.equal(f.get('go-start').hidden,false);
 assert.equal(f.get('go-forward').hidden,false);
 assert.equal(f.get('shortcut-domain').textContent,'vatma.ru');
 assert.equal(f.context.document.body.dataset.controlsCollapsed,'true');
});
