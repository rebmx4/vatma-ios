import test from 'node:test';
import assert from 'node:assert/strict';
import { LANGUAGE_NAMES, translate } from '../BrowserUI/assets/i18n.js';
import { renderLegalInfo } from '../BrowserUI/assets/legal-ui.js';

function render({kind='support',language='ru',diagnostics=async()=>true,canTestPiP=()=>true,pipGuard}={}){
  const previous=globalThis.document;
  const nodes=[];
  function createElement(tag){
    const node={
      tag,style:{},dataset:{},children:[],isConnected:true,
      setAttribute(key,value){this[key]=value;},
      append(...children){this.children.push(...children);},
      addEventListener(name,listener){this[name]=listener;},
      querySelector(selector){
        assert.equal(selector,'input:checked');
        return nodes.find(n=>n.name==='pip-test-mode'&&n.checked);
      },
    };
    nodes.push(node);
    return node;
  }
  globalThis.document={createElement};
  try{renderLegalInfo(createElement('div'),{kind,language,t:text=>translate(text,language),diagnostics,canTestPiP,pipGuard});}
  finally{if(previous)globalThis.document=previous;else delete globalThis.document;}
  return {
    test:nodes.find(n=>n.id==='support-pip-test'),
    journal:nodes.find(n=>n.tag==='details'&&!n.id),
    guard:nodes.find(n=>n.id==='pip-fullscreen-guard'),
    guardError:nodes.find(n=>n.id==='pip-guard-error'),
    options:nodes.filter(n=>n.name==='pip-test-mode'),
    open:nodes.find(n=>n.id==='pip-test-open'),
    error:nodes.find(n=>n.role==='alert'),
  };
}

test('the PiP test is an optional, collapsed part of native non-private support',()=>{
  assert.equal(render({kind:'privacy'}).test,undefined);
  assert.equal(render({diagnostics:null}).test,undefined);
  const restricted=render({canTestPiP:()=>false});
  assert.equal(restricted.test,undefined);
  assert.equal(restricted.guard,undefined);
  assert.ok(restricted.journal);
  const {test:details,options}=render();
  assert.equal(details.tag,'details');
  assert.ok(!details.open);
  assert.deepEqual(options.map(option=>option.value),['webkit','player','blocker','background']);
  assert.deepEqual(options.map(option=>option.checked),[true,false,false,false]);
});

test('the fullscreen switch defaults on, follows confirmation, and never alters the four control modes',async()=>{
  const pipGuard={},calls=[];
  const {guard,open,options}=render({pipGuard,diagnostics:async(...args)=>{
    calls.push(args);return {enabled:false};
  }});
  assert.equal(guard.role,'switch');
  assert.equal(guard.checked,true);
  guard.checked=false;
  await guard.change();
  assert.equal(pipGuard.enabled,false);
  assert.equal(render({pipGuard}).guard.checked,false);
  guard.checked=true;
  await guard.change();
  assert.equal(guard.checked,false,'the confirmed value wins');
  assert.equal(options[0].checked,true);
  await open.click();
  assert.deepEqual(calls,[
    ['support/pip-guard',{enabled:false}],['support/pip-guard',{enabled:true}],
    ['support/pip-test',{mode:'webkit'}],
  ]);
});

test('a pending fullscreen save survives reopening, ignores duplicate taps and rechecks access',async()=>{
  let count=0,finish,allowed=true;
  const config={pipGuard:{enabled:false},canTestPiP:()=>allowed,diagnostics:()=>{
    count++;return new Promise(resolve=>{finish=resolve;});
  }};
  const first=render(config);
  first.guard.checked=true;
  const saving=first.guard.change();
  assert.equal(first.guard.disabled,true);
  const reopened=render(config);
  assert.equal(reopened.guard.checked,true);
  assert.equal(reopened.guard.disabled,true);
  await reopened.guard.change();
  assert.equal(count,1);
  finish({enabled:true});
  await saving;
  assert.equal(reopened.guard.checked,true);
  assert.equal(reopened.guard.disabled,false);
  allowed=false;
  reopened.guard.checked=false;
  await reopened.guard.change();
  assert.equal(count,1);
  assert.equal(reopened.guard.checked,true);
});

test('a malformed reply restores the saved value and permits another attempt',async()=>{
  let reply={enabled:'true'};
  const {guard,guardError}=render({pipGuard:{enabled:false},diagnostics:async()=>reply});
  guard.checked=true;
  await guard.change();
  assert.equal(guardError.hidden,false);
  assert.equal(guard.checked,false);
  assert.equal(guard.disabled,false);
  reply={enabled:true};
  guard.checked=true;
  await guard.change();
  assert.equal(guard.checked,true);
  assert.equal(guardError.hidden,true);
});

test('each option sends only its mode and checks access again before opening',async()=>{
  const calls=[];
  let allowed=true;
  const {open,options}=render({canTestPiP:()=>allowed,diagnostics:async(...args)=>calls.push(args)});
  for(const current of options){
    for(const option of options)option.checked=option===current;
    await open.click();
  }
  allowed=false;
  await open.click();
  assert.deepEqual(calls,['webkit','player','blocker','background'].map(mode=>['support/pip-test',{mode}]));
});

test('an outstanding test blocks double taps and failure permits retry without exposing native errors',async()=>{
  let attempts=0,rejectRequest;
  const {open,error}=render({diagnostics:()=>{
    if(++attempts===1)return new Promise((_,reject)=>{rejectRequest=reject;});
    return true;
  }});
  const pending=open.click();
  assert.equal(open.disabled,true);
  await open.click();
  assert.equal(attempts,1);
  rejectRequest(new Error('native message'));
  await pending;
  assert.equal(open.disabled,false);
  assert.equal(error.hidden,false);
  assert.doesNotMatch(error.textContent,/native message/);
  await open.click();
  assert.equal(attempts,2);
  assert.equal(error.hidden,true);
});

for(const language of Object.keys(LANGUAGE_NAMES)){
  test(`PiP controls and failure message are localized in ${language}`,async()=>{
    const {test:details,open,guard,guardError}=render({language,diagnostics:async()=>{throw new Error();}});
    guard.checked=false;
    await guard.change();
    assert.equal(guard.checked,true);
    assert.equal(guardError.hidden,false);
    await open.click();
    const texts=node=>[node.textContent,...node.children.flatMap(texts)].filter(Boolean);
    const labels=texts(details);
    assert.equal(labels.length,13);
    assert.equal(new Set(labels).size,13);
    if(language!=='ru')assert.ok(labels.every(text=>!/[а-яё]/i.test(text)));
  });
}
