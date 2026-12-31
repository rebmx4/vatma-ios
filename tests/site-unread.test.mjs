import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';

const source = fs.readFileSync(new URL('../BrowserUI/assets/site-unread.js', import.meta.url), 'utf8');
const link = ({href, text = 'Сообщения', badge, nav = true, ariaLabel = null, busy = false, conversation = false, badgeClass = 'message-counter'}) => ({
  textContent: text,
  getAttribute: name => name === 'href' ? href : name === 'aria-label' ? ariaLabel : null,
  closest: selector => (selector.startsWith('header,') ? nav : selector.startsWith('[aria-busy') ? busy : selector.startsWith('[role="log"]') ? conversation : false) ? {} : null,
  querySelectorAll: () => badge === undefined ? [] : [{
    textContent: String(badge), className: badgeClass,
    getAttribute: () => null,
  }],
});
function detect(url, links) {
  const context = {location: new URL(url), URL, document: {querySelectorAll: () => links}};
  return vm.runInNewContext(source, context);
}

test('reads only a message navigation badge and never returns page content', () => {
  const value = detect('https://m.vk.com/feed', [
    link({href: '/notifications', text: 'Новости 91', badge: 91}),
    link({href: '/im', badge: 4}),
  ]);
  assert.deepEqual(JSON.parse(JSON.stringify(value)), {provider: 'vk', count: 4});
});

test('accepts the current VK vk.ru domain', () => {
  const value = detect('https://m.vk.ru/feed', [link({href: '/im', badge: 3})]);
  assert.equal(value.count, 3);
});

test('reads Avito message count but ignores an individual conversation', () => {
  const value = detect('https://www.avito.ru/', [
    link({href: '/profile/messenger?chat=secret', badge: 50}),
    link({href: '/profile/messenger', badge: 2}),
  ]);
  assert.equal(value.count, 2);
});

test('returns unknown for an unsupported host or absent message navigation', () => {
  assert.equal(detect('https://vk.com.evil.example/', [link({href: '/im', badge: 7})]), null);
  assert.equal(detect('https://m.vk.com/feed', [link({href: '/notifications', badge: 7})]), null);
});

test('only the root messaging link may supply a bare numeric count', () => {
  const url='https://m.vk.ru/';
  assert.equal(detect(url,[link({href:'/im',text:'3'})]).count,3);
  const nested=link({ariaLabel:'Сообщения 19',text:'19'});
  const closest=nested.closest;
  nested.closest=selector=>selector==='a[href]'?link({href:'/im?sel=123'}):closest(selector);
  assert.equal(detect(url,[nested]),null);
  const container=link({href:'/im',text:'23'});
  container.querySelector=()=>({});
  assert.equal(detect(url,[container]),null);
});

test('zero means the message navigation exists with no badge', () => {
  const value = detect('https://vk.com/', [link({href: '/im'})]);
  assert.equal(value.count, 0);
});

test('same-provider mobile and desktop navigation links work, foreign links and deep chats do not', () => {
  const value=detect('https://m.avito.ru/',[
    link({href:'https://www.avito.ru/profile/messenger',badge:3}),
    link({href:'https://www.avito.ru/profile/messenger/345',badge:70}),
    link({href:'https://www.avito.ru/profile/messenger?chatId=34',badge:45}),
    link({href:'https://avito.ru.other.test/profile/messenger',badge:80}),
    link({href:'http://avito.ru/profile/messenger',badge:90}),
  ]);
  assert.equal(value.count,3);
  assert.equal(detect('https://m.vk.ru/',[link({href:'https://vk.com/im?sel=4',badge:7})]),null);
  assert.equal(detect('http://vk.com/',[link({href:'/im',badge:6})]),null);
});

test('recognizes accessible navigation buttons, explicit zero and Avito marker counters',()=>{
  const button=link({href:null,ariaLabel:'Сообщения, 3 непрочитанных'});
  assert.equal(detect('https://m.avito.ru/',[button]).count,3);
  const avito=link({href:'/profile/messenger'});
  avito.querySelectorAll=()=>[{getAttribute:k=>k==='data-marker'?'messenger/unread':null,textContent:'4'}];
  assert.equal(detect('https://www.avito.ru/',[avito]).count,4);
  assert.equal(detect('https://m.vk.ru/',[link({href:'/mail?tab=all',badge:0})]).count,0);
  assert.equal(detect('https://m.vk.ru/',[link({href:'/mail',badge:'•'})]),null);
});

