import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { runInNewContext } from 'node:vm';
import { THEMES, normalizeAppearance, parseAppearance, resolveTheme } from '../BrowserUI/appearance.js';
import { LANGUAGE_NAMES, translate } from '../BrowserUI/assets/i18n.js';
import { observeSiteIsland } from '../BrowserUI/site-island.js';

test('the settings popover leaves the wallpaper, shortcuts and toolbar sharp', () => {
  const css=readFileSync(new URL('../BrowserUI/glass-panels.css',import.meta.url),'utf8');
  const scrim=css.match(/#overlay\[data-panel=settings\] \.scrim\s*\{([^}]+)\}/)?.[1] || '';
  assert.match(scrim,/background:\s*transparent/);
  assert.match(scrim,/-webkit-backdrop-filter:\s*none/);
  assert.match(scrim,/\sbackdrop-filter:\s*none/);
  assert.doesNotMatch(scrim,/pointer-events:\s*none/);
  assert.match(css,/body:has\(\.overlay:not\([^)]*\[data-panel=settings\][^)]*\)\) [^{]+\{\s*filter: blur/);
  assert.match(css,/#overlay:not\([^)]*\) #sheet,[^{]*\{[^}]*backdrop-filter: var\(--glass-filter\)/);
});

test('all three styles and automatic appearance round-trip without resetting preferences', () => {
  const saved = { showDock:false, icon:'a1-08', accent:'#9876de', textSize:130 };
  assert.deepEqual(Object.keys(THEMES), ['auto','light','dark','glass']);
  for (const theme of Object.keys(THEMES)) {
    assert.deepEqual(parseAppearance(JSON.stringify({theme,...saved})), {theme,...saved});
  }
  for (const invalid of ['constructor','__proto__',null,[],['glass']]) {
    assert.equal(normalizeAppearance({theme:invalid}).theme, 'auto');
  }
  for(const dark of [true,false]){
    assert.equal(resolveTheme('auto',dark), dark?'dark':'light');
    assert.equal(resolveTheme('glass',dark), 'dark');
    assert.equal(resolveTheme('light',dark), 'light');
    assert.equal(resolveTheme('dark',dark), 'dark');
  }
});

test('all theme labels have accessible localized descriptions in every interface language', () => {
  for(const lang of Object.keys(LANGUAGE_NAMES)){
    const descriptions=Object.values(THEMES).map(([,label])=>translate(label,lang));
    assert.equal(new Set(descriptions).size,4);
    if(lang!=='ru')assert.ok(descriptions.every(text=>text&&!/[а-яё]/i.test(text)),lang);
  }
});

function islandFixture(t) {
  const body={dataset:{surface:'site',theme:'dark'}};
  const nodes={'site-island':{getBoundingClientRect:()=>body.dataset.webApp==='true'
    ?{x:12,y:16,width:416,height:44}:{x:12,y:12,width:416,height:113}},
    'shortcut-domain':{hasAttribute:()=>false,getBoundingClientRect:()=>({x:170,y:97,width:100,height:32})},
    overlay:{hidden:true},address:{}};
  const frames=[],listeners={},requests=[];
  const document={body,getElementById:id=>nodes[id],activeElement:body};
  const opaque={matches:false,addEventListener:(_,fn)=>{listeners.opaque=fn;}};
  class Observer {
    constructor(callback){this.callback=callback;}
    observe(node,options){
      if(options?.attributeFilter)for(const name of options.attributeFilter)listeners[name]=this.callback;
      else node.onResize=this.callback;
    }
  }
  const globals={document,innerWidth:440,innerHeight:140,
    window:{addEventListener:(name,fn)=>{listeners[name]=fn;}},
    MutationObserver:Observer,ResizeObserver:Observer,
    matchMedia:()=>opaque,
    getComputedStyle:node=>({borderTopLeftRadius:node===nodes['shortcut-domain']?'16px':body.dataset.webApp==='true'?'0px':'33px'}),
    requestAnimationFrame:fn=>frames.push(fn)};
  for(const [name,value] of Object.entries(globals)){
    const saved=Object.getOwnPropertyDescriptor(globalThis,name);
    t.after(()=>saved?Object.defineProperty(globalThis,name,saved):delete globalThis[name]);
    Object.defineProperty(globalThis,name,{value,configurable:true});
  }
  observeSiteIsland((action,geometry)=>new Promise(resolve=>requests.push({action,geometry,resolve})));
  return {body,nodes,frames,listeners,requests,document,opaque};
}

test('only the current website can switch off the CSS island after native layout', async t => {
  const {body,nodes,frames,listeners,requests,document}=islandFixture(t);
  frames.shift()();
  assert.equal(requests[0].action,'appearance/island');
  assert.equal(requests[0].geometry.radius,33);
  requests[0].resolve('deferred');
  await Promise.resolve();
  frames.shift()();
  document.activeElement=nodes.address;
  listeners.focusin();
  frames.shift()();
  assert.deepEqual(requests[2].geometry,{visible:false});
  requests[1].resolve(true);
  await Promise.resolve();
  assert.equal(body.dataset.nativeIsland,undefined);
  document.activeElement=body;
  listeners.focusout();
  frames.shift()();
  requests[3].resolve(true);
  await Promise.resolve();
  assert.equal(body.dataset.nativeIsland,'true');
  nodes.overlay.hidden=false;
  listeners.resize();
  frames.shift()();
  assert.equal(body.dataset.nativeIsland,undefined);
  assert.deepEqual(requests[4].geometry,{visible:false});
});

test('a regular site ignores a stale collapse signal when leaving a shortcut', async t => {
  const {body,frames,listeners,requests}=islandFixture(t);
  body.dataset.webApp='true';
  body.dataset.controlsCollapsed='true';
  frames.shift()();
  assert.equal(requests[0].geometry.collapsed,true);
  body.dataset.webApp='false';
  listeners['data-web-app']();
  frames.shift()();
  assert.deepEqual(requests[1].geometry,{visible:true,webApp:false,collapsed:false,opaque:false,
    x:12,y:12,width:416,height:113,viewportWidth:440,viewportHeight:140,radius:33});
  requests[1].resolve(true);
  requests[0].resolve(false);
  await Promise.resolve();
  assert.equal(body.dataset.nativeIsland,'true');
  body.dataset.controlsCollapsed='false';
  listeners['data-controls-collapsed']();
  frames.shift()();
  assert.equal(requests.length,2);
});

test('a shortcut pill ignores press animation and stale geometry replies', async t => {
  const {body,nodes,frames,listeners,requests}=islandFixture(t);
  body.dataset.webApp='true';
  frames.shift()();
  requests[0].resolve(false);
  await Promise.resolve();
  body.dataset.controlsCollapsed='true';
  listeners['data-controls-collapsed']();
  frames.shift()();
  assert.equal(body.dataset.nativeIsland,undefined);
  assert.deepEqual(requests[1].geometry,{visible:true,webApp:true,collapsed:true,opaque:false,
    x:170,y:97,width:100,height:32,viewportWidth:440,viewportHeight:140,radius:16});
  nodes['shortcut-domain'].hasAttribute=()=>true;
  nodes['shortcut-domain'].getBoundingClientRect=()=>({x:150,y:97,width:140,height:32});
  nodes['shortcut-domain'].onResize();
  frames.shift()();
  assert.equal(requests.length,2,'press feedback does not change the underlying glass');
  nodes['shortcut-domain'].hasAttribute=()=>false;
  listeners['data-press-active']();
  frames.shift()();
  assert.equal(requests[2].geometry.width,140);
  requests[2].resolve(false);
  requests[1].resolve(true);
  await Promise.resolve();
  assert.equal(body.dataset.nativeIsland,undefined);
  body.dataset.controlsCollapsed='false';
  listeners['data-controls-collapsed']();
  frames.shift()();
  assert.deepEqual(requests[3].geometry,requests[0].geometry);
});

test('shortcut hit testing only changes at motion boundaries and never replaces the CSS face', async t => {
  const {body,nodes,frames,listeners,requests,opaque}=islandFixture(t);
  body.dataset.webApp='true';
  frames.shift()();
  assert.deepEqual(requests[0].geometry,{visible:true,webApp:true,collapsed:false,opaque:false,
    x:12,y:16,width:416,height:44,viewportWidth:440,viewportHeight:140,radius:0});
  requests[0].resolve(false);
  await Promise.resolve();
  body.dataset.toolbarMoving='true';
  listeners['data-toolbar-moving']();
  frames.shift()();
  assert.deepEqual(requests[1].geometry,{...requests[0].geometry,moving:true});
  for(let frame=0;frame<30;frame++)nodes['shortcut-domain'].onResize();
  assert.equal(frames.length,0);
  body.dataset.toolbarMoving='false';
  body.dataset.controlsCollapsed='true';
  listeners['data-controls-collapsed']();
  frames.shift()();
  assert.equal(requests[2].geometry.height,32);
  requests[2].resolve(true);
  await Promise.resolve();
  assert.equal(body.dataset.nativeIsland,undefined);
  opaque.matches=true;
  listeners.opaque();
  frames.shift()();
  assert.deepEqual(requests[3].geometry,{...requests[2].geometry,opaque:true});
  assert.equal(body.dataset.nativeIsland,undefined);
});

test('direct toolbar updates follow the finger, reject stale polls and reset on ordinary tabs', () => {
  const source=readFileSync(new URL('../BrowserUI/app.js',import.meta.url),'utf8');
  const begin=source.indexOf('let toolbarRevision='),end=source.indexOf('function scheduleMessageBadgePoll()',begin);
  const css=new Map(),data={};
  const controls={'browser-bar':{style:{setProperty:(key,value)=>css.set(key,value)}},
    'address-form':{},'browser-nav':{},'shortcut-domain':{setAttribute(){}},address:{}};
  const context={$:id=>controls[id],state:{mode:'browse',webApp:true},document:{body:{dataset:data}}};
  runInNewContext(source.slice(begin,end),context);
  const update=context.applyToolbarProgress,position=()=>Number(css.get('--toolbar-progress'));
  update(0,1,true);
  assert.equal(controls['address-form'].inert,false);
  update(.65,4);
  assert.equal(position(),.65);
  assert.equal(data.toolbarMoving,'true');
  assert.equal(controls['address-form'].inert,true);
  assert.equal(controls['shortcut-domain'].inert,true);
  update(0,3);
  assert.equal(position(),.65);
  update(.33,5);
  assert.equal(position(),.33);
  update(1,6);
  assert.equal(data.controlsCollapsed,'true');
  assert.equal(controls['shortcut-domain'].inert,false);
  context.state.webApp=false;
  update(1,7,true);
  assert.equal(position(),0);
  assert.equal(data.controlsCollapsed,'false');
  context.state.webApp=true;
  update(1,6);
  assert.equal(position(),0);
  context.document.activeElement=controls.address;
  update(.5,8);
  assert.equal(position(),0);
});

test('deferred geometry retries are bounded but the next layout can recover', async t => {
  const {frames,listeners,requests}=islandFixture(t);
  for(let i=0;i<4;i++){
    frames.shift()();
    requests[i].resolve('deferred');
    await Promise.resolve();
  }
  assert.equal(frames.length,0);
  listeners.resize();
  frames.shift()();
  assert.equal(requests.length,5);
  assert.deepEqual(requests[4].geometry,requests[0].geometry);
});
