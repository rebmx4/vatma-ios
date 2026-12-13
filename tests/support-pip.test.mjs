import test from 'node:test';
import assert from 'node:assert/strict';
import { LANGUAGE_NAMES, translate } from '../BrowserUI/assets/i18n.js';
import { renderLegalInfo } from '../BrowserUI/assets/legal-ui.js';

function render({kind='support',language='ru',diagnostics=async()=>true,canTestPiP=()=>true}={}){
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
        return nodes.find(n=>n.tag==='input'&&n.checked);
      },
    };
    nodes.push(node);
    return node;
  }
  globalThis.document={createElement};
  try{renderLegalInfo(createElement('div'),{kind,language,t:text=>translate(text,language),diagnostics,canTestPiP});}
  finally{if(previous)globalThis.document=previous;else delete globalThis.document;}
  return {
    test:nodes.find(n=>n.id==='support-pip-test'),
    journal:nodes.find(n=>n.tag==='details'&&!n.id),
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
  assert.ok(restricted.journal);
  const {test:details,options}=render();
  assert.equal(details.tag,'details');
  assert.ok(!details.open);
  assert.deepEqual(options.map(option=>option.value),['webkit','player','blocker','background']);
  assert.deepEqual(options.map(option=>option.checked),[true,false,false,false]);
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
    const {test:details,open}=render({language,diagnostics:async()=>{throw new Error();}});
    await open.click();
    const texts=node=>[node.textContent,...node.children.flatMap(texts)].filter(Boolean);
    const labels=texts(details);
    assert.equal(labels.length,9);
    assert.equal(new Set(labels).size,9);
    if(language!=='ru')assert.ok(labels.every(text=>!/[а-яё]/i.test(text)));
  });
}