test('non-message controls and links never expose conversation content',()=>{
  const other=link({href:'/profile/messenger?dialog=abc',badge:6});
  Object.defineProperty(other,'textContent',{get(){throw new Error('conversation read');}});
  assert.equal(detect('https://m.avito.ru/',[other,link({href:null,ariaLabel:'Избранное, 42'})]),null);
  assert.equal(detect('https://m.vk.ru/',[link({href:'/im/123',badge:30})]),null);
});

test('the isolated observer signals only changes, coalesces bursts, and can be disconnected',()=>{
  let signal,callback,timeout,stopped=false,instances=0,count=3;
  const nav=link({href:'/im'});
  nav.querySelectorAll=()=>[{className:'badge',getAttribute:()=>null,textContent:String(count)}];
  const context=vm.createContext({location:new URL('https://m.vk.ru/'),URL,
    document:{querySelectorAll:()=>[nav]},webkit:{messageHandlers:{atmaUnread:{postMessage:m=>{signal=m;}}}},
    MutationObserver:class{constructor(handler){callback=handler;instances++;}observe(){}disconnect(){stopped=true;}},
    setTimeout:fn=>{timeout=fn;return 1;},clearTimeout:()=>{timeout=null;}});
  vm.runInContext(source,context);
  vm.runInContext(source,context);
  assert.equal(instances,1);
  const notify=()=>callback([{type:'characterData',target:{nodeType:1,closest:()=>nav}}]);
  notify();timeout();assert.equal(signal,undefined);
  count=4;notify();const first=timeout;count=5;notify();assert.equal(timeout,first);
  timeout();assert.equal(signal,'changed');
  context.__atmaStopUnread();assert.ok(stopped);assert.equal(timeout,null);
});

test('a pending, dot-only or unrecognized navigation badge cannot clear a stored count', () => {
  const url = 'https://vk.com/';
  const clear = link({href: '/im'});
  for (const incomplete of [
    link({href: '/im', busy: true}),
    link({href: '/im', ariaLabel: 'Messages', badge: '', badgeClass: 'notification-dot'}),
    link({href: '/im', ariaLabel: 'Messages', badge: '...', badgeClass: 'badge'}),
    link({href: '/im', ariaLabel: 'Messages', text: 'Messages •'}),
  ]) {
    assert.equal(detect(url, [incomplete]), null);
    assert.equal(detect(url, [clear, incomplete]), null);
  }
  assert.equal(detect(url, [clear]).count, 0);
});

test('ignores root messenger links and buttons embedded in the conversation', () => {
  const url = 'https://www.avito.ru/profile/messenger';
  const ordinaryLink = link({href: '/profile/messenger', badge: 90, nav: false});
  const chatLink = link({href: '/profile/messenger', badge: 80, conversation: true});
  const chatButton = link({href: null, ariaLabel: 'Messages 42', conversation: true});
  for (const chatControl of [ordinaryLink, chatLink, chatButton]) {
    Object.defineProperty(chatControl, 'textContent', {get() { throw new Error('conversation read'); }});
  }
  assert.equal(detect(url, [ordinaryLink, chatLink, chatButton]), null);
  assert.equal(detect(url, [ordinaryLink, chatLink, chatButton, link({href: '/profile/messenger', badge: 2})]).count, 2);
});

test('reads structural mobile messenger entries and their numeric counters', () => {
  const markerControl = link({href:null, text:'', badge:12});
  markerControl.getAttribute = key => key === 'data-marker' ? 'bottom-menu/messenger' : null;
  const vkControl = link({href:null,text:'',badge:0});
  vkControl.getAttribute = key => key === 'data-testid' ? 'tabbar/messages' : null;
  assert.equal(detect('https://m.avito.ru/', [markerControl]).count, 12);
  assert.equal(detect('https://m.vk.ru/feed', [vkControl]).count, 0);
  assert.equal(detect('https://m.avito.ru/', [link({href:null,ariaLabel:'Messages (7 unread)'})]).count, 7);
});

