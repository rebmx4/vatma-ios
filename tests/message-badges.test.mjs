import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {runInNewContext} from 'node:vm';
import {messageProvider, messagesEnabled, defaultMessageNotifications, migrateMessageNotifications, enabledMessageProviders, shortcutMessageCount, badgeLabel} from '../BrowserUI/assets/message-badges.js';

test('only supported HTTPS provider hosts qualify', () => {
  assert.equal(messageProvider('https://m.vk.ru/feed'), 'vk');
  assert.equal(messageProvider('https://vk.com/'), 'vk');
  assert.equal(messageProvider('https://www.avito.ru/'), 'avito');
  assert.equal(messageProvider('https://vk.com.evil.example/'), null);
  assert.equal(messageProvider('http://vk.ru/'), null);
});

test('built-in social shortcuts are on by default and user can turn them off', () => {
  assert.equal(messagesEnabled({id: 'vk', url: 'https://vk.com/'}), true);
  assert.equal(messagesEnabled({id: 'vk', url: 'https://vk.com/', messageNotifications: false}), false);
  assert.equal(messagesEnabled({id: 'custom', url: 'https://m.vk.ru/', messageNotifications: true}), true);
  assert.equal(messagesEnabled({id: 'custom', url: 'https://m.vk.ru/'}), true);
  assert.equal(messagesEnabled({id: 'custom', url: 'https://www.avito.ru/', messageNotifications: false}), false);
  assert.equal(shortcutMessageCount({id:'custom', url:'https://dzen.ru/'},'public',{vk:2}),0);
});

test('legacy automatic false migrates on public desktop including dock and folders', () => {
  const old = {id:'custom-old',custom:true,url:'https://m.vk.ru/',messageNotifications:false};
  const folder = {id:'folder',children:[old]};
  assert.equal(defaultMessageNotifications([folder],'https://vk.com/mail'), true);
  const dock = { ...old, id:'old-dock', dockSlot:0 };
  migrateMessageNotifications([folder,dock]);
  assert.deepEqual(enabledMessageProviders([folder,dock]), ['vk']);
  assert.equal(old.messageNotificationsChoice,false);
  assert.equal(dock.messageNotifications,true);
  migrateMessageNotifications([folder,dock]);
  assert.equal(dock.messageNotifications,true);
});

test('migration preserves deliberate and uncertain provider opt-outs', () => {
  const old = {id:'custom-old',custom:true,url:'https://m.vk.ru/',messageNotifications:false};
  const explicit = {...old,id:'explicit',messageNotificationsChoice:true};
  migrateMessageNotifications([old,explicit]);
  assert.equal(old.messageNotifications,false);
  assert.equal(old.messageNotificationsChoice,true);
  assert.equal(defaultMessageNotifications([old],'https://vk.com/mail'), false);
  const dismissed = {...old,messageNotificationsChoice:undefined};
  migrateMessageNotifications([dismissed],['vk']);
  assert.equal(dismissed.messageNotifications,false);
  assert.equal(dismissed.messageNotificationsChoice,true);
  const unsupported = {custom:true,url:'http://example.com/',messageNotifications:false};
  migrateMessageNotifications([unsupported]);
  assert.equal(unsupported.messageNotificationsChoice,undefined);
});


test('a private pin never controls the default for another ordinary shortcut', () => {
  const privatePin = {custom:true,url:'https://vk.com/',messageNotifications:false,messageNotificationsChoice:true,messageNotificationsPrivate:true};
  const ordinary = {id:'vk',url:'https://vk.com/'};
  assert.equal(defaultMessageNotifications([privatePin,ordinary],'https://m.vk.ru/'),true);
  assert.equal(messagesEnabled(privatePin),false);
  assert.equal(shortcutMessageCount(privatePin,'public',{vk:4}),0);
});

test('folder and ATMA totals count each provider once and private shortcuts stay hidden', () => {
  const folder = {id: 'social', children: [
    {id: 'vk', url: 'https://vk.com/'},
    {id: 'vk-other', url: 'https://m.vk.ru/', messageNotifications: true},
    {id: 'avito', url: 'https://avito.ru/'},
  ]};
  const counts = {vk: 2, avito: 4};
  assert.deepEqual(enabledMessageProviders([folder]), ['avito', 'vk']);
  assert.equal(shortcutMessageCount(folder, 'public', counts), 6);
  assert.equal(shortcutMessageCount({id: 'atma-home'}, 'public', counts), 6);
  assert.equal(shortcutMessageCount(folder, 'private', counts), 0);
  assert.equal(badgeLabel(125), '99+');
});

