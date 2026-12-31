import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';
import {createInitialDesktop} from '../BrowserUI/desktop-defaults.js';

function browser(){
 const source=fs.readFileSync(new URL('../BrowserUI/app.js',import.meta.url),'utf8');
 const begin=source.indexOf('function updateTabSurface()'),end=source.indexOf('async function newBrowserTab()',begin);
 assert.ok(begin>0&&end>begin);
 const controls=new Map(),rootStyle=new Map();
 const element=id=>{if(!controls.has(id))controls.set(id,{dataset:{},value:'',style:{setProperty(){}},setAttribute(){}});return controls.get(id);};
 const context={vaultKey:null,messageCounts:{},messageContext:0,messageReadings:{},state:undefined,profiles:[],panel:null,pendingPanelRequest:null,busy:false,desktopTabId:null,desktopSurfaceKey:'desktop',
  document:{body:{dataset:{}},documentElement:{style:{setProperty:(name,value)=>rootStyle.set(name,value)}},activeElement:null},
  sessionStorage:{setItem(){},removeItem(){}},location:{origin:'https://ui.invalid'},$:element,
  icon:name=>name,renderPanel(){},renderApps(){},renderTabs(){},updateQuickAdd(){}};
 vm.createContext(context);
 vm.runInContext(source.slice(source.indexOf('function workspaceTabs('),source.indexOf('\nconst reducedMotion',source.indexOf('function workspaceTabs('))),context);
 vm.runInContext(source.slice(begin,end)+';this.consume=consume;this.chooseDesktopSurface=chooseDesktopSurface;',context);
 return Object.assign(context,{rootStyle});
}
function payload(id,tabs=[{id,url:''}]){return{profileId:'actual-device',mode:'home',activeTabId:id,tabs,width:440,height:950,footerHeight:166};}

function desktopDefaults(){
 const source=fs.readFileSync(new URL('../BrowserUI/app.js',import.meta.url),'utf8');
 const begin=source.indexOf('const SYSTEM_APPS=');
 const end=source.indexOf('let apps;',begin);
 assert.ok(begin>0&&end>begin);
 const context={isFolder:entry=>entry?.type==='folder'};
 vm.createContext(context);
 vm.runInContext(source.slice(begin,end)+';this.system=SYSTEM_APPS;this.migrate=withoutRetiredDefaults;',context);
 return context;
}

test('a new desktop includes the Incognito shortcut and requested websites',()=>{
 const {system}=desktopDefaults();
 assert.deepEqual(createInitialDesktop('RU').map(entry=>entry.id).concat(Array.from(system,entry=>entry.id)),
  ['vk','dzen','vtb','tbank','rutube','avito','youtube','mail','atma-incognito','atma-settings','atma-cookies','atma-private-desktop']);
 assert.deepEqual(JSON.parse(JSON.stringify(Array.from(system)[0])),
  {id:'atma-incognito',type:'system',action:'incognito',name:'Инкогнито',color:'#fff'});
});

test('desktop migration removes obsolete stock icons but preserves edited shortcuts',()=>{
 const {migrate}=desktopDefaults();
 const entries=[
  {id:'ozon',name:'Ozon',url:'https://www.ozon.ru/'},
  {id:'wb',name:'Мой магазин',url:'https://www.wildberries.ru/'},
  {id:'atma-files',type:'system'},
  {id:'atma-incognito',type:'system',action:'incognito',name:'Инкогнито'},
  {id:'folder',type:'folder',children:[
   {id:'wiki',name:'Википедия',url:'https://ru.wikipedia.org/'},
   {id:'saved-site',name:'Мой сайт',url:'https://example.test/'},
  ]},
 ];
 const migrated=JSON.parse(JSON.stringify(migrate(entries)));
 assert.deepEqual(migrated,[entries[1],entries[3],{...entries[4],children:[entries[4].children[1]]}]);
});

test('a fresh launch shows the saved website desktop, not an empty new-tab surface',()=>{
 const page=browser();page.consume(payload('initial'));
 assert.equal(page.document.body.dataset.surface,'home');
});
test('the native bottom safe area updates independently of the footer height',()=>{
 const page=browser(),state=payload('initial');
 page.consume({...state,safeAreaBottom:34});
 assert.equal(page.rootStyle.get('--native-safe-area-bottom'),'34px');
 page.consume({...state,safeAreaBottom:0});
 assert.equal(page.rootStyle.get('--native-safe-area-bottom'),'0px');
});
test('new blank tabs stay blank after the initial desktop is chosen',()=>{
 const page=browser();page.consume(payload('initial'));page.consume(payload('new'));
 assert.equal(page.document.body.dataset.surface,'blank');
 page.chooseDesktopSurface('new');page.consume(payload('new'));
 assert.equal(page.document.body.dataset.surface,'home');
});

test('a loaded first page keeps both history arrows disabled',()=>{
 const page=browser();page.consume({...payload('first'),mode:'browse',url:'https://example.test/a',canGoBack:false,canGoForward:false});
 assert.equal(page.$('go-back').disabled,true);assert.equal(page.$('go-forward').disabled,true);
});
test('forward appears only when available while tab start stays visible',()=>{
 const page=browser();const state={...payload('active'),mode:'browse',url:'https://example.test/b'};
 page.consume({...state,canGoBack:true,canGoForward:false});
 assert.equal(page.$('go-back').disabled,false);
 assert.equal(page.$('go-start').hidden,false);
 assert.equal(page.$('go-forward').hidden,true);
 assert.equal(page.$('go-forward').disabled,true);
 page.consume({...state,url:'https://example.test/a',canGoBack:false,canGoForward:true});
 assert.equal(page.$('go-back').disabled,true);
 assert.equal(page.$('go-start').hidden,false);
 assert.equal(page.$('go-forward').hidden,false);
 assert.equal(page.$('go-forward').disabled,false);
 page.consume({...state,canGoBack:true,canGoForward:false});
 assert.equal(page.$('go-start').hidden,false);
 assert.equal(page.$('go-forward').hidden,true);
 assert.equal(page.$('go-forward').disabled,true);
});
test('switching tabs and returning home cannot reuse another tabs history availability',()=>{
 const page=browser();page.consume({...payload('older'),mode:'browse',canGoBack:true,canGoForward:true});
 page.consume({...payload('fresh'),mode:'browse',canGoBack:false,canGoForward:false});
 assert.equal(page.$('go-back').disabled,true);assert.equal(page.$('go-forward').disabled,true);
 page.consume({...payload('older'),canGoBack:true,canGoForward:true});
 assert.equal(page.$('go-back').disabled,true);assert.equal(page.$('go-forward').disabled,true);
});

test('an incognito blank tab opens its own start surface rather than the saved desktop',()=>{
 const page=browser();page.consume({...payload('private'),privateBrowsing:true});
 assert.equal(page.document.body.dataset.surface,'incognito');
 assert.equal(page.document.body.dataset.privateBrowsing,'true');
});
test('private mode remains marked on a website and clears when switching to an ordinary tab',()=>{
 const page=browser();page.consume({...payload('regular'),privateBrowsing:false});
 page.consume({...payload('private'),mode:'browse',url:'https://example.test/',privateBrowsing:true});
 assert.equal(page.document.body.dataset.surface,'site');assert.equal(page.document.body.dataset.privateBrowsing,'true');
 page.consume({...payload('regular'),privateBrowsing:false});
 assert.equal(page.document.body.dataset.surface,'home');assert.equal(page.document.body.dataset.privateBrowsing,'false');
});
