import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';
import {normalizeAddressInput,isInvalidAddressInput,installAddressPaste} from '../BrowserUI/address-input.js';

const url='https://www.youtube.com/live/Example_123?si=demo_Ab7-Example';
const broken='https://\nwww.youtube.com/live/Example_123?\nsi=demo_Ab7-Example';

test('line-wrapped explicit addresses preserve path and query parameters',()=>{
  assert.equal(normalizeAddressInput(broken),url);
  assert.equal(normalizeAddressInput(broken.replaceAll('\n',' ')),url);
  assert.equal(normalizeAddressInput('https://example.com/path? a=one%20two&b=C%2B%2B#section'),'https://example.com/path?a=one%20two&b=C%2B%2B#section');
  const nested='https://example.com/path?next=https://nested.example/? q=2& b=3#fragment? query=1';
  assert.equal(normalizeAddressInput(nested),nested);
  assert.equal(normalizeAddressInput(url),url);
  assert.equal(isInvalidAddressInput(url),false);
});

test('normal query text is preserved and malformed explicit addresses are rejected',()=>{
  const query='find this link: https:// www.example.com/? q=2';
  assert.equal(normalizeAddressInput(query),query);
  assert.equal(isInvalidAddressInput(query),true);
  assert.equal(isInvalidAddressInput('normal search words'),false);
  for(const value of ['https://ex ample.com/','https://exa\nmple.com/','https://\nuser:pass@example.com','ftp://\nexample.com','javascript:alert(1)','https://']){
    assert.equal(isInvalidAddressInput(normalizeAddressInput(value)),true,value);
  }
  assert.equal(normalizeAddressInput('https://foo.example/one two?k=three four'),'https://foo.example/one two?k=three four');
});

test('paste normalizes before the text input can remove line breaks, without changing normal search text',()=>{
  let handler,invalid=0,inserted;
  const input={selectionStart:0,selectionEnd:0,addEventListener(name,fn){handler=fn;},setRangeText(value){inserted=value;},dispatchEvent(){}};
  installAddressPaste(input,()=>invalid++);
  const paste=raw=>{let prevented=false;handler({clipboardData:{getData:()=>raw},preventDefault(){prevented=true;}});return prevented;};
  assert.equal(paste(broken),true);
  assert.equal(inserted,url);
  assert.equal(paste('look at https:// example.com'),false);
  assert.equal(paste('https://ex\nample.com'),true);
  assert.equal(invalid,1);
  assert.notEqual(inserted,url,'even an invalid paste must replace the old address');
});

test('navigation submits the repaired address and reports failures beside either address input',async()=>{
  const source=fs.readFileSync(new URL('../BrowserUI/app.js',import.meta.url),'utf8');
  const start=source.indexOf('function setAddressError('),end=source.indexOf('async function launchShortcut(',start);
  const status={hidden:true};
  const input={id:'address',dataset:{},setAttribute(){},removeAttribute(){},blur(){}};
  const actions=[];
  let reject=false;
  const context=vm.createContext({normalizeAddressInput,isInvalidAddressInput,state:{mode:'home'},localization:{t:key=>key},setEditing(){},closeDesktopSearch(){},$:id=>id==='address-error'?status:input,action:async(name,payload)=>{actions.push([name,payload]);if(reject)throw Error('private raw details');return {mode:'browse'};}});
  vm.runInContext(source.slice(start,end),context);
  assert.equal(await context.launch(broken,'public',{},input),true);
  assert.equal(actions[0][1].url,url);
  assert.equal(await context.launch('https://bad domain','private',{},input),false);
  assert.equal(actions.length,1);
  assert.equal(status.textContent,'Введите корректный адрес сайта.');
  input.dataset.invalidPastedAddress='true';
  assert.equal(await context.launch(url,'public',{},input),false);
  assert.equal(actions.length,1,'native input may strip line breaks from a rejected paste');
  delete input.dataset.invalidPastedAddress;
  reject=true;
  assert.equal(await context.launch(url,'private',{},input),false);
  assert.equal(actions[1][1].privateDesktop,true);
  assert.equal(status.textContent,'Не удалось открыть страницу. Попробуйте ещё раз.');
  assert.equal(status.hidden,false);
});

test('touch submission consumes its retargeted click without consuming a fresh gesture or keyboard click',()=>{
  const source=fs.readFileSync(new URL('../BrowserUI/app.js',import.meta.url),'utf8');
  const start=source.indexOf('function holdSubmitLayout('),end=source.indexOf("holdSubmitLayout($('address')",start);
  const handlers=new Map(),captures=new Map();
  const input={};let submits=0;
  const button={form:{requestSubmit(){submits++;}},addEventListener:(type,fn)=>handlers.set(type,fn)};
  const document={activeElement:input,body:{classList:{add(){},remove(){}}},addEventListener:(type,fn)=>captures.set(type,fn),removeEventListener:type=>captures.delete(type)};
  const context=vm.createContext({document,clearTimeout(){},setTimeout(){return 1;},input,button});
  vm.runInContext(source.slice(start,end)+"\nholdSubmitLayout(input,button,'hold');",context);
  const event=(detail=1)=>({detail,pointerType:'touch',cancelable:true,preventDefault(){this.prevented=true;},stopImmediatePropagation(){this.stopped=true;}});
  const submit=()=>{const down=event();handlers.get('pointerdown')(down);assert(down.prevented);};
  submit();assert.equal(submits,1);
  const touch=event();handlers.get('touchstart')(touch);assert(touch.prevented);
  const keyboard=event(0);captures.get('click')(keyboard);assert.equal(keyboard.prevented,undefined);
  const retargeted=event();captures.get('click')(retargeted);assert(retargeted.prevented&&retargeted.stopped);
  assert.equal(captures.has('click'),false);
  submit();assert.equal(submits,2);
  captures.get('pointerdown')();assert.equal(captures.has('click'),false);
});
