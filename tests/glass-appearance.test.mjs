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

test('only the current website can switch off the CSS island after native layout', async t => {
  const body={dataset:{surface:'site',theme:'dark'}};
  const nodes={'site-island':{getBoundingClientRect:()=>({x:12,y:12,width:416,height:113})},
    overlay:{hidden:true},address:{}};
  const frames=[],listeners={},requests=[];
  const document={body,getElementById:id=>nodes[id],activeElement:body};
  class Observer { observe(){} }
  const globals={document,innerWidth:440,innerHeight:140,
    window:{addEventListener:(name,fn)=>{listeners[name]=fn;}},
    MutationObserver:Observer,ResizeObserver:Observer,
    matchMedia:()=>({matches:false,addEventListener(){}}),
    getComputedStyle:()=>({borderTopLeftRadius:'33px'}),
    requestAnimationFrame:fn=>frames.push(fn)};
  for(const [name,value] of Object.entries(globals)){
    const saved=Object.getOwnPropertyDescriptor(globalThis,name);
    t.after(()=>saved?Object.defineProperty(globalThis,name,saved):delete globalThis[name]);
    Object.defineProperty(globalThis,name,{value,configurable:true});
  }
  observeSiteIsland((action,geometry)=>new Promise(resolve=>requests.push({action,geometry,resolve})));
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