function badgeUI(){
  const source=readFileSync(new URL('../BrowserUI/app.js',import.meta.url),'utf8');
  const lines=['vk','avito'].map(messageSite=>({dataset:{messageSite}}));
  const ui={
    state:{capabilities:{messageBadges:true}},panel:'notifications',messageContext:0,messageReadings:{},
    messagePollBusy:false,messagePollAgain:false,enabledMessageProviders,
    apps:[{url:'https://vk.com'},{url:'https://avito.ru'}],
    prefs:{shortcuts:true,appIcon:false,alerts:false},getMessagePreferences:()=>ui.prefs,
    document:{querySelectorAll:()=>lines},localization:{t:(text,p)=>text.replace('{count}',p?.count)},
    paintMessageCounts:values=>{ui.visible={...values};},api:async()=>ui.response,
  };
  runInNewContext(source.slice(source.indexOf('function requestedMessageProviders()'),source.indexOf('async function newBrowserTab()')),ui);
  return {ui,lines};
}

test('an unreadable site retains its last known number and is distinct from a confirmed zero',async()=>{
  const {ui,lines}=badgeUI();
  ui.response={counts:{vk:0,avito:3},statuses:{vk:'ready',avito:'unknown'}};
  await ui.pollMessageBadges();
  assert.equal(lines[0].textContent,'Непрочитанных — 0');
  assert.match(lines[1].textContent,/не показывает.*Последнее значение — 3/);
  ui.response={counts:{vk:3},statuses:{vk:'ready',avito:'closed'}};
  await ui.pollMessageBadges();
  assert.deepEqual(ui.visible,{vk:3});
  assert.match(lines[1].textContent,/обычной вкладке ATMA/);
  ui.prefs.shortcuts=false;
  ui.prefs.appIcon=true;
  await ui.pollMessageBadges();
  assert.deepEqual(ui.visible,{});
  assert.equal(lines[0].textContent,'Непрочитанных — 3');
});

test('a private transition invalidates an in-flight reply and prevents further reads',async()=>{
  const {ui}=badgeUI();
  let finish,calls=0;
  ui.api=()=>{calls++;return new Promise(resolve=>{finish=resolve;});};
  const request=ui.pollMessageBadges();
  ui.messageContext++;
  finish({counts:{vk:7},statuses:{vk:'ready'}});
  await request;
  assert.equal(ui.visible,undefined);
  ui.state.privateDesktop=true;
  await ui.pollMessageBadges();
  ui.state.privateDesktop=false;
  ui.state.privateBrowsing=true;
  await ui.pollMessageBadges();
  assert.equal(calls,1);
});

test('a generic counter requires an eligible pin and a live ordinary tab with the exact secure host', () => {
  const pin={id:'other',url:'https://mail.example.org/'};
  const mirror={...pin,id:'copy',url:'https://mail.example.org/home'};
  const folder={children:[pin, mirror]};
  const valid={url:'https://mail.example.org/dashboard'};
  const unrelated={url:'https://shop.example.org/'};
  assert.equal(messageProvider('https://mail.example.org:444/'),null);
  assert.equal(messageProvider('https://127.0.0.1/'),null);
  assert.equal(messageProvider('https://mail.example.org.evil.example/'),'site:mail.example.org.evil.example');
  assert.deepEqual(enabledMessageProviders([folder],[unrelated,{...valid,privateBrowsing:true},{...valid,privateDesktop:true}]),[]);
  assert.deepEqual(enabledMessageProviders([folder],[valid,valid,unrelated]),['site:mail.example.org']);
  assert.equal(shortcutMessageCount(folder,'public',{'site:mail.example.org':5}),5);
  assert.equal(shortcutMessageCount(pin,'public',{'site:shop.example.org':5}),0);
  assert.equal(shortcutMessageCount(pin,'private',{'site:mail.example.org':5}),0);
  assert.deepEqual(enabledMessageProviders([{...pin,messageNotifications:false}],[valid]),[]);
  assert.deepEqual(enabledMessageProviders([{...pin,messageNotificationsPrivate:true}],[valid]),[]);
});

test('supplemental counters disappear on close or unconfirmed readings',async()=>{
  const {ui}=badgeUI();
  const url='https://mail.example.org/';
  ui.apps=[{url}];ui.state.tabs=[{id:'t',url}];ui.state.activeTabId='t';
  ui.response={counts:{'site:mail.example.org':8},statuses:{'site:mail.example.org':'ready'}};
  await ui.pollMessageBadges();
  assert.deepEqual(ui.visible,{'site:mail.example.org':8});
  ui.state.tabs=[];
  await ui.pollMessageBadges();
  assert.deepEqual(ui.visible,{});
});
