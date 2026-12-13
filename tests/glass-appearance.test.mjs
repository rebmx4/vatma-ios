import test from 'node:test';
import assert from 'node:assert/strict';
import { THEMES, normalizeAppearance, parseAppearance, resolveTheme } from '../BrowserUI/appearance.js';
import { LANGUAGE_NAMES, translate } from '../BrowserUI/assets/i18n.js';
import { observeSiteIsland } from '../BrowserUI/site-island.js';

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
    'shortcut-domain':{hasAttribute:()=>false,getBoundingClientRect:()=>({x:170,y:91,width:100,height:38})},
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
    getComputedStyle:node=>({borderTopLeftRadius:node===nodes['shortcut-domain']?'19px':body.dataset.webApp==='true'?'0px':'33px'}),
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
    x:170,y:91,width:100,height:38,viewportWidth:440,viewportHeight:140,radius:19});
  nodes['shortcut-domain'].hasAttribute=()=>true;
  nodes['shortcut-domain'].getBoundingClientRect=()=>({x:150,y:91,width:140,height:38});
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

test('a shortcut sends one row for hit testing and a compact pill on scroll', async t => {
  const {body,frames,listeners,requests,opaque}=islandFixture(t);
  body.dataset.webApp='true';
  frames.shift()();
  assert.deepEqual(requests[0].geometry,{visible:true,webApp:true,collapsed:false,opaque:false,
    x:12,y:16,width:416,height:44,viewportWidth:440,viewportHeight:140,radius:0});
  requests[0].resolve(false);
  await Promise.resolve();
  body.dataset.controlsCollapsed='true';
  listeners['data-controls-collapsed']();
  frames.shift()();
  assert.equal(requests[1].geometry.height,38);
  requests[1].resolve(true);
  await Promise.resolve();
  assert.equal(body.dataset.nativeIsland,'true');
  opaque.matches=true;
  listeners.opaque();
  frames.shift()();
  assert.deepEqual(requests[2].geometry,{...requests[1].geometry,opaque:true});
  assert.equal(body.dataset.nativeIsland,undefined);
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