test('message navigation does not interpret listing prices, chat previews or hidden badges', () => {
  const navControl = link({href:'/profile/messenger',ariaLabel:'Messages'});
  navControl.querySelectorAll = () => [
    {className:'conversation-counter',getAttribute:()=>null,get textContent(){throw new Error('read chat');}},
    {className:'message-counter',hidden:true,getAttribute:()=>null,get textContent(){throw new Error('read hidden badge');}},
    {className:'badge listing-price',getAttribute:()=>null,get textContent(){throw new Error('read listing');}}
  ];
  assert.equal(detect('https://m.avito.ru/',[navControl]).count,0);
  assert.equal(detect('https://m.avito.ru/',[link({href:null,ariaLabel:'Messages for listing 42'})]),null);
  assert.equal(detect('https://m.avito.ru/',[link({href:null,ariaLabel:'Message preview 42'})]),null);
});

function genericControl({href = null, label = null, data = null, nav = true, conversation = false, hidden = false, busy = false, control = true} = {}) {
  return {
    getAttribute: name => name === 'href' ? href : name === 'aria-label' ? label : name === 'data-unread-messages' ? data : null,
    matches: () => control,
    closest: selector => selector.startsWith('header,') ? (nav ? {} : null) :
      selector.startsWith('[role="log"]') ? (conversation ? {} : null) :
      selector.startsWith('[hidden]') ? (hidden || busy ? {} : null) : null,
    get textContent() { throw new Error('page text must not be read'); },
    querySelectorAll() { throw new Error('messages or child nodes must not be inspected'); },
  };
}

test('generic sites recognize explicit unread labels in ATMA languages', () => {
  for (const label of ['3 непрочитанных сообщения', 'Сообщения, 3 непрочитанных', 'Messages (3 unread)',
    '3 mensajes no leídos', '3 ungelesene Nachrichten', '3 messages non lus',
    '3 mensagens não lidas', '3 messaggi non letti', '3条未读消息', '읽지 않은 메시지 3개', '未読メッセージ3件']) {
    const value = detect('https://social.example/home', [genericControl({label})]);
    assert.equal(value?.provider, 'site:social.example', label);
    assert.equal(value?.count, 3, label);
  }
});

test('generic sites accept explicit zero and numeric data on navigation buttons or message root links', () => {
  const url = 'https://social.example/home';
  assert.deepEqual(JSON.parse(JSON.stringify(detect(url,[genericControl({data:'0'})]))),{provider:'site:social.example',count:0});
  assert.equal(detect(url,[genericControl({href:'/messages', data:'7'})]).count,7);
  assert.equal(detect(url,[genericControl({href:'/messages', label:'Messages (4 unread)'})]).count,4);
});

test('generic sites exclude ambiguous counters, conversation links and untrusted navigation', () => {
  const url = 'https://social.example/home';
  for (const control of [
    genericControl({label:'Messages 9'}), genericControl({label:'9 unread'}),
    genericControl({label:'Notifications 8 unread'}), genericControl({label:'Messages (3 unread) from Alice'}),
    genericControl({label:'Messages 3 unread, 8 total'}), genericControl({data:'9+'}),
    genericControl({data:'9',control:false}), genericControl({data:'9',nav:false}),
    genericControl({data:'9',conversation:true}), genericControl({data:'9',hidden:true}), genericControl({data:'9',busy:true}),
    genericControl({data:'9',href:'/messages/123'}), genericControl({data:'9',href:'/messages?threadId=123'}),
    genericControl({data:'9',href:'/notifications'}), genericControl({data:'9',href:'https://foreign.example/messages'}),
    genericControl({data:'9',href:'http://social.example/messages'}),
  ]) assert.equal(detect(url,[control]),null);
  for (const badURL of ['http://social.example/', 'https://social.example:8443/', 'https://vk.com.evil.example/',
    'https://avito.ru.evil.example/', 'https://social.example/messages/123','https://social.example/inbox',
    'https://social.example/thread/123','https://social.example/messages?threadId=123']) {
    assert.equal(detect(badURL,[genericControl({data:'9'})]),null,badURL);
  }
});

test('generic navigation polling does not install a mutation observer', () => {
  let instances = 0;
  const context = vm.createContext({location:new URL('https://social.example/'),URL,
    document:{querySelectorAll:()=>[genericControl({label:'5 unread messages'})]},
    webkit:{messageHandlers:{atmaUnread:{postMessage(){throw new Error('unexpected signal');}}}},
    MutationObserver:class{constructor(){instances++;}}});
  assert.equal(vm.runInContext(source,context).count,5);
  assert.equal(instances,0);
});