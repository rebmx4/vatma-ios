import {APPEARANCE_KEY,ACCENT_CHOICES,accentColors,ICON_CHOICES,WALLPAPERS,wallpaperForTheme,normalizeAppearance,parseAppearance,resolveTheme,appIconArtwork,THEMES} from './appearance.js';
import {observeSiteIsland} from './site-island.js';
import {createInitialDesktop,bundledShortcutArtwork,bundledSiteArtwork,hasTranslatedDesktopLabel} from './desktop-defaults.js';
import {duplicateShortcut} from './workspace-model.js';
import { isFolder, flattenApps, findEntry, dropEntry, removeEntry, arrangeEntries, arrangeDock, shiftEntriesToOppositeEdge, collapseSingletonFolders, freezeSlots, placeEntry, placeDockEntry, desktopPageCount, MAX_DESKTOP_PAGES, FOLDER_PAGE_SIZE, MAX_FOLDER_SHORTCUTS } from './workspace-model.js';
import { createVault, openVault, sealVault, pinVaultSecret, randomVaultSecret, createVaultWithSecret, openVaultWithSecret } from './vault.js';
import {renderTabsOverview} from './tabs-view.js';
import {renderBrowserHistory} from './history-view.js';
import {observeDesktopViewport} from './desktop-viewport.js';
import {selectAddressOnFirstTap} from './address-selection.js';
import {addressSuggestions, installAddressSuggestions} from './address-suggestions.js';
import {normalizeAddressInput,isInvalidAddressInput,installAddressPaste} from './address-input.js';
import {previewCookieRequest} from './assets/cookie-rpc.js';
import {previewMediaRequest} from './assets/media-rpc.js';
import {renderMediaPlayer} from './assets/media-ui.js';
import {renderTransfers} from './assets/downloads-ui.js';
import {decodeArtwork,observeLocalArtwork,resumeArtworkLoads,retryArtwork,watchLocalArtwork} from './assets/artwork-recovery.js';
import {renderCookieBrowser} from './assets/cookies-ui.js';
import {createLocalization,LANGUAGE_NAMES} from './assets/i18n.js';
import {renderLegalInfo} from './assets/legal-ui.js';
import {createWebsiteIconLoader} from './assets/site-icons.js';
import {SHORTCUT_ICON_CHOICES,normalizeShortcutIconStyle,shortcutIconArtwork} from './assets/shortcut-artwork.js';
import {createShortcutPhotoEditor,shortcutPhotoSource} from './assets/shortcut-photo.js';
import {messageProvider,messagesEnabled,defaultMessageNotifications,enabledMessageProviders,legacyMessageProviders,shortcutMessageCount,badgeLabel} from './assets/message-badges.js';
import {installPressFeedback} from './press-feedback.js';
const localization=createLocalization();
document.body.dataset.runtime=window.webkit?.messageHandlers?.atma?'ios':'preview';
const usesTranslatedShortcutLabel=app=>app.type==='system'||hasTranslatedDesktopLabel(app);
const appLabel=app=>usesTranslatedShortcutLabel(app)?localization.t(app.name):app.name;
const query = new URLSearchParams(location.search);
const context = query.get('context');
const token = query.get('token');
const $ = id => document.getElementById(id);
const escape = text => String(text).replace(/[&<>"']/g, char => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[char]);
const interfaceLanguageOptions='<option value="auto">Язык устройства</option>'+Object.entries(LANGUAGE_NAMES)
  .map(([code,name])=>`<option value="${code}" data-no-translate>${escape(name)}</option>`).join('');
function bindInterfaceLanguage(select) {
  select.value=localization.preference;
  select.addEventListener('change',()=>{
    localization.set(select.value);
    renderApps();
    updateAppearanceControls();
    syncPageTranslationLanguage();
  });
}
const paths = {
  copy:'<rect x="8" y="8" width="12" height="13" rx="2"/><path d="M15 8V5a2 2 0 0 0-2-2H5a2 2 0 0 0-2 2v9a2 2 0 0 0 2 2h3"/>',
  search: '<circle cx="10.7" cy="10.7" r="6.7"/><path d="m16 16 4.8 4.8"/>',
  translate: '<path d="M2 6h11M7.5 3v3m3.5 0c-1 5-4 8-9 10m2-7c1 3 3 5 6 6m3 6 4.5-10L22 21m-7.5-3h6"/>',
  left: '<path d="m14.5 5-7 7 7 7"/>', right: '<path d="m9.5 5 7 7-7 7"/>',
  'tab-start': '<path d="M4 5v14M20 12H8m5-5-5 5 5 5"/>',
  up: '<path d="m7 14 5-5 5 5"/>', down: '<path d="m7 10 5 5 5-5"/>',
  home: '<path d="M2.1 9.76 11 3.11a1.7 1.7 0 0 1 2 0l8.9 6.65" stroke-width="2.05"/><g fill="currentColor" stroke="none"><rect x="5.7" y="10.15" width="5.23" height="4.8" rx="1.42"/><rect x="13.07" y="10.15" width="5.23" height="4.8" rx="1.42"/><rect x="5.7" y="16.7" width="5.23" height="4.8" rx="1.42"/><rect x="13.07" y="16.7" width="5.23" height="4.8" rx="1.42"/></g>',
  history:'<circle cx="12" cy="12" r="8"/><path d="M12 7v5l3 2"/>',
  arrow: '<path d="M5 12h14m-6-6 6 6-6 6"/>',
  plus: '<path d="M12 5v14M5 12h14"/>',
  minus: '<circle cx="12" cy="12" r="12" fill="#e3e7e9" stroke="none"/><path d="M6 12h12"/>',
  close: '<path d="m6 6 12 12M6 18 18 6"/>',
  edit: '<path d="m14 5 5 5M4 20l1.4-5.4L16 4a2.8 2.8 0 0 1 4 4L9.4 18.6 4 20Z"/>',
  phone: '<rect x="6.5" y="2" width="11" height="20" rx="2.5"/><path d="M10 5h4m-3 14h2"/>',
  move: '<path d="M12 3v18M3 12h18M9 6l3-3 3 3m-6 12 3 3 3-3M6 9l-3 3 3 3m12-6 3 3-3 3"/>',
  computer: '<rect x="3" y="3" width="18" height="13" rx="2"/><path d="M8 21h8m-4-5v5"/>',
  tablet: '<rect x="4" y="2" width="16" height="20" rx="2"/><path d="M11 19h2"/>',
  check: '<path d="m5 12 4.5 4.5L19 7"/>',
  share: '<path d="M12 15V2m-4 4 4-4 4 4M8 9H6a2 2 0 0 0-2 2v8a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2v-8a2 2 0 0 0-2-2h-2"/>',
  download: '<path d="M12 3v12m-4-4 4 4 4-4M4 16v3a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2v-3"/>',
  folder: '<path d="M3 7a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2Z"/>',
  trash: '<path d="M4 7h16M9 7V4h6v3M6.5 7l1 13h9l1-13M10 10v7m4-7v7"/>',
  eye: '<path d="M2 12s3.5-6 10-6 10 6 10 6-3.5 6-10 6-10-6-10-6Z"/><circle cx="12" cy="12" r="2.4"/>',
  'eye-off': '<path d="m3 3 18 18M9 6.4c1-.3 2-.4 3-.4 6.5 0 10 6 10 6a15 15 0 0 1-3 3.3m-3 2.1a10 10 0 0 1-4 .6c-6.5 0-10-6-10-6a15 15 0 0 1 4-4.1"/>',
  refresh: '<path d="M20 7v5h-5m5-1a8 8 0 1 0-2.3 7"/>',
  dots: '<circle cx="5" cy="12" r="1.2"/><circle cx="12" cy="12" r="1.2"/><circle cx="19" cy="12" r="1.2"/>',
  image: '<rect x="3" y="3" width="18" height="18" rx="3"/><circle cx="8" cy="8" r="1.5"/><path d="m3 17 6-6 4 4 3-3 5 5"/>',
  'file-document': '<path d="M14 3H6a1 1 0 0 0-1 1v16a1 1 0 0 0 1 1h12a1 1 0 0 0 1-1V8Z"/><path d="M14 3v5h5M8.5 12.5h7m-7 4h5"/>',
  'file-audio': '<path d="M9 18V6l11-3v12M9 10l11-3"/><ellipse cx="6" cy="18.5" rx="3" ry="2.5"/><ellipse cx="17" cy="15.5" rx="3" ry="2.5"/>',
  'file-archive': '<rect x="4" y="4" width="16" height="16" rx="3"/><path d="M12 4v3h2m-2 3h2m-2 3h2"/><path d="M11 16h4v2h-4Z"/>',
  globe: '<circle cx="12" cy="12" r="9"/><path d="M3 12h18M12 3c-5 5-5 13 0 18m0-18c5 5 5 13 0 18"/>',
  info: '<circle cx="12" cy="12" r="9"/><path d="M12 11v6m0-10v.4"/>',
  bell: '<path d="M18 9a6 6 0 0 0-12 0c0 5-2 6-2 7h16c0-1-2-2-2-7ZM10 20a2 2 0 0 0 4 0"/>',
  play: '<rect x="2" y="4" width="20" height="16" rx="3"/><path d="m10 9 5 3-5 3Z" fill="currentColor"/>',
  incognito: '<path d="M2 10h20M5.5 10l2.1-6h8.8l2.1 6"/><circle cx="7.4" cy="16.4" r="3.4"/><circle cx="16.6" cy="16.4" r="3.4"/><path d="M10.8 16h2.4"/>',
  lock: '<rect x="5" y="10" width="14" height="11" rx="3"/><path d="M8 10V7a4 4 0 0 1 8 0v3m-4 5v2"/>',
};
const icon = name => `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${paths[name] || paths.phone}</svg>`;
$('lock-private').innerHTML=icon('lock');
$('go-start').innerHTML=icon('tab-start');
$('show-original').innerHTML=icon('translate');
$('shortcut-domain').insertAdjacentHTML('afterbegin',icon('search'));
$('incognito-mark').innerHTML=icon('incognito');
$('go-home').innerHTML=`<span class="home-glyph">${icon('home')}</span>`;
for (const [id, name] of Object.entries({ 'edit-apps': 'edit', 'search-symbol': 'search', 'address-go': 'arrow', 'go-back': 'left', 'go-forward': 'right', 'refresh': 'refresh', 'tabs-button': 'plus', 'new-tab-button': 'plus', 'settings': 'dots', 'sheet-close': 'close' })) $(id).innerHTML = icon(name);

const SYSTEM_APPS=[{id:'atma-incognito',type:'system',action:'incognito',name:'Инкогнито',color:'#fff'},{id:'atma-settings',type:'system',action:'settings',name:'Настройки',color:'#c4c7ce'},{id:'atma-cookies',type:'system',action:'cookies',name:'Куки',color:'#fff'},{id:'atma-private-desktop',type:'system',action:'private-desktop',name:'Приватный стол',color:'#183747'}];
const PRIVATE_INCOGNITO_APP={...SYSTEM_APPS.find(app=>app.action==='incognito'),id:'atma-private-incognito'};
const RETIRED_DEFAULTS=new Map([
  ['ozonbank',['Ozon Банк','https://finance.ozon.ru/']],
  ['ozon',['Ozon','https://www.ozon.ru/']],
  ['wb',['Wildberries','https://www.wildberries.ru/']],
  ['wiki',['Википедия','https://ru.wikipedia.org/']],
]);
const RETIRED_SYSTEM_IDS=new Set(['atma-files','atma-home']);
function withoutRetiredDefaults(entries){
  return entries.flatMap(entry=>{
    if(RETIRED_SYSTEM_IDS.has(entry.id)&&entry.type==='system')return [];
    const original=RETIRED_DEFAULTS.get(entry.id);
    if(original&&entry.name===original[0]&&entry.url===original[1]&&!entry.iconStyle)return [];
    if(!isFolder(entry))return [entry];
    const children=withoutRetiredDefaults(entry.children||[]);
    return children.length?[{...entry,children}]:[];
  });
}
let apps;
try { apps = JSON.parse(localStorage.getItem('atma-preview-apps')); } catch {}
const desktopLayoutKey='atma-preview-desktop-layout';
const usesLegacyDesktopRows=Array.isArray(apps)&&localStorage.getItem(desktopLayoutKey)!=='five-rows';
if(!Array.isArray(apps)){
  const previewLocale=document.body.dataset.runtime==='preview'?navigator.language:undefined;
  apps=createInitialDesktop(query.get('desktopRegion'),previewLocale);
  try{localStorage.setItem(desktopLayoutKey,'five-rows');}catch{}
}
apps=collapseSingletonFolders(withoutRetiredDefaults(apps));
for(const system of SYSTEM_APPS)if(!flattenApps(apps).some(app=>app.id===system.id)){
  apps=freezeSlots(freezeSlots(apps,4),6);apps.push({...system});
}
try{localStorage.setItem('atma-preview-apps',JSON.stringify(apps));}catch{}
let state, profiles = [], panel = null, editing = false, busy = false;
let messageCounts={},messagePollBusy=false,messagePollTimer,messagePollAgain=false;
let messageReadings={},messageContext=0;
let stateActionVersion=0;
let shortcutLaunchVersion=0;
let appEditorVersion=0;
let pendingPanelRequest=null;
const DESKTOP_HOLD_MS = 1000;
const ICON_MENU_HOLD_MS = 350;
const ICON_EDIT_HOLD_MS = 750;
installPressFeedback({menuDelay:ICON_MENU_HOLD_MS,editDelay:ICON_EDIT_HOLD_MS});
let openFolderId = null, gesture = null, suppressClickUntil = 0;
let folderAnimation=null, editorFolder=null;
let desktopPage=0, publicPages=1;
let renderedDesktopViewport;
const ALIGNMENT_SNAPSHOT_KEY='atma-preview-alignment-origin';
let alignmentSnapshot;try{alignmentSnapshot=JSON.parse(localStorage.getItem(ALIGNMENT_SNAPSHOT_KEY));}catch{}
let privatePageStart=publicPages, privatePageCount=1, folderScope='public', editorScope='public';
let vaultRecord;try{vaultRecord=JSON.parse(localStorage.getItem('atma-preview-vault'))}catch{}
let vaultKey=null, vaultApps=[], vaultWrite=Promise.resolve(), privateSwipeUntil=0, privateTouchStart=0;
let pinDigits='',firstPin=null,pinBusy=false,pinEpoch=0,pendingVaultMove=null,pendingVaultAdd=false;
let pinSetup='choice',biometricStatus={available:false,kind:'none'},enableBiometryAfterPIN=false;
let filePreviewUrl=null;
let fileViewGeneration=0;
let disposeMediaPanel;
const desktopSurfaceKey=`atma-preview-desktop-tab:${context}`;
let desktopTabId=null;try{desktopTabId=sessionStorage.getItem(desktopSurfaceKey);}catch{}
const poolFor=scope=>scope==='private'?vaultApps:apps;
const currentScope=()=>$('apps').children[desktopPage]?.dataset.scope==='private'?'private':'public';
const hasPrivateWorkspace=()=>Boolean(vaultKey&&(state?.privateDesktop||document.body.dataset.runtime==='preview'));
function workspaceTabs(snapshot=state){
  const privateDesktop=Boolean(snapshot?.privateDesktop&&vaultKey);
  return (snapshot?.tabs||[]).filter(tab=>(tab.privateDesktop===true)===privateDesktop);
}
const reducedMotion = matchMedia('(prefers-reduced-motion: reduce)');
const wallpaperKey = 'atma-preview-wallpaper';
let wallpaper = localStorage.getItem(wallpaperKey);
if (wallpaper !== 'custom' && !WALLPAPERS.some(choice => choice.id === wallpaper)) wallpaper = 'auto';
let customWallpaperURL = '';
const savedSearchEngine=localStorage.getItem('atma-preview-search');
let searchEngine=savedSearchEngine||'google';

const brandLogoSource=document.querySelector('.wordmark img').getAttribute('src');
let appearance=parseAppearance(localStorage.getItem(APPEARANCE_KEY));
const systemColorScheme=matchMedia('(prefers-color-scheme: dark)');
if(window.webkit?.messageHandlers?.atma)observeSiteIsland(api);
let nativeThemeSent,changingIcon=false;
const dockVisibility=$('desktop-dock-visibility');
function syncDockVisibility() {
  const dock=$('desktop-dock'), muted=editing&&!appearance.showDock;
  dock.hidden=!editing&&!appearance.showDock;
  dock.toggleAttribute('data-muted',muted);
  $('desktop-dock-grid').inert=muted;
  dockVisibility.hidden=!editing;
  dockVisibility.innerHTML=`<span>${icon(appearance.showDock?'eye':'eye-off')}</span>`;
  dockVisibility.setAttribute('aria-label',localization.t(appearance.showDock?'Скрыть нижнюю панель':'Показать нижнюю панель'));
  dockVisibility.setAttribute('aria-pressed',String(appearance.showDock));
}
dockVisibility.addEventListener('click',()=>changeAppearance({showDock:!appearance.showDock}));
function applyAppearance() {
  const resolved=resolveTheme(appearance.theme,systemColorScheme.matches);
  const {base,ink,onBase}=accentColors(appearance.accent,resolved);
  document.body.style.setProperty('--app-accent',base);
  document.body.style.setProperty('--app-accent-text',ink);
  document.body.style.setProperty('--app-on-accent',onBase);
  document.body.dataset.theme=resolved;document.documentElement.style.colorScheme=resolved;
  document.body.dataset.glass=String(appearance.theme==='glass');
  document.documentElement.style.setProperty('--text-scale',String(appearance.textSize/100));
  syncDockVisibility();
  applyWallpaper();
  if (panel === 'wallpaper') renderWallpapers();
  renderToolbarMessageBadge();
  const nativeKey=[appearance.theme,base,ink].join('/');
  if(window.webkit?.messageHandlers?.atma&&nativeThemeSent!==nativeKey){
    nativeThemeSent=nativeKey;
    api('appearance',{theme:appearance.theme,accent:base,accentText:ink}).catch(error=>{
      if(nativeThemeSent===nativeKey){nativeThemeSent=undefined;reportError(error.message);}
    });
  }
}
async function changeAppearance(patch) {
  let next=normalizeAppearance({...appearance,...patch});
  if(window.webkit?.messageHandlers?.atma&&patch.icon){
    if(changingIcon)return;changingIcon=true;for(const button of document.querySelectorAll('[data-icon-choice]'))button.disabled=true;
    try{await api('app-icon',{icon:next.icon});}catch(error){reportError(error.message);if(panel==='app-icon')renderAppIconPicker();return;}finally{changingIcon=false;for(const button of document.querySelectorAll('[data-icon-choice]'))button.disabled=false;}
  }
  const previous=appearance;next=normalizeAppearance({...appearance,...patch});
  try{localStorage.setItem(APPEARANCE_KEY,JSON.stringify(next));}catch{reportError('Не удалось сохранить оформление');return;}
  appearance=next;applyAppearance();
  if(previous.icon!==next.icon){renderApps();if(panel==='folder')renderFolder();}
  updateAppearanceControls();if(panel==='app-icon')renderAppIconPicker();
}
function updateAppearanceControls() {
  const modes=Object.keys(THEMES),control=$('theme-control');
  if(control){
    for(const choice of document.querySelectorAll('[data-accent-choice]')){
      choice.setAttribute('aria-pressed',String(choice.dataset.accentChoice===appearance.accent));
    }
    $('custom-accent').value=accentColors(appearance.accent,document.body.dataset.theme).base;
    control.style.setProperty('--theme-index',String(modes.indexOf(appearance.theme)));
    for(const mode of modes)$(`theme-${mode}`).checked=appearance.theme===mode;
    $('theme-description').textContent=appearance.theme==='auto'?`Автоматическая · сейчас ${resolveTheme('auto',systemColorScheme.matches)==='dark'?'тёмная':'светлая'}`:THEMES[appearance.theme][1];
    $('text-size').value=appearance.textSize;$('text-size-value').textContent=`${appearance.textSize}%`;
    document.querySelector('.appearance-current-icon').innerHTML=appIconArtwork(appearance.icon,brandLogoSource);
  }
}
systemColorScheme.addEventListener('change',()=>{if(appearance.theme==='auto'){applyAppearance();updateAppearanceControls();}});
function appearanceBack(label,target) {
  const button=document.createElement('button');button.className='appearance-back';button.id=target==='appearance'?'back-appearance':'back-settings';
  button.innerHTML=`${icon('left')}<span>${label}</span>`;button.addEventListener('click',()=>setPanel(target));return button;
}
function renderAppearance() {
  const root=$('sheet-content');root.replaceChildren(appearanceBack('Настройки','settings'));
  const heading=document.createElement('h2');heading.className='appearance-title';heading.textContent='Тема интерфейса';root.append(heading);
  const wallpaperCard=document.createElement('div');wallpaperCard.className='setting-card';
  const wallpaperButton=settingButton('Обои','image',()=>setPanel('wallpaper'));wallpaperButton.id='appearance-wallpaper';wallpaperCard.append(wallpaperButton);root.append(wallpaperCard);
  const theme=document.createElement('section');theme.className='appearance-section';
  theme.innerHTML=`<h2 class="appearance-title">Тема</h2><div class="theme-control" id="theme-control"><span class="theme-thumb" aria-hidden="true"></span>${Object.entries(THEMES).map(([value,[label,description]])=>`<label><input type="radio" name="atma-interface-theme" id="theme-${value}" value="${value}" aria-label="${description}"><span>${label}</span></label>`).join('')}</div><p class="theme-description" id="theme-description"></p>`;
  root.append(theme);for(const input of theme.querySelectorAll('input'))input.addEventListener('change',()=>changeAppearance({theme:input.value}));
  const colors=document.createElement('section');colors.className='appearance-section accent-settings';
  colors.innerHTML=`<h2 class="appearance-title">Цвет приложения</h2><div class="accent-grid"></div><div class="accent-options"><button type="button" data-accent-choice="auto">Авто</button><label>Свой цвет <input id="custom-accent" type="color"></label></div>`;
  for(const [label,hex] of ACCENT_CHOICES){
    const button=document.createElement('button');button.type='button';button.dataset.accentChoice=hex;
    button.setAttribute('aria-label',localization.t(label));button.title=localization.t(label);
    button.style.setProperty('--swatch',hex);button.innerHTML='<span></span>';
    colors.querySelector('.accent-grid').append(button);
  }
  colors.addEventListener('click',event=>{
    const choice=event.target.closest('[data-accent-choice]');
    if(choice)changeAppearance({accent:choice.dataset.accentChoice});
  });
  const custom=colors.querySelector('input');
  const selectCustom=()=>{if(custom.value!==appearance.accent)changeAppearance({accent:custom.value});};
  custom.addEventListener('input',selectCustom);
  custom.addEventListener('change',selectCustom);
  root.append(colors);
  const dockRow=document.createElement('label');
  dockRow.className='dock-appearance-switch';
  dockRow.innerHTML='<span>Нижняя панель</span><input type="checkbox" role="switch">';
  const toggle=dockRow.querySelector('input');
  toggle.checked=appearance.showDock;
  toggle.addEventListener('change',async()=>{
    await changeAppearance({showDock:toggle.checked});
    toggle.checked=appearance.showDock;
  });
  root.append(dockRow);
  const text=document.createElement('section');text.className='appearance-section';
  text.innerHTML='<div class="text-size-card"><label for="text-size" class="text-size-heading"><span>Размер текста</span><output id="text-size-value" for="text-size"></output></label><div class="text-size-slider"><span class="small-a" aria-hidden="true">А</span><input id="text-size" type="range" min="85" max="130" step="5" value="100" aria-label="Размер текста интерфейса"><span class="large-a" aria-hidden="true">А</span></div></div>';
  root.append(text);$('text-size').addEventListener('input',event=>changeAppearance({textSize:Number(event.target.value)}));
  const icons=document.createElement('div');icons.className='setting-card';
  const iconButton=settingButton('Иконка приложения','image',()=>setPanel('app-icon'));iconButton.id='appearance-icon';
  const preview=document.createElement('span');preview.className='appearance-current-icon';iconButton.insertBefore(preview,iconButton.lastElementChild);icons.append(iconButton);root.append(icons);
  updateAppearanceControls();
}
function renderAppIconPicker() {
  const root=$('sheet-content');root.replaceChildren(appearanceBack('Оформление','appearance'));
  const list=document.createElement('div');list.className='icon-option-list';
  for(const choice of ICON_CHOICES){
    const button=document.createElement('button');button.className='icon-option';button.dataset.iconChoice=choice.id;
    button.setAttribute('aria-pressed',String(appearance.icon===choice.id));button.setAttribute('aria-label',`Иконка ATMA: ${choice.label}`);
    button.innerHTML=`<span class="icon-option-art">${appIconArtwork(choice.id,brandLogoSource)}</span><span>${choice.label}</span>${appearance.icon===choice.id?`<span class="icon-option-tick">${icon('check')}</span>`:''}`;
    button.addEventListener('click',()=>changeAppearance({icon:choice.id}));list.append(button);
  }
  const done=document.createElement('button');done.className='primary-button';done.textContent='Готово';done.addEventListener('click',()=>setPanel(null));root.append(list,done);
}

function brand(app, useStoredIcon = false, fallbackOnly = false) {
  if(app.id==='atma-private-desktop')return '<span class="private-desktop-artwork" aria-hidden="true"><span class="private-desktop-keyhole"></span></span>';
  if(app.id==='atma-home')return appIconArtwork(appearance.icon,brandLogoSource);
  if(app.type==='system'&&app.action==='incognito')return `<span class="incognito-artwork" aria-hidden="true">
    <span class="incognito-glyph">
      <span class="incognito-crown"></span>
      <span class="incognito-brim"></span>
      <span class="incognito-bridge"></span>
      <span class="incognito-lens"></span>
      <span class="incognito-lens"></span>
    </span>
  </span>`;
  if(app.type!=='system'&&!fallbackOnly){
    const photo=app.iconStyle==='photo'&&shortcutPhotoSource(app.iconPhoto);
    if(photo)return `<img class="shortcut-photo-icon" src="${escape(photo)}" alt="" draggable="false">`;
    const customArtwork=shortcutIconArtwork(app.iconStyle);
    if(customArtwork)return customArtwork;
    const artwork=bundledShortcutArtwork(app);
    if(artwork){
      return `<img class="shortcut-brand-icon" src="${artwork}" alt="" draggable="false">`;
    }
    if(useStoredIcon&&/^data:image\/png;base64,/i.test(app.iconUrl||''))
      return `<img src="${escape(app.iconUrl)}" alt="" draggable="false" decoding="sync">`;
    const siteArtwork=bundledSiteArtwork(app.url);
    if(siteArtwork)return `<img class="shortcut-brand-icon" src="${siteArtwork}" alt="" draggable="false">`;
  }
  const content = {
    'atma-settings': `<g fill="#555c68">${Array.from({length:12},(_,i)=>`<rect x="28" y="8" width="6" height="11" rx="1.2" transform="rotate(${i*30} 31 31)"/>`).join('')}</g><circle cx="31" cy="31" r="19" fill="#555c68"/><circle cx="31" cy="31" r="15.2" fill="#d9dce2"/><circle cx="31" cy="31" r="11.4" fill="#626a77"/><circle cx="31" cy="31" r="6.7" fill="#c6cbd3"/><circle cx="31" cy="31" r="23.5" fill="none" stroke="#eceef1" stroke-width="1.6"/>`,
    'atma-files':'<path d="M8 20a4 4 0 0 1 4-4h12l5 5h21a4 4 0 0 1 4 4v23a4 4 0 0 1-4 4H12a4 4 0 0 1-4-4Z" fill="#79c3ff"/><rect x="8" y="24" width="46" height="28" rx="4" fill="#0787f8"/><path d="M12 24h38" stroke="#409fff" stroke-width="1.5"/>',
    'atma-cookies':'<circle cx="31" cy="31" r="23" fill="#c58c53"/><path d="M47 12a10 10 0 0 0 5 14 23 23 0 0 1-19 28A23 23 0 1 1 47 12Z" fill="#dba66c"/><g fill="#765039"><circle cx="20" cy="20" r="3"/><circle cx="35" cy="20" r="2.5"/><circle cx="26" cy="35" r="3"/><circle cx="40" cy="39" r="2.5"/><circle cx="17" cy="43" r="2"/></g>',
    vk: '<path fill="white" d="M10 20h7c1 10 5 14 7 14V20h7v8c3 0 8-4 9-8h7c-2 7-8 10-9 11 4 1 9 5 11 11h-8c-2-5-6-8-10-8v8h-4C16 42 10 35 10 20Z"/>',
    dzen: '<path fill="white" d="M31 10c1 16 6 21 21 22-15 1-20 6-21 22-1-16-6-21-21-22 15-1 20-6 21-22Z"/>',
    youtube: '<rect x="9" y="17" width="44" height="29" rx="9" fill="#ff0033"/><path d="m27 24 13 8-13 8Z" fill="white"/>',
    rutube: '<circle cx="46" cy="15" r="5" fill="#f64757"/><path fill="white" d="M15 18h18c12 0 13 18 3 21l10 12H35L25 38h-2v13h-8zm8 7v7h9c5 0 5-7 0-7z"/>',
    mail: '<text x="31" y="43" text-anchor="middle" fill="#ffce32" font-size="42" font-family="Arial" font-weight="600">@</text>',
    avito: '<circle cx="19" cy="20" r="9" fill="#00aaff"/><circle cx="42" cy="20" r="12" fill="#a169f7"/><circle cx="18" cy="43" r="7" fill="#ff4064"/><circle cx="41" cy="45" r="10" fill="#97cf25"/>',
    vtb: '<path fill="white" d="M13 18h36l-3 6H10zm-4 9h36l-3 6H6zm-4 9h36l-3 6H2z" transform="translate(5 -1)"/>',
    tbank: '<path fill="#263645" d="M13 13h36v22c0 10-10 15-18 19-8-4-18-9-18-19z"/><path fill="#ffdf00" d="M20 21h22v7h-7v16h-8V28h-7z"/>',
    ozonbank: '<path fill="white" d="M13 28 31 16l18 12v4H13zm4 8h5v11h-5zm12 0h5v11h-5zm12 0h5v11h-5zM12 49h38v5H12z"/>',
    ozon: '<text x="31" y="39" text-anchor="middle" fill="white" font-size="19" font-family="Arial" font-weight="800" letter-spacing="-1">OZON</text>',
    wb: '<text x="31" y="40" text-anchor="middle" fill="white" font-size="26" font-family="Arial" font-weight="650" letter-spacing="-2">WB</text>',
    wiki: '<text x="31" y="46" text-anchor="middle" fill="#111" font-size="46" font-family="Georgia">W</text>',
  }[fallbackOnly&&app.artworkId||app.id];
  const letter=`<text x="31" y="43" text-anchor="middle" fill="white" font-size="34" font-family="Arial">${escape(app.name.slice(0,1).toUpperCase())}</text>`;
  const color=fallbackOnly&&!content?'#465769':app.color;
  if(app.id==='atma-cookies')return `<svg class="desktop-artwork-mark" viewBox="0 0 62 62" aria-hidden="true">${content}</svg>`;
  return `<svg viewBox="0 0 62 62" aria-hidden="true"><rect width="62" height="62" rx="15" fill="${/^#(?:[0-9a-f]{3}|[0-9a-f]{6})$/i.test(color || '') ? color : '#337b96'}"/>${content||letter}</svg>`;
}

async function api(action, body) {
  if(window.webkit?.messageHandlers?.atma)return window.webkit.messageHandlers.atma.postMessage({action,body:body||{}});
  if(action==='vault/biometry/status')return {available:false,kind:'none'};
  if(action.startsWith('vault/biometry/'))throw new Error('Биометрия доступна только на iPhone или iPad');
  if(action==='site-resource'){
    const response=await fetch(body.url,{credentials:'omit',referrerPolicy:'no-referrer',signal:AbortSignal.timeout(8000)});
    if(!response.ok)throw new Error('Значок сайта недоступен');
    if(body.kind!=='image')return {url:response.url,text:await response.text()};
    const blob=await response.blob();if(blob.size>1048576)throw new Error('Значок слишком большой');
    const dataUrl=await new Promise((resolve,reject)=>{const reader=new FileReader();reader.onload=()=>resolve(reader.result);reader.onerror=reject;reader.readAsDataURL(blob);});
    return {url:response.url,dataUrl};
  }

  if(action==='cookies'||action==='cookies/delete')return previewCookieRequest(action,body);
  if(action==='site-data'||action==='site-data/delete')return {records:[],preview:true};
  if(action.startsWith('media/'))return previewMediaRequest(action,body);
  const response = await fetch(`/api/${action}${body ? '' : `?context=${encodeURIComponent(context)}`}`, {
    method: body ? 'POST' : 'GET', headers: { 'Content-Type': 'application/json', 'X-Atma-Token': token },
    body: body ? JSON.stringify({ ...body, context }) : undefined,
  });
  const result = await response.json();
  if (!response.ok) throw new Error(result.error || 'Не удалось выполнить действие');
  return result;
}
function reportError(message) {
  const status = $(panel ? 'sheet-error' : 'action-error');
  status.textContent = localization.t(message);
  status.hidden = !message;
}
async function action(name, data = {}, {report=true} = {}) {
  const version=++stateActionVersion;
  try { const result = await api(name, data); if(version===stateActionVersion)consume(result); return result; }
  catch (error) { if(report)reportError(error.message); throw error; }
}
const shortcutIcons=createWebsiteIconLoader((kind,url)=>api('site-resource',{kind,url}));
observeLocalArtwork(document.body);
window.addEventListener('online',()=>{shortcutIcons.retryFailed();renderApps();resumeArtworkLoads();});
function watchShortcutArtwork(target,app) {
  const image=target.querySelector('img.shortcut-brand-icon, img.shortcut-photo-icon');
  if(!image)return;
  watchLocalArtwork(image,()=>{
    image.insertAdjacentHTML('afterend',brand(app,false,true));
    return image.nextElementSibling;
  });
}
function resolveShortcutIcon(site,retryFailed=false){return shortcutIcons.resolve(site,{retryFailed});}
function paintShortcutIcon(target,app,scope){
  if(bundledShortcutArtwork(app)||normalizeShortcutIconStyle(app.iconStyle)!=='site')return;
  const source=app.iconUrl||'',url=app.url,id=app.id,key=vaultKey;
  const currentEntry=()=>{
    if(scope==='private'&&(!vaultKey||key!==vaultKey))return;
    const current=findEntry(poolFor(scope),id)?.entry;
    if(current?.url===url&&normalizeShortcutIconStyle(current.iconStyle)==='site')return current;
  };
  const paint=source=>{
    if(!source)return;
    const image=new Image();image.alt='';image.draggable=false;image.referrerPolicy='no-referrer';
    image.addEventListener('load',()=>target.replaceChildren(image));image.src=source;
  };
  const apply=iconUrl=>{
    const current=iconUrl&&currentEntry();
    if(!current)return;
    paint(iconUrl);
    if(current.iconUrl!==iconUrl){current.iconUrl=iconUrl;saveApps(scope,{render:false,layoutChanged:false}).catch(()=>{});}
  };
  const retry=site=>{
    if(!target.isConnected)return;
    retryArtwork(target,async ()=>{
      const iconUrl=await resolveShortcutIcon(site,true);
      if(!iconUrl)throw new Error('Website artwork unavailable');
      return iconUrl;
    },{afterFailure:true,isCurrent:()=>target.isConnected&&Boolean(currentEntry()),onReady:apply});
  };
  if(/^data:image\/png;base64,/i.test(source)){
    const image=target.querySelector('img');
    if(image?.getAttribute('src')===source){
      image.addEventListener('error',()=>{
        target.innerHTML=brand(app);
        retry({...app,iconUrl:''});
      },{once:true});
    }else paint(source);
    return;
  }
  resolveShortcutIcon(app).then(iconUrl=>iconUrl?apply(iconUrl):retry(app));
}
let pinSiteBusy=false,pinSiteArtKey='',pendingVaultSite=null;
const pendingShortcutHighlights=new Map();
let pinShinePage='';
function normalizedSiteUrl(value) {
  try{const url=new URL(value);return /^https?:$/.test(url.protocol)?url.href:'';}catch{return '';}
}
function shortcutDestination() {
  if(state?.mode==='browse')return state.privateDesktop===true?'private':'public';
  return state?.privateDesktop===true?'private':currentScope();
}
function savedSite(url,scope) {return flattenApps(poolFor(scope)).some(app=>normalizedSiteUrl(app.url)===url);}
function updateQuickAdd() {
  const button=$('pin-site'),url=normalizedSiteUrl(state?.url);
  button.hidden=state?.mode!=='browse'||!url;
  if(button.hidden){pinSiteArtKey='';pinShinePage='';return;}
  const name=state.siteName||state.title||new URL(url).hostname;
  const scope=shortcutDestination(),saved=!pinSiteBusy&&savedSite(url,scope);
  button.dataset.saved=String(saved);button.disabled=pinSiteBusy||saved||Boolean(state.loading);
  const label=scope==='private'?(saved?'Уже на приватном столе':'Добавить на приватный стол')
    :saved?`${name} уже на рабочем столе`:`Добавить ${name} на рабочий стол`;
  button.setAttribute('aria-label',label);
  button.title=button.getAttribute('aria-label');$('pin-site-badge').innerHTML=icon(saved?'check':'plus');
  const page=JSON.stringify([state.activeTabId,url,scope]);
  if(page!==pinShinePage){
    pinShinePage=page;
    restartPinShine(button);
  }
  const key=JSON.stringify([page,Boolean(state.loading),state.privateBrowsing===true]);
  if(key===pinSiteArtKey)return;pinSiteArtKey=key;
  const art=$('pin-site-art');art.innerHTML=icon('globe');delete art.dataset.logo;
  const isCurrent=()=>pinSiteArtKey===key;
  const display=image=>{
    art.dataset.logo='true';
    art.replaceChildren(image);
  };
  const bundled=bundledSiteArtwork(url);
  let siteLogoReady=false;
  if(bundled){
    const image=new Image();
    image.alt='';image.draggable=false;image.hidden=true;
    image.addEventListener('load',()=>{
      if(!isCurrent()||siteLogoReady)return;
      image.hidden=false;display(image);
    });
    image.src=bundled;art.append(image);
  }
  if(scope==='private'||state.privateBrowsing===true||state.loading)return;
  retryArtwork(art,async attempt=>{
    const metadata=await api('current-site').catch(()=>null);
    if(!isCurrent())return;
    const site=normalizedSiteUrl(metadata?.url)===url?metadata:{url};
    const source=await resolveShortcutIcon(site,attempt>0);
    if(source)return decodeArtwork(source);
    if(!art.dataset.logo)throw new Error('Website artwork unavailable');
  },{isCurrent,onReady:image=>{
    if(image){siteLogoReady=true;display(image);}
  }});
}
async function saveCurrentSite(target) {
  if(pinSiteBusy||state?.mode!=='browse'||state.loading)return;
  target??={tabId:state.activeTabId,url:normalizedSiteUrl(state.url),scope:shortcutDestination(),incognito:state.privateBrowsing===true};
  const {tabId,url,scope,incognito}=target;
  const isCurrent=()=>state?.mode==='browse'&&!state.loading&&state.activeTabId===tabId&&normalizedSiteUrl(state.url)===url&&shortcutDestination()===scope&&(state.privateBrowsing===true)===incognito;
  if(!url||!isCurrent())return;
  if(scope==='private'&&!vaultKey){
    pendingVaultSite=target;
    return requestVault();
  }
  const key=vaultKey,canSave=()=>isCurrent()&&(scope==='public'||vaultKey===key);
  pinSiteBusy=true;updateQuickAdd();
  try{
    const site=await api('current-site');
    if(!canSave()||normalizedSiteUrl(site.url)!==url||savedSite(url,scope))return;
    const iconUrl=await resolveShortcutIcon(site);
    if(!canSave()||savedSite(url,scope))return;
    const entry={id:`custom-${crypto.randomUUID()}`,name:site.siteName||site.title||new URL(url).hostname,url,iconUrl,color:'#337b96',custom:true,
      messageNotifications:scope==='public'&&!target.incognito&&defaultMessageNotifications(poolFor(scope),url),messageNotificationsChoice:true};
    const previous=poolFor(scope),items=freezeSlots(freezeSlots([...previous,entry],4),6);
    try{
      await updatePool(scope,items);
      pendingShortcutHighlights.set(scope,{id:entry.id});
      if(state.mode==='home')requestAnimationFrame(revealSavedShortcut);
    }catch(error){
      if(poolFor(scope)===items)await updatePool(scope,previous).catch(()=>{});
      throw error;
    }
  }catch(error){if(canSave())reportError(error.message);}
  finally{pinSiteBusy=false;updateQuickAdd();}
}
function updateTabSurface(){
  const tab=state?.tabs?.find(item=>item.id===state.activeTabId);
  const blank=state?.mode==='home'&&tab&&!tab.url&&desktopTabId!==tab.id;
  const privateStart=state?.mode==='home'&&state.privateBrowsing===true&&tab&&!tab.url;
  document.body.dataset.surface=privateStart?'incognito':blank?'blank':state?.mode==='browse'?'site':'home';
  $('address').placeholder='Поиск или адрес сайта';
}
function chooseDesktopSurface(tabId){
  desktopTabId=tabId||null;
  try{if(desktopTabId)sessionStorage.setItem(desktopSurfaceKey,desktopTabId);else sessionStorage.removeItem(desktopSurfaceKey);}catch{}
  updateTabSurface();
}
function consume(next) {
  if (!next?.profileId) return;
  // Commands, polling and native push events can finish out of order.
  if(Number.isSafeInteger(state?.sequence)&&(!Number.isSafeInteger(next.sequence)||next.sequence<state.sequence))return;
  const previousMode=state?.mode,previousLoading=state?.loading,changedTab=state?.activeTabId!==next.activeTabId;
  if(previousMode===undefined&&next.privateDesktop===true&&!vaultKey&&document.body.dataset.runtime==='ios')return;
  const changedWorkspace=Boolean(state?.privateDesktop)!==Boolean(next.privateDesktop);
  const privacyChanged=state?.privateBrowsing!==next.privateBrowsing||state?.privateDesktop!==next.privateDesktop;
  const notificationSettingsChanged=panel==='notifications'&&
    JSON.stringify(state?.messagePreferences)!==JSON.stringify(next.messagePreferences);
  const downloadsChanged=state?.downloadsVersion!==next.downloadsVersion;
  const previousTranslation=state?.translationStatus;
  const translationChanged=previousMode!==next.mode||previousTranslation!==next.translationStatus||state?.translationOffered!==next.translationOffered;
  const barHeight=next.expandedFooterHeight??next.footerHeight;
  const geometryChanged=state?.width!==next.width||state?.height!==next.height||(state?.expandedFooterHeight??state?.footerHeight)!==barHeight;
  state = next;
  if(typeof next.searchEngine==='string')searchEngine=next.searchEngine;
  const languageChanged=Array.isArray(next.preferredLanguages)&&localization.updateSystem(next.preferredLanguages);
  if(languageChanged)syncPageTranslationLanguage();
  if(Array.isArray(next.profiles))profiles=next.profiles;
  if(previousMode===undefined&&next.mode==='home')chooseDesktopSurface(next.activeTabId);
  document.body.dataset.mode = next.mode;
  const shortcut=next.mode==='browse'&&next.webApp===true;
  document.body.dataset.webApp=String(shortcut);
  document.body.dataset.privateBrowsing=String(next.privateBrowsing===true);
  $('search-symbol').innerHTML=icon(next.privateBrowsing===true?'incognito':'search');
  const privateDevice=profiles.find(profile=>profile.id===next.profileId);
  $('incognito-device').innerHTML=`${icon(privateDevice?.family==='Компьютер'?'computer':privateDevice?.family==='iPad'?'tablet':'phone')}<span>${escape(privateDevice?.name||next.deviceName)}</span>${icon('down')}`;
  applyToolbarProgress(next.toolbarProgress??(next.controlsCollapsed===true?1:0),next.toolbarRevision,changedTab);
  if(Number.isFinite(barHeight))document.documentElement.style.setProperty('--bar-height',`min(100vh, ${barHeight}px)`);
  const safeBottom=Number.isFinite(next.safeAreaBottom)?Math.max(0,next.safeAreaBottom):0;
  document.documentElement.style.setProperty('--native-safe-area-bottom',`${safeBottom}px`);
  updateTabSurface();
  $('go-back').disabled = next.mode !== 'browse' || next.canGoBack !== true;
  const canGoForward = next.mode === 'browse' && next.canGoForward === true;
  $('go-forward').disabled = !canGoForward;
  $('go-forward').hidden = !canGoForward;
  $('go-forward').setAttribute('aria-hidden', String(!canGoForward));
  const showStart = next.mode === 'browse' && (!next.webApp || next.canGoBack === true || canGoForward || next.atTabStart === false);
  $('go-start').hidden = !showStart;
  $('go-start').setAttribute('aria-hidden', String(!showStart));
  $('go-start').disabled = next.mode !== 'browse' || !(next.canGoToTabStart ?? next.url);
  const domainButton=$('shortcut-domain');
  const search=shortcut&&typeof next.searchQuery==='string'?next.searchQuery.trim():'';
  let caption=search;
  if(shortcut&&!caption){
    caption=next.siteName||'ATMA';
    try{caption=new URL(next.url).hostname||caption;}catch{}
  }
  domainButton.dataset.search=String(Boolean(search));
  const label=domainButton.lastElementChild??domainButton;
  if(label.textContent!==caption)label.textContent=caption;
  const refresh=$('refresh'),loading=next.mode==='browse'&&next.loading===true;
  refresh.disabled=next.mode!=='browse';
  if(refresh.dataset.loading!==String(loading)){
    refresh.dataset.loading=String(loading);
    refresh.innerHTML=icon(loading?'close':'refresh');
    refresh.setAttribute('aria-label',loading?'Остановить загрузку':'Обновить страницу');
  }
  const progressBar=$('page-load-progress');
  const progress=loading&&Number.isFinite(next.loadProgress)?Math.round(Math.max(0,Math.min(1,next.loadProgress))*100):0;
  progressBar.hidden=!loading;
  progressBar.style.setProperty('--page-load-progress',`${progress}%`);
  progressBar.setAttribute('aria-valuenow',String(progress));
  if(translationChanged){
    const translateButton=$('show-original');
    const translated=next.translationStatus==='translated',translating=next.translationStatus==='translating';
    translateButton.hidden=next.mode!=='browse'||!(next.translationOffered||translated||translating);
    translateButton.disabled=translating;
    const translationLabel=translated?'Показать оригинал':translating?'Перевод страницы…':'Перевести страницу';
    translateButton.setAttribute('aria-label',translationLabel);
    translateButton.setAttribute('title',translationLabel);
    translateButton.setAttribute('aria-pressed',String(translated));
  }
  if (!changedTab && previousTranslation === 'translating') {
    if (next.translationStatus === 'languages-not-installed') {
      reportError(localization.t('Дождитесь загрузки языков для перевода и нажмите «Перевести» ещё раз.'));
    } else if (next.translationStatus === 'unavailable') {
      reportError(localization.t('Перевод страницы сейчас недоступен.'));
    }
  }
  if(changedTab){
    $('address').value=next.mode==='browse'?(next.url||''):'';
    document.dispatchEvent?.(new Event('atma-address-context-change'));
  }
  else if (document.activeElement !== $('address') && next.mode === 'browse') $('address').value = next.url === `${location.origin}/probe` ? '' : (next.url || '');
  if (!pendingPanelRequest && panel !== next.panel) {
    panel = next.panel;
    renderPanel();
  } else if(panel==='support'&&(privacyChanged||languageChanged))renderPanel();
  else if(panel==='notifications'&&(privacyChanged||languageChanged||notificationSettingsChanged))renderPanel();
  else if(panel==='files'&&downloadsChanged&&$('file-list'))renderFiles(true);
  if(panel==='support'){
    const guard=$('pip-fullscreen-guard');
    if(guard&&!guard.disabled)guard.checked=next.fullscreenPiPGuard!==false;
  }
  if(panel==='files'&&$('download-transfers'))paintDownloadTransfers();
  if(previousMode!==next.mode||changedWorkspace||geometryChanged||languageChanged)renderApps();
  const count=workspaceTabs(next).filter(tab=>(tab.privateBrowsing===true)===(next.privateBrowsing===true)).length;
  const button=$('tabs-button');
  if(button.dataset.count!==String(count)){
    button.dataset.count=String(count);
    button.innerHTML=count?`<span class="tab-counter" aria-hidden="true">${Math.min(count,99)}</span>`:icon('plus');
    button.setAttribute('aria-label',count?`Открытые вкладки: ${count}`:'Новая вкладка');
  }
  if(panel==='tabs')renderTabs();
  updateQuickAdd();
  if(privacyChanged){messageContext++;messageReadings={};}
  if((privacyChanged||next.messagePreferences?.shortcuts===false)&&Object.keys(messageCounts).length)paintMessageCounts({});
  if(next.capabilities?.messageBadges&&(privacyChanged||changedTab||previousMode!==next.mode||previousLoading&&!next.loading))scheduleMessageBadgePoll();
}
// Scroll updates and full snapshots arrive independently. Only the newest
// revision can move the bar. Taps stay disabled between the two endpoints.
let toolbarRevision=-1;
function applyToolbarProgress(progress,revision,changedTab=false){
  if(!Number.isFinite(progress))return;
  const enabled=state?.mode==='browse'&&state.webApp===true&&!state.loading&&!state.panel&&document.activeElement!==$('address');
  const stale=Number.isSafeInteger(revision)&&revision<toolbarRevision;
  if(stale&&enabled&&!changedTab)return;
  if(!stale&&Number.isSafeInteger(revision))toolbarRevision=revision;
  const value=enabled&&!stale?Math.max(0,Math.min(1,progress)):0;
  $('browser-bar').style.setProperty('--toolbar-progress',String(value));
  const moving=String(value>0&&value<1),collapsed=String(value===1);
  const data=document.body.dataset;
  if(data.controlsCollapsed===collapsed&&data.toolbarMoving===moving)return;
  data.controlsCollapsed=collapsed;
  data.toolbarMoving=moving;
  $('address-form').inert=$('browser-nav').inert=value!==0;
  const button=$('shortcut-domain');
  button.inert=value!==1;
  button.setAttribute('aria-expanded',String(value!==1));
}
function scheduleMessageBadgePoll(){
  clearTimeout(messagePollTimer);
  messagePollTimer=setTimeout(pollMessageBadges,80);
}
function getMessagePreferences(){
  return state?.messagePreferences??{shortcuts:localStorage.getItem('atma-shortcut-counts')!=='off',appIcon:false,alerts:false};
}
async function setMessagePreference(key,value){
  if(state?.capabilities?.messageNotifications){
    const result=await api('message-preference',{key,value});
    if(!result?.accepted)return false;
    state.messagePreferences=result.preferences;
  }else{
    if(key!=='shortcuts')return false;
    localStorage.setItem('atma-shortcut-counts',value?'on':'off');
  }
  if(key==='shortcuts'&&!value)paintMessageCounts({});
  scheduleMessageBadgePoll();
  return true;
}
function paintMessageCounts(next){
  if(JSON.stringify(next)===JSON.stringify(messageCounts))return;
  messageCounts=next;
  renderToolbarMessageBadge();
  paintShortcutCounts();
}
function paintShortcutCounts(){
  // Replacing the grid mid-gesture loses pointer capture and resets the page offset.
  for(const item of document.querySelectorAll('.app-item[data-scope="public"]:not(.drag-ghost)')){
    const app=findEntry(apps,item.dataset.app)?.entry, tile=item.querySelector('.app-tile');
    if(!app||!tile)continue;
    const unread=shortcutMessageCount(app,'public',messageCounts);
    if(unread||item.querySelector('.message-badge'))paintShortcutCount(item,tile,app,unread);
  }
}
function renderToolbarMessageBadge(){
  const button=$('go-home'),total=Object.values(messageCounts).reduce((sum,count)=>sum+count,0);
  button.querySelector('.toolbar-message-badge')?.remove();
  button.setAttribute('aria-label',localization.t('Рабочий стол')+(total?', '+localization.t('Непрочитанных — {count}',{count:total}):''));
  if(total>0){const badge=document.createElement('span');badge.className='toolbar-message-badge';badge.textContent=badgeLabel(total);badge.setAttribute('aria-hidden','true');button.append(badge);}
}
function requestedMessageProviders(){
  return Object.values(getMessagePreferences()).some(Boolean)?enabledMessageProviders(apps):[];
}
function paintMessageStatuses(){
  if(panel!=='notifications'||state?.privateDesktop||state?.privateBrowsing)return;
  const requested=requestedMessageProviders();
  const labels={closed:'Откройте сайт в обычной вкладке ATMA',unloaded:'Откройте вкладку сайта ещё раз',
    loading:'Сайт загружается…',unknown:'Сайт не показывает число сообщений',error:'Не удалось обновить счётчик'};
  for(const line of document.querySelectorAll('.notification-sites [data-message-site]')){
    const provider=line.dataset.messageSite,{status,count}=messageReadings[provider]??{};
    let value;
    if(!requested.includes(provider))value=localization.t('Счётчик выключен');
    else if(status==='ready'&&count!==undefined)value=localization.t('Непрочитанных — {count}',{count});
    else{
      value=localization.t(labels[status]??'Проверяем счётчик…');
      if(count!==undefined)value+=' · '+localization.t('Последнее значение — {count}',{count});
    }
    if(line.textContent!==value)line.textContent=value;
  }
}
async function pollMessageBadges(){
  if(document.hidden||state?.privateDesktop||state?.privateBrowsing||!state?.capabilities?.messageBadges)return;
  if(messagePollBusy){messagePollAgain=true;return;}
  const providers=requestedMessageProviders(),context=messageContext;
  messagePollBusy=true;
  try{
    const response=await api('message-badges',{providers});
    if(document.hidden||state?.privateDesktop||state?.privateBrowsing||context!==messageContext)return;
    if(providers.join(',')!==requestedMessageProviders().join(',')){messagePollAgain=true;return;}
    const next={},readings={};
    for(const provider of providers){
      const count=response?.counts?.[provider];
      if(Number.isSafeInteger(count)&&count>=0&&count<=999)next[provider]=count;
      const status=response?.statuses?.[provider];
      readings[provider]={count:next[provider],status:['closed','unloaded','loading','unknown','error','ready'].includes(status)?status:
        next[provider]===undefined?'unknown':'ready'};
    }
    messageReadings=readings;
    paintMessageCounts(getMessagePreferences().shortcuts?next:{});
    paintMessageStatuses();
  }catch{
    if(context===messageContext&&!state?.privateDesktop&&!state?.privateBrowsing){
      for(const provider of providers)messageReadings[provider]={status:'error',count:messageReadings[provider]?.count};
      paintMessageStatuses();
    }
  }finally{
    messagePollBusy=false;
    if(messagePollAgain){messagePollAgain=false;scheduleMessageBadgePoll();}
  }
}
async function newBrowserTab(){
 setEditing(false);
 $('address').blur();
 $('incognito-address').blur();
 try{await action('tabs/new');chooseDesktopSurface(null);$('address').value='';}catch{}
}
async function newIncognitoTab({sourceTabId}={}){
 setEditing(false);
 try{
  await action('tabs/new',{privateBrowsing:true,...(sourceTabId?{sourceTabId}:{})});
  if(!state?.privateBrowsing)throw new Error('Инкогнито недоступно в этом режиме предпросмотра');
  chooseDesktopSurface(null);$('incognito-address').value='';
 }catch(error){reportError(error.message);}
}
async function selectBrowserTab(tabId){
 try{await action('tabs/select',{tabId});chooseDesktopSurface(null);if(!state.url)$('address').value='';}catch{}
}
function renderTabs(){
 const native=Boolean(window.webkit?.messageHandlers?.atma),tabs=workspaceTabs();
 const privateDesktop=hasPrivateWorkspace();
 if(Number.isFinite(state?.safeAreaBottom))$('sheet').style.setProperty('--tabs-native-bottom',Math.max(0,state.safeAreaBottom)+'px');
 renderTabsOverview($('sheet-content'),{
  tabs,privateDesktop,activeTabId:state?.activeTabId,previewVersion:state?.tabPreviewVersion,profiles,deviceName:state?.deviceName,
  icon,t:localization.t,language:localization.language,
  onSelect:selectBrowserTab,
  onClose:id=>action('tabs/close',{tabId:id}),
  onCloseMany:native?tabIds=>action('tabs/close-many',{tabIds}):null,
  onDuplicate:native?tabId=>action('tabs/duplicate',{tabId}):null,
  onNew:privateGroup=>{
   if(!privateGroup)return newBrowserTab();
   const privateTabs=tabs.filter(tab=>tab.privateBrowsing===true);
   const source=privateTabs.find(tab=>tab.id===state?.activeTabId)||privateTabs.at(-1);
   return newIncognitoTab({sourceTabId:source?.id});
  },
  onHome:()=>$('go-home').click(),
  onSettings:()=>setPanel('settings'),
  onError:reportError,
  loadPreviews:privateBrowsing=>api('tab-previews',{privateDesktop,privateBrowsing}),
  loadIcon:native?async url=>(await api('site-resource',{kind:'image',url})).dataUrl:null,
  onHistory:native?openBrowserHistory:null,
 });
}
function openBrowserHistory(){return setPanel('history');}
function saveApps(scope='public',{render=true,layoutChanged=true}={}) {
  if(scope==='private') {
    if(!vaultKey)return Promise.reject(new Error('Закрытая страница заблокирована'));
    const items=structuredClone(vaultApps),key=vaultKey,record=vaultRecord;
    vaultWrite=vaultWrite.catch(()=>{}).then(async()=>{
      const next=await sealVault(key,items,record);localStorage.setItem('atma-preview-vault',JSON.stringify(next));vaultRecord=next;
    });
    vaultWrite.catch(()=>reportError('Не удалось сохранить закрытую страницу'));
  } else {
    if(layoutChanged){alignmentSnapshot=null;localStorage.removeItem(ALIGNMENT_SNAPSHOT_KEY);}
    localStorage.setItem('atma-preview-apps', JSON.stringify(apps));
  }
  if(render){renderApps();if(panel==='folder')renderFolder();}
  updateQuickAdd();
  if(scope==='public')scheduleMessageBadgePoll();
  return scope==='private'?vaultWrite:Promise.resolve();
}
async function updatePool(scope,items) {
  const {columns,rows}=gridMetrics(), capacity=columns*rows;
  const priorPages=desktopPageCount(arrangeEntries(poolFor(scope),columns),capacity);
  if(desktopPageCount(arrangeEntries(items,columns),capacity)>Math.max(MAX_DESKTOP_PAGES,priorPages))
    throw new Error(localization.t('На рабочем столе можно создать до 10 страниц'));
  if(scope==='private')vaultApps=items;else apps=items;
  return saveApps(scope);
}
function setEditing(value) {
  if(editing===value)return;
  if(!value&&gesture?.active)endGesture({pointerId:gesture.pointerId},true);
  editing = value; document.body.classList.toggle('editing', value);
  $('edit-apps').hidden = !value;
  $('edit-apps').innerHTML = value ? 'Готово' : icon('edit');
  $('edit-apps').setAttribute('aria-label', value ? 'Завершить редактирование' : 'Редактировать приложения');
  syncDockVisibility();
  syncFolderEditing();
}
function positions(container) { return new Map([...container.querySelectorAll('.app-item:not(.dragging)')].map(item => [item.dataset.app, item.getBoundingClientRect()])); }
function animatePositions(container, previous) {
  if (reducedMotion.matches) return;
  for (const item of container.querySelectorAll('.app-item')) {
    const before = previous.get(item.dataset.app), after = item.getBoundingClientRect();
    if (before && (Math.abs(before.x-after.x) > 1 || Math.abs(before.y-after.y) > 1))
      item.animate([{ transform:`translate(${before.x-after.x}px,${before.y-after.y}px)` }, { transform:'translate(0,0)' }], { duration:260, easing:'cubic-bezier(.2,.8,.2,1)' });
  }
}
function createItem(app, parentId = null, index = 0, scope='public', quickAccess=false) {
  const item = document.createElement('div'); item.className = 'app-item'; item.dataset.app = app.id;
  item.dataset.artwork = app.artworkId || app.id;
  item.dataset.scope=scope;
  if (parentId) item.dataset.folder = parentId;
  item.style.setProperty('--jiggle-delay', `${-(index % 7) * 63}ms`);
  item.style.setProperty('--jiggle-duration', `${470 + (index % 5) * 19}ms`);
  item.style.setProperty('--jiggle-start', index % 2 ? '2.15deg' : '-2.15deg');
  item.style.setProperty('--jiggle-end', index % 2 ? '-2.15deg' : '2.15deg');
  item.classList.toggle('dragging', Boolean(gesture?.active && gesture.id === app.id && gesture.scope === scope));
  const tile = document.createElement('button'); tile.className = 'app-tile';
  tile.setAttribute('aria-label', `Открыть ${appLabel(app)}`);
  if (isFolder(app)) {
    item.classList.add('folder-item'); tile.classList.add('folder-tile');
    tile.innerHTML = `<span class="folder-miniatures">${app.children.slice(0,FOLDER_PAGE_SIZE).map(child=>`<span>${brand(child,true)}</span>`).join('')}</span>`;
    for(const [index,miniature] of [...tile.querySelectorAll('.folder-miniatures > span')].entries()){
      const child=app.children[index];
      miniature.dataset.shortcut=child.id;
      watchShortcutArtwork(miniature,child);
      if(!quickAccess)paintShortcutIcon(miniature,child,scope);
    }
  } else {
    tile.innerHTML = brand(app,true);
    watchShortcutArtwork(tile,app);
    if(!quickAccess)paintShortcutIcon(tile,app,scope);
  }
  // Pointer taps are handled by the gesture even if the grid replaces this button.
  tile.addEventListener('click', event => {
    if (quickAccess) closeDesktopSearch();
    if (quickAccess || event.detail === 0 && Date.now() >= suppressClickUntil) activate(app,scope);
  });
  if(quickAccess)item.addEventListener('click',event=>{
    if(event.target.closest('.app-tile'))return;
    closeDesktopSearch();activate(app,scope);
  });
  else item.addEventListener('pointerdown', event => {if(event.target.closest?.('.app-remove'))return;beginGesture(event, app, parentId,scope);});
  item.addEventListener('contextmenu', event => event.preventDefault());
  tile.addEventListener('dragstart', event => event.preventDefault());
  const label = document.createElement('span'); label.className = 'app-name'; label.textContent = app.name;if(!usesTranslatedShortcutLabel(app))label.dataset.noTranslate='';
  item.append(tile, label);
  const unread=shortcutMessageCount(app,scope,messageCounts);
  if(unread>0)paintShortcutCount(item,tile,app,unread);
  if (!quickAccess&&app.type!=='system') {
    const remove = document.createElement('button'); remove.className = 'app-remove'; remove.innerHTML=icon('minus');
    remove.setAttribute('aria-label', isFolder(app) ? `Расформировать ${app.name}` : `Удалить ${app.name}`);
    remove.type='button';
    remove.addEventListener('pointerdown',event=>event.stopPropagation());
    remove.addEventListener('click',event=>{
      event.stopPropagation();
      if(scope==='private'&&!vaultKey)return;
      if(scope==='public'&&pendingVaultMove===app.id)pendingVaultMove=null;
      updatePool(scope,removeEntry(freezeSlots(poolFor(scope),gridMetrics().columns),app.id)).catch(error=>reportError(error.message));
    });
    item.append(remove);
  }
  return item;
}
function paintShortcutCount(item,tile,app,unread){
  let badge=item.querySelector('.message-badge');
  if(unread){
    if(!badge){badge=document.createElement('span');badge.className='message-badge';badge.setAttribute('aria-hidden','true');item.append(badge);}
    badge.textContent=badgeLabel(unread);
  }else badge?.remove();
  tile.setAttribute('aria-label',localization.t('Открыть {name}',{name:appLabel(app)})+(unread?', '+localization.t('Непрочитанных — {count}',{count:unread}):''));
}
function activate(app,scope='public') {
  if (isFolder(app)) openFolder(app.id,scope);
  else if(app.type==='system'){setEditing(false);if(app.action==='home')$('go-home').click();else if(app.action==='incognito')newIncognitoTab();else if(app.action==='private-desktop')requestVault();else setPanel(app.action);}
  else if (editing) openAppEditor(app,scope);
  else launchShortcut(app,scope);
}
function renderApps() {
  const privateWorkspace=hasPrivateWorkspace();
  $('lock-private').hidden=!privateWorkspace;
  // A save can arrive while the native toolbar is still only footer-height.
  // Redraw when the home viewport returns, even if it matches its previous size.
  renderedDesktopViewport=null;
  if(state?.mode==='browse'||['blank','incognito'].includes(document.body.dataset.surface))return;
  if(document.body.hasAttribute('data-desktop-search'))renderDesktopQuickAccess();
  if(document.body.dataset.runtime==='ios'&&state&&Math.abs(innerHeight-state.height)>1)return;
  renderedDesktopViewport=`${innerWidth}:${innerHeight}`;
  const viewport=$('apps'), previous=positions(viewport);
  const previousScope=viewport.children[desktopPage]?.dataset.scope;
  const privateIndex=desktopPage-privatePageStart;
  viewport.replaceChildren();
  const {columns,rows}=gridMetrics(), capacity=columns*rows;
  const arranged=arrangeEntries(apps,columns);
  publicPages=desktopPageCount(arranged,capacity);
  const pageCount=publicPages+Number(gesture?.previewPage?.scope==='public');
  renderDesktopPages(arranged,'public',pageCount,0,columns,rows);
  privatePageStart=pageCount;
  const privateLayout=arrangeEntries(vaultApps,columns);
  const savedPrivatePages=privateWorkspace?desktopPageCount(privateLayout,capacity):0;
  privatePageCount=savedPrivatePages+Number(Boolean(privateWorkspace&&gesture?.previewPage?.scope==='private'));
  renderDesktopPages(privateLayout,'private',privatePageCount,pageCount,columns,rows);
  if(previousScope==='public')desktopPage=Math.min(desktopPage,pageCount-1);
  if(previousScope==='private'&&privatePageCount)desktopPage=privatePageStart+Math.min(privateIndex,privatePageCount-1);
  desktopPage=Math.max(privateWorkspace?pageCount:0,Math.min(desktopPage,pageCount+privatePageCount-1));
  $('apps').scrollLeft=desktopPage*$('apps').clientWidth;
  $('desktop-dots').replaceChildren();
  for(let page=0;page<pageCount+privatePageCount;page++) {
    const dot=document.createElement('button');dot.setAttribute('aria-label',page>=pageCount?'Закрытая страница':`Страница ${page+1}`);
    if(page>=pageCount){dot.classList.add('private-dot');dot.innerHTML=icon('lock');}
    dot.addEventListener('click',()=>{
      if(privateWorkspace&&page<privatePageStart){desktopPage=page;lockVault();return;}
      showDesktopPage(page);
    });$('desktop-dots').append(dot);
  }
  updateDesktopPageIndicators();
  renderDesktopDock(currentScope());
  animatePositions($('apps'), previous);
  if(pendingShortcutHighlights.size)requestAnimationFrame(revealSavedShortcut);
}
function restartPinShine(button){
  button.querySelector('.shortcut-shine')?.remove();
  const shine=document.createElement('span');
  shine.className='shortcut-shine';
  shine.setAttribute('aria-hidden','true');
  button.insertBefore(shine,$('pin-site-badge'));
}
function revealSavedShortcut(){
  if(state?.mode!=='home'||panel||document.body.dataset.surface!=='home')return;
  const scope=currentScope(),pending=pendingShortcutHighlights.get(scope);
  if(!pending||scope==='private'&&!vaultKey)return;
  const item=$('apps').querySelector(`[data-app="${CSS.escape(pending.id)}"][data-scope="${scope}"]`);
  if(!item)return;
  const page=Number(item.closest('.desktop-page').dataset.page);
  if(pending.started===undefined){
    pending.started=performance.now();
    showDesktopPage(page,true);
    selectVisibleDesktopPage(page);
    setTimeout(()=>{if(pendingShortcutHighlights.get(scope)===pending)pendingShortcutHighlights.delete(scope);},1550);
  }
  const tile=item.querySelector('.app-tile');
  if(tile.classList.contains('new-shortcut'))return;
  tile.style.setProperty('--shine-delay',`${pending.started-performance.now()}ms`);
  tile.classList.add('new-shortcut');
}
function desktopCell(app,slot,scope,animationIndex=slot) {
  const item=app?createItem(app,null,animationIndex,scope):document.createElement('div');
  if(!app){item.className='desktop-slot';item.setAttribute('aria-hidden','true');}
  item.dataset.slot=slot;
  item.dataset.scope=scope;
  return item;
}
function renderDesktopPages(layout,scope,count,offset,columns,rows) {
  const bySlot=new Map(layout.map(({entry,slot})=>[slot,entry])),capacity=columns*rows;
  for(let page=0;page<count;page++){
    const grid=document.createElement('div');grid.className=scope==='private'?'app-grid desktop-page private-page':'app-grid desktop-page';
    grid.dataset.page=page+offset;grid.dataset.scope=scope;
    grid.style.setProperty('--desktop-page-rows',String(rows));
    for(let cell=0;cell<capacity;cell++){
      const slot=page*capacity+cell;
      grid.append(desktopCell(bySlot.get(slot),slot,scope));
    }
    $('apps').append(grid);
  }
}
function renderDesktopDock(scope) {
  const dock=$('desktop-dock'), grid=$('desktop-dock-grid'), previous=positions(grid);
  dock.dataset.scope=scope;
  grid.replaceChildren(...arrangeDock(poolFor(scope)).map((app,slot)=>desktopCell(app,slot,scope,slot+23)));
  animatePositions(grid,previous);
}
observeDesktopViewport($('apps'),()=>{
  if(!gesture&&renderedDesktopViewport!==`${innerWidth}:${innerHeight}`)renderApps();
});
function gridMetrics() {
  const tablet=innerWidth>=700,columns=tablet?6:4;
  if(!usesLegacyDesktopRows)return{columns,rows:5};
  // Existing slot indices were assigned using the old viewport-dependent page length.
  const footer=Number.isFinite(state?.footerHeight)?Math.min(innerHeight,state.footerHeight):128;
  const oldTop=Math.max(12,parseFloat(getComputedStyle($('apps').parentElement).paddingTop)-12||0);
  const gap=tablet?32:20,cell=tablet?98:86,dotsMargin=tablet?16:12;
  const height=innerHeight-footer-oldTop-8-dotsMargin-14;
  return{columns,rows:Math.max(1,Math.floor((height-14+gap)/(cell+gap)))};
}
function showDesktopPage(page,immediate=false) { $('apps').scrollTo({left:page*$('apps').clientWidth,behavior:immediate||reducedMotion.matches?'instant':'smooth'}); }
function updateDesktopPageIndicators() {
  [...$('apps').children].forEach((page,index)=>{page.inert=index!==desktopPage;});
  [...$('desktop-dots').children].forEach((dot,index)=>{
    dot.classList.toggle('active',index===desktopPage);
    dot.setAttribute('aria-current',index===desktopPage?'page':'false');
  });
}
function selectVisibleDesktopPage(next) {
  if(next!==desktopPage){
    desktopPage=next;updateDesktopPageIndicators();
    const scope=currentScope();
    if($('desktop-dock').dataset.scope!==scope)renderDesktopDock(scope);
  }
}
$('apps').addEventListener('touchstart',event=>{
  privateTouchStart=event.touches[0]?.clientX??0;
  privateSwipeUntil=0;
},{passive:true});
$('apps').addEventListener('touchmove',event=>{
  if(event.touches.length===1&&event.touches[0].clientX-privateTouchStart>8)privateSwipeUntil=Date.now()+1600;
},{passive:true});
$('apps').addEventListener('wheel',event=>{
  if(event.deltaX<0)privateSwipeUntil=Date.now()+1200;
},{passive:true});
$('apps').addEventListener('scroll',event=>{
  if(event.target!==$('apps')||!$('apps').clientWidth)return;
  const next=Math.round($('apps').scrollLeft/$('apps').clientWidth);
  if(hasPrivateWorkspace()&&next<privatePageStart){
    if(Date.now()<privateSwipeUntil&&!editing&&!panel&&!gesture?.active){desktopPage=next;lockVault();}
    else showDesktopPage(Math.max(desktopPage,privatePageStart),true);
    return;
  }
  selectVisibleDesktopPage(next);
});
let quickAccessExpanded=false;
const desktopSearchTarget=element=>element instanceof Element&&Boolean(element.closest('#address-form,#desktop-focus-dock'));
function updateQuickAccessExpansion() {
  const toggle=$('desktop-suggestion-toggle');
  const secondRow=$('desktop-suggested-apps').children[1];
  toggle.hidden=!secondRow;
  toggle.textContent=quickAccessExpanded?'Свернуть':'Развернуть';
  toggle.setAttribute('aria-expanded',String(quickAccessExpanded));
  if(secondRow)secondRow.hidden=!quickAccessExpanded||!secondRow.hasAttribute('data-ready');
}
function renderDesktopQuickAccess() {
  const scope=vaultKey?currentScope():'public', entries=poolFor(scope);
  const {columns,rows:pageRows}=gridMetrics();
  const grid=arrangeEntries(entries,columns).sort((first,second)=>first.slot-second.slot);
  let visibleRows;
  if(appearance.showDock){
    const ordered=[...arrangeDock(entries).filter(Boolean),...grid.map(position=>position.entry)];
    const needle=$('address').value.trim().toLocaleLowerCase();
    const matches=app=>[app.name,appLabel(app),app.url].some(value=>value?.toLocaleLowerCase().includes(needle));
    const suggested=needle?ordered.flatMap(app=>matches(app)?[app]:isFolder(app)?app.children.filter(matches):[]):ordered;
    visibleRows=[suggested.slice(0,4),suggested.slice(4,8)];
  }else{
    const pageIndex=scope==='private'?desktopPage-privatePageStart:desktopPage;
    const firstSlot=pageIndex*pageRows*columns;
    visibleRows=[0,1].map(row=>{
      const start=firstSlot+row*columns;
      return grid.filter(({slot})=>slot>=start&&slot<start+4).map(({entry})=>entry);
    });
  }
  const host=$('desktop-focus-dock'), suggestions=$('desktop-suggested-apps');
  host.dataset.scope=scope;
  host.hidden=visibleRows.every(row=>!row.length);
  const rows=[];
  for(const [index,entries] of visibleRows.entries()) {
    if(!entries.length&&(index>0||!visibleRows[1].length))continue;
    const row=document.createElement('div');
    row.className='desktop-suggestion-row';
    row.hidden=index>0;
    row.append(...entries.map((app,index)=>createItem(app,null,index,scope,true)));
    rows.push(row);
  }
  suggestions.replaceChildren(...rows);
  updateQuickAccessExpansion();
  const secondRow=rows[1];
  if(secondRow) {
    // Decode the entire row before revealing it, including icons stored as PNGs.
    const images=[...secondRow.querySelectorAll('img')];
    Promise.all(images.map(image=>image.decode().catch(()=>{}))).then(()=>{
      if(secondRow.parentElement!==suggestions)return;
      secondRow.setAttribute('data-ready','');
      updateQuickAccessExpansion();
    });
  }
}
function syncDesktopSearch(target=document.activeElement) {
  const body=document.body, wasActive=body.hasAttribute('data-desktop-search');
  const active=body.dataset.surface==='home'&&(target===$('address')||wasActive&&desktopSearchTarget(target));
  if(active===wasActive)return;
  body.toggleAttribute('data-desktop-search',active);
  $('apps').inert=$('desktop-dots').inert=active;
  $('desktop-dock').inert=active;
  $('desktop-search-dismiss').hidden=!active;
  $('desktop-focus-dock').hidden=!active;
  quickAccessExpanded=false;
  if(active){
    if(editing)setEditing(false);
    else renderDesktopQuickAccess();
  }else {
    delete $('desktop-focus-dock').dataset.scope;
    $('desktop-suggested-apps').replaceChildren();
  }
}
function closeDesktopSearch() {
  const active=document.activeElement;
  if(desktopSearchTarget(active))active.blur();
  syncDesktopSearch(null);
}
$('desktop-search-dismiss').addEventListener('pointerdown',event=>event.preventDefault());
$('desktop-search-dismiss').addEventListener('click',closeDesktopSearch);
const keepDesktopSearchFocused=event=>{
  if(document.activeElement===$('address')&&event.target.closest('button,.app-item'))event.preventDefault();
};
for(const type of ['pointerdown','mousedown'])$('desktop-focus-dock').addEventListener(type,keepDesktopSearchFocused);
const quickAccessToggle=$('desktop-suggestion-toggle');
const toggleQuickAccess=()=>{quickAccessExpanded=!quickAccessExpanded;updateQuickAccessExpansion();};
quickAccessToggle.addEventListener('touchstart',keepDesktopSearchFocused,{passive:false});
quickAccessToggle.addEventListener('touchend',event=>{
  if(document.activeElement!==$('address'))return;
  // Complete the tap before WebKit can transfer focus away from the address.
  event.preventDefault();
  const touch=event.changedTouches[0];
  if(!event.touches.length&&touch&&quickAccessToggle.contains(document.elementFromPoint(touch.clientX,touch.clientY)))toggleQuickAccess();
},{passive:false});
quickAccessToggle.addEventListener('click',toggleQuickAccess);
document.addEventListener('focusin',event=>syncDesktopSearch(event.target));
document.addEventListener('focusout',event=>{if(desktopSearchTarget(event.target))syncDesktopSearch(event.relatedTarget);});
new MutationObserver(()=>syncDesktopSearch()).observe(document.body,{attributes:true,attributeFilter:['data-surface']});
document.addEventListener('keydown',event=>{
  if(event.key==='Escape'&&!panel&&document.body.hasAttribute('data-desktop-search'))closeDesktopSearch();
});
let blankPointer=null,lastBlankTap=null;
function toggleDesktopAlignment(){
  const {columns,rows}=gridMetrics(),capacity=columns*rows;
  if(alignmentSnapshot?.columns===columns&&alignmentSnapshot?.positions){
    apps=freezeSlots(apps,columns);
    for(const app of apps){
      const slot=alignmentSnapshot.positions[app.id];
      if(Number.isInteger(slot)&&slot>=0&&slot<10000)app.slots={...app.slots,[columns]:slot};
    }
    alignmentSnapshot=null;localStorage.removeItem(ALIGNMENT_SNAPSHOT_KEY);
  }else{
    const original=freezeSlots(apps,columns),shifted=shiftEntriesToOppositeEdge(original,columns,capacity);
    if(!shifted.changed)return;
    alignmentSnapshot={columns,positions:Object.fromEntries(original.map(app=>[app.id,app.slots?.[columns]]))};
    apps=shifted.items;localStorage.setItem(ALIGNMENT_SNAPSHOT_KEY,JSON.stringify(alignmentSnapshot));
  }
  localStorage.setItem('atma-preview-apps',JSON.stringify(apps));renderApps();
}
document.querySelector('.home').addEventListener('pointerdown',event=>{
  const viewport=$('apps');
  const page=event.target.closest('.desktop-page')||viewport.children[desktopPage];
  if(!event.isPrimary)return;
  blankPointer=event.button===0&&!editing&&!panel&&!gesture&&page&&!event.target.closest('.app-item,button,input,select,a,label,.page-dots,.desktop-dock,.desktop-focus-dock')
    ?{pointerId:event.pointerId,pointerType:event.pointerType,x:event.clientX,y:event.clientY,page:page.dataset.page,
      inGrid:viewport.contains(event.target),
      scope:page.dataset.scope,startedAt:event.timeStamp,holdSlop:event.pointerType==='touch'?13:7,
      viewport,scrollStart:viewport.scrollLeft,verticalPage:page,verticalStart:page.scrollTop}:null;
});
function beginBlankSwipe(event){
  if(!blankPointer||event.pointerId!==blankPointer.pointerId||editing||panel||gesture)return;
  if(!canSwipeIconPage(blankPointer,event)&&!canScrollDesktopPage(blankPointer,event))return;
  gesture=blankPointer;blankPointer=null;lastBlankTap=null;
  if(canSwipeIconPage(gesture,event))moveIconPage(gesture,event);
  else moveDesktopPageVertically(gesture,event);
}
document.addEventListener('pointermove',beginBlankSwipe,{passive:false});
document.addEventListener('pointercancel',event=>{if(blankPointer?.pointerId===event.pointerId)blankPointer=null;});
document.addEventListener('pointerup',event=>{
  if(blankPointer?.pointerId!==event.pointerId)return;
  beginBlankSwipe(event);
  const start=blankPointer;blankPointer=null;
  if(!start?.inGrid||start.scope!=='public'||event.pointerId!==start.pointerId||gesture||Math.hypot(event.clientX-start.x,event.clientY-start.y)>12)return;
  const now=Date.now();
  if(lastBlankTap&&lastBlankTap.page===start.page&&now-lastBlankTap.time<380&&Math.hypot(event.clientX-lastBlankTap.x,event.clientY-lastBlankTap.y)<40){
    lastBlankTap=null;toggleDesktopAlignment();
  }else lastBlankTap={time:now,x:event.clientX,y:event.clientY,page:start.page};
});
function beginGesture(event, app, parentId,scope='public') {
  if (event.button !== 0 || gesture) return;
  const viewport=$(parentId?'folder-pages':'apps');
  const current = gesture = { id: app.id, parentId, scope, pointerId: event.pointerId, pointerType:event.pointerType, x:event.clientX, y:event.clientY, wasEditing:editing, active:false, viewport, scrollStart:viewport.scrollLeft, onTile:Boolean(event.target.closest('.app-tile')), fromDock:Boolean(event.target.closest('.desktop-dock')) };
  current.startedAt=event.timeStamp;
  current.holdSlop=event.pointerType==='touch'?13:7;
  if(!editing&&!parentId&&!current.fromDock){
    current.verticalPage=event.target.closest('.desktop-page');
    current.verticalStart=current.verticalPage?.scrollTop||0;
  }
  if (editing) { event.preventDefault(); capturePointer(current); setDesktopGrab(current,true); }
  if(!editing)current.tile=event.target.closest('.app-item')?.querySelector('.app-tile');
  current.hold = setTimeout(()=>startHeldEditing(current),editing?DESKTOP_HOLD_MS:ICON_EDIT_HOLD_MS);
}
function showHeldShortcutMenu(current) {
  if(gesture!==current||current.swipe||current.active||current.held)return;
  const entry=findEntry(poolFor(current.scope),current.id)?.entry;
  if(!entry)return;
  current.held=true;
  showShortcutMenu(entry,current);
}
function startHeldEditing(current) {
  if(gesture!==current||current.swipe||current.active||current.editHoldStarted)return;
  current.held=true;current.editHoldStarted=true;capturePointer(current);setEditing(true);
  setDesktopGrab(current,true);
  navigator.vibrate?.(12);
}
function capturePointer(current) { try { document.body.setPointerCapture(current.pointerId); } catch {} }
function setDesktopGrab(current,grabbed) {
  if(current.pointerType==='touch')$('apps').toggleAttribute('data-icon-grabbed',grabbed);
}
function clearHover() {
  if (!gesture)return;
  clearTimeout(gesture.hoverTimer);
  gesture.folderDropTile?.removeAttribute('data-folder-drop');
  gesture.folderDropTile=null;
  gesture.targetId=null;gesture.targetSlot=null;gesture.targetDockSlot=null;gesture.hoverKey=null;gesture.combine=false;
}
function closeShortcutMenu() {
  $('shortcut-popup')?.remove();
}
function showShortcutMenu(app,press) {
  closeShortcutMenu();
  const {scope}=press;
  const root=document.createElement('div');root.id='shortcut-popup';
  const menu=document.createElement('div');menu.className='shortcut-popup-card';
  menu.setAttribute('role','group');menu.setAttribute('aria-label',appLabel(app));
  const actions=[
    ['Поделиться','share',async entry=>{
      if(window.webkit?.messageHandlers?.atma)await api('share-shortcut',{url:entry.url});
      else if(navigator.share)await navigator.share({title:entry.name,url:entry.url});
      else throw new Error(localization.t('Не удалось поделиться ссылкой'));
    }],
    ['Копировать','copy',async entry=>{
      const {columns,rows}=gridMetrics();
      const result=duplicateShortcut(poolFor(scope),entry.id,'custom-'+crypto.randomUUID(),columns,columns*rows);
      if(result.error)throw new Error(localization.t(result.error));
      await updatePool(scope,result.items);
    }],
    ['Переместить','move',()=>setEditing(true)],
    ['Переименовать','edit',entry=>openAppEditor(entry,scope,'name')],
    ['Сменить иконку','image',entry=>openAppEditor(entry,scope,'icon')],
    ['Удалить','trash',async entry=>{
      if(scope==='public'&&pendingVaultMove===entry.id)pendingVaultMove=null;
      await updatePool(scope,removeEntry(freezeSlots(poolFor(scope),gridMetrics().columns),entry.id));
    }]
  ];
  const available=app.url&&app.type!=='system'&&!isFolder(app)?actions:actions.filter(([,glyph])=>glyph==='move');
  for(const [label,glyph,run] of available){
    const button=document.createElement('button');button.type='button';
    button.innerHTML=`<span>${escape(localization.t(label))}</span>${icon(glyph)}`;
    button.onclick=async()=>{
      closeShortcutMenu();
      if(scope==='private'&&!vaultKey)return;
      const entry=findEntry(poolFor(scope),app.id)?.entry;
      if(entry)try{await run(entry);}catch(error){if(error.name!=='AbortError')reportError(error.message);}
    };
    menu.append(button);
  }
  root.onclick=event=>{if(event.target===root)closeShortcutMenu();};
  root.append(menu);document.body.append(root);
  const tile=press.tile?.getBoundingClientRect(),width=menu.offsetWidth,height=menu.offsetHeight;
  const center=tile?tile.left+tile.width/2:press.x;
  const above=tile?.top??press.y,below=tile?.bottom??press.y;
  const openBelow=below+height+16<=innerHeight||innerHeight-below>=above;
  const left=Math.max(8,Math.min(innerWidth-width-8,center-width/2));
  const top=Math.max(8,Math.min(innerHeight-height-8,openBelow?below+8:above-height-8));
  menu.style.left=left+'px';
  menu.style.top=top+'px';
  menu.style.transformOrigin=`${Math.max(0,Math.min(width,center-left))}px ${openBelow?'top':'bottom'}`;
}
function turnDesktopDragPage(current,direction) {
  if(gesture!==current)return;
  const first=current.scope==='private'?privatePageStart:0;
  const count=current.scope==='private'?privatePageCount:publicPages+Number(Boolean(current.previewPage));
  const next=(current.destinationPage??desktopPage)+direction;
  if(next<first||next>first+count)return;
  if(next===first+count){
    if(current.previewPage||count>=MAX_DESKTOP_PAGES)return;
    const {columns,rows}=gridMetrics();
    current.previewPage={scope:current.scope,index:next,firstSlot:count*columns*rows};
    renderApps();
  }
  current.destinationPage=next;
  showDesktopPage(next);
  clearHover();
  clearTimeout(current.pageSettleTimer);
  current.pageSettleTimer=setTimeout(()=>{if(gesture===current)updateDropTarget(current.lastX,current.lastY,current);},380);
}
function positionDesktopDrag(current,x,y) {
  current.ghost.style.left=`${x-current.offsetX}px`;
  current.ghost.style.top=`${y-current.offsetY}px`;
  current.lastX=x;current.lastY=y;
}
function startDesktopDrag(current) {
  const root=current.parentId?$('folder-pages'):document.querySelector('.home');
  const original=[...(root?.querySelectorAll('.app-item')||[])].find(item=>item.dataset.app===current.id&&item.dataset.scope===current.scope);
  if(!original)return false;
  current.active=true;clearTimeout(current.hold);suppressClickUntil=Date.now()+1000;
  const tile=original.querySelector('.app-tile');
  const rect=tile.getBoundingClientRect(),width=tile.offsetWidth*.92;
  const ghost=current.ghost=original.cloneNode(true);
  ghost.classList.add('drag-ghost');ghost.setAttribute('aria-hidden','true');
  const artwork=ghost.querySelector('.app-tile');
  ghost.replaceChildren(artwork);
  ghost.style.width=artwork.style.width=`${width}px`;
  current.offsetX=(current.x-rect.x)*width/rect.width;
  current.offsetY=(current.y-rect.y)*width/rect.height;
  positionDesktopDrag(current,current.x,current.y);
  document.body.append(ghost);original.classList.add('dragging');
  return true;
}
$('apps').addEventListener('pointerdown',event=>{
  const current=gesture;
  if(!current||panel||!editing||current.pointerType!=='touch'||event.pointerType!=='touch'||
      current.pointerId===event.pointerId||current.pageSwipe)return;
  if(!current.active&&!startDesktopDrag(current))return;
  clearTimeout(current.pageTimer);
  current.pageDirection=0;
  current.pageSwipe={pointerId:event.pointerId,x:event.clientX,y:event.clientY};
  capturePointer(current.pageSwipe);
  event.preventDefault();
},true);
function swipeDesktopDragPage(current,event) {
  const swipe=current.pageSwipe;
  event.preventDefault();
  if(swipe.turned)return;
  const dx=event.clientX-swipe.x,dy=event.clientY-swipe.y;
  if(Math.abs(dx)<36||Math.abs(dx)<Math.abs(dy)*1.2)return;
  swipe.turned=true;
  turnDesktopDragPage(current,dx<0?1:-1);
}
function canSwipeIconPage(current,event) {
  const dx=event.clientX-current.x,dy=event.clientY-current.y;
  return !current.wasEditing&&!current.held&&!current.active&&!current.fromDock&&
    Math.abs(dx)>current.holdSlop&&Math.abs(dx)>Math.abs(dy);
}
function canScrollDesktopPage(current,event){
  const page=current.verticalPage;
  const dx=event.clientX-current.x,dy=event.clientY-current.y;
  return page&&page.scrollHeight>page.clientHeight+1&&
    Math.abs(dy)>current.holdSlop&&Math.abs(dy)>Math.abs(dx)*1.35;
}
function moveDesktopPageVertically(current,event){
  if(!current.verticalScroll){
    current.verticalScroll=true;
    clearTimeout(current.hold);
    capturePointer(current);
  }
  event.preventDefault();
  current.verticalPage.scrollTop=current.verticalStart-(event.clientY-current.y);
}
function moveIconPage(current,event) {
  if(!current.swipe){
    current.swipe=true;
    clearTimeout(current.hold);
    current.viewport.setAttribute('data-icon-swipe','');
    capturePointer(current);
  }
  event.preventDefault();
  const {viewport}=current;
  const left=current.scrollStart-(event.clientX-current.x);
  const minimum=!current.parentId&&current.scope==='private'&&hasPrivateWorkspace()
    ?privatePageStart*viewport.clientWidth:0;
  viewport.scrollLeft=Math.max(minimum,left);
}
function finishIconPage(current,event,cancelled) {
  const {viewport}=current,width=viewport.clientWidth;
  const start=width?Math.round(current.scrollStart/width):0;
  const dx=event.clientX-current.x;
  const elapsed=Math.max(1,event.timeStamp-current.startedAt);
  const fast=Math.abs(dx)>=18&&Math.abs(dx)/elapsed>=0.3;
  const direction=!cancelled&&(Math.abs(dx)>=35||fast)?Math.sign(-dx):0;
  const target=start+direction;
  const page=Math.max(0,Math.min(target,viewport.children.length-1));
  viewport.removeAttribute('data-icon-swipe');
  if(current.parentId){
    viewport.scrollTo({left:page*width,behavior:cancelled||reducedMotion.matches?'instant':'smooth'});
  }else if(!cancelled&&current.scope==='private'&&hasPrivateWorkspace()&&page<privatePageStart){
    desktopPage=page;
    lockVault();
  }else showDesktopPage(page,cancelled);
}
document.addEventListener('pointermove', event => {
  const current=gesture;
  if(!current)return;
  if(event.pointerId===current.pageSwipe?.pointerId){swipeDesktopDragPage(current,event);return;}
  if(event.pointerId!==current.pointerId)return;
  const distance = Math.hypot(event.clientX-current.x, event.clientY-current.y);
  if(current.swipe){moveIconPage(current,event);return;}
  if(current.verticalScroll){moveDesktopPageVertically(current,event);return;}
  if (!current.active && distance > current.holdSlop) {
    if (!editing) {
      clearTimeout(current.hold);
      const canSwipe=panel==='folder'?Boolean(current.parentId):!panel&&!current.fromDock;
      if(canSwipe&&canSwipeIconPage(current,event)){
        moveIconPage(current,event);
      }else if(canSwipe&&canScrollDesktopPage(current,event)){
        moveDesktopPageVertically(current,event);
      }else if(!canSwipe||(!current.verticalPage&&Math.abs(event.clientY-current.y)>current.holdSlop*1.5)){
        gesture=null;
      }
      return;
    }
    if(!startDesktopDrag(current))return;
  }
  if (!current.active) return;
  event.preventDefault();
  positionDesktopDrag(current,event.clientX,event.clientY);
  if(!panel&&!current.pageSwipe) {
    const r=$('apps').getBoundingClientRect();
    const direction=event.clientY>=r.top&&event.clientY<=r.bottom?(event.clientX<r.left+25?-1:event.clientX>r.right-25?1:0):0;
    if(direction!==current.pageDirection){clearTimeout(current.pageTimer);current.pageDirection=direction;
      if(direction)current.pageTimer=setTimeout(()=>turnDesktopDragPage(current,direction),500);
    }
  }
  if (panel === 'folder' && current.parentId === openFolderId) {
    const card = document.querySelector('.folder-card')?.getBoundingClientRect();
    if (card && (event.clientX < card.left-22 || event.clientX > card.right+22 || event.clientY < card.top-26 || event.clientY > card.bottom+26)) {
      setPanel(null, { dragOut:true });
    }
  }
  updateDropTarget(event.clientX,event.clientY,current);
}, { passive:false });
function updateDropTarget(x,y,current) {
  if(!panel) {
    const viewport=$('apps'),bounds=viewport.getBoundingClientRect();
    if(x>=bounds.left&&x<=bounds.right&&y>=bounds.top&&y<=bounds.bottom){
      if(current.previewPage&&(x<bounds.left+25||x>bounds.right-25)){clearHover();return;}
      const padding=getComputedStyle(viewport.parentElement);
      x=Math.max(bounds.left+parseFloat(padding.paddingLeft)+1,Math.min(x,bounds.right-parseFloat(padding.paddingRight)-1));
    }
  }
  const hit=document.elementsFromPoint(x,y);
  const dockTarget=hit.map(item=>item.closest('.desktop-dock [data-slot]')).find(item=>item?.dataset.scope===current.scope);
  if(dockTarget&&!panel&&!dockTarget.matches('.app-item')){
    const slot=Number(dockTarget.dataset.slot);
    if(current.targetDockSlot===slot)return;
    clearHover();current.targetDockSlot=slot;return;
  }
  const empty=hit.map(item=>item.closest('.desktop-slot')).find(item=>item&&(item.dataset.scope||'public')===current.scope);
  if(empty&&!panel){const slot=Number(empty.dataset.slot);if(current.targetSlot===slot)return;clearHover();current.targetSlot=slot;return;}
  const target = hit.map(item=>item.closest('.app-item')).find(item=>
    item?.dataset.scope===current.scope&&(panel==='folder'?item.dataset.folder===openFolderId:!item.dataset.folder));
  if(target?.dataset.app===current.id){clearHover();current.targetId=current.id;return;}
  const targetId = target?.dataset.app || null;
  if (!target) {
    if(!panel){
      const grid=$('apps').children[desktopPage],bounds=$('apps').getBoundingClientRect();
      if(grid?.dataset.scope===current.scope&&x>=bounds.left&&x<=bounds.right&&y>=bounds.top&&y<=bounds.bottom){
        const slots=[...grid.querySelectorAll('.desktop-slot')];
        const nearest=slots.reduce((best,item)=>{
          const rect=item.getBoundingClientRect(),distance=Math.hypot(x-rect.left-rect.width/2,y-rect.top-rect.height/2);
          return !best||distance<best.distance?{item,distance}:best;
        },null)?.item;
        if(nearest){const slot=Number(nearest.dataset.slot);if(current.targetSlot===slot)return;clearHover();current.targetSlot=slot;return;}
      }
    }
    clearHover(); return;
  }
  const pool=poolFor(current.scope),sourceEntry = findEntry(pool,current.id)?.entry, targetEntry = findEntry(pool,targetId)?.entry;
  const rect = target.querySelector('.app-tile').getBoundingClientRect();
  const center = Math.abs(x-(rect.x+rect.width/2)) < rect.width*.36 && Math.abs(y-(rect.y+rect.height/2)) < rect.height*.36;
  const canCombine = !panel && center && !!sourceEntry?.url && !isFolder(sourceEntry) &&
    (!!targetEntry?.url||isFolder(targetEntry)) && targetId!==current.parentId;
  const hoverKey = `${targetId}:${canCombine}`;
  if (hoverKey === current.hoverKey) return;
  clearHover(); current.hoverKey=hoverKey;
  current.targetId = targetId;
  if(dockTarget&&!panel)current.targetDockSlot=Number(dockTarget.dataset.slot);
  if(canCombine)current.hoverTimer = setTimeout(() => {
    if (gesture !== current || current.targetId !== targetId) return;
    current.combine = true;
    if(isFolder(targetEntry)&&targetEntry.children.length>=MAX_FOLDER_SHORTCUTS)return;
    current.folderDropTile=target;
    target.setAttribute('data-folder-drop','');
  }, 330);
}
function landingTile(id,scope,container=document) {
  return [...container.querySelectorAll('.app-item:not(.drag-ghost)')].find(item=>
    item.dataset.app===id&&item.dataset.scope===scope)?.querySelector('.app-tile');
}
function animateShortcutLanding(tile,from) {
  if(!tile||!from?.width)return;
  const to=tile.getBoundingClientRect();
  if(!to.width||!to.height||to.right<=0||to.left>=innerWidth)return;
  const dx=from.x+from.width/2-to.x-to.width/2;
  const dy=from.y+from.height/2-to.y-to.height/2;
  tile.setAttribute('data-settling','');
  const settle=tile.animate([
    {transform:`translate(${dx}px,${dy}px) scale(${from.width/to.width},${from.height/to.height})`,easing:'cubic-bezier(.18,.78,.25,1)'},
    {offset:.75,transform:'scale(.97)',easing:'ease-out'},
    {transform:'none'}
  ],{duration:245});
  settle.finished.catch(()=>{}).then(()=>tile.removeAttribute('data-settling'));
}
function animateShortcutDrop(current,result,from,joined) {
  if(!from)return;
  if(result.folderId){
    const folder=landingTile(result.folderId,current.scope);
    for(const miniature of folder?.querySelectorAll('[data-shortcut]')||[]){
      if(miniature.dataset.shortcut===current.id)animateShortcutLanding(miniature,from);
      else if(miniature.dataset.shortcut===joined?.id)animateShortcutLanding(miniature,joined.rect);
    }
  } else {
    const container=panel==='folder'?$('sheet-content'):document.querySelector('.home');
    animateShortcutLanding(landingTile(current.id,current.scope,container),from);
  }
}
async function endGesture(event, cancelled = false) {
  const current=gesture;
  if(!current)return;
  if(event.pointerId===current.pageSwipe?.pointerId){
    if(!cancelled)swipeDesktopDragPage(current,event);
    current.pageSwipe=null;
    return;
  }
  if(event.pointerId!==current.pointerId)return;
  if(current.verticalScroll){
    gesture=null;suppressClickUntil=Date.now()+350;
    try { document.body.releasePointerCapture(current.pointerId); } catch {}
    return;
  }
  if(!cancelled&&!editing&&!current.swipe&&canSwipeIconPage(current,event)&&
      (current.parentId?panel==='folder':!panel))moveIconPage(current,event);
  const heldFor=event.timeStamp-current.startedAt;
  if(!cancelled&&!current.active&&!current.swipe&&Math.hypot(event.clientX-current.x,event.clientY-current.y)<=current.holdSlop){
    // Use the actual touch duration when WebKit delivers a delayed timer or pointer-up.
    if(heldFor>=(current.wasEditing?DESKTOP_HOLD_MS:ICON_EDIT_HOLD_MS))startHeldEditing(current);
    else if(!current.wasEditing&&heldFor>=ICON_MENU_HOLD_MS)showHeldShortcutMenu(current);
  }
  if(current.held)suppressReleaseClick=true;
  clearTimeout(current.hold);clearTimeout(current.pageTimer);clearTimeout(current.pageSettleTimer);
  setDesktopGrab(current,false);
  if(!cancelled&&Number.isInteger(current.destinationPage)){
    const viewport=$('apps'),index=current.destinationPage;
    if(Math.abs(viewport.scrollLeft-index*viewport.clientWidth)>1){showDesktopPage(index,true);clearHover();}
    selectVisibleDesktopPage(index);
  }
  // Recheck after scrolling even when the pointer stayed still at the edge.
  if(current.active&&!cancelled)updateDropTarget(event.clientX,event.clientY,current);
  clearTimeout(current.hoverTimer);
  const targetId = current.targetId, combine = current.combine, targetSlot=current.targetSlot, targetDockSlot=current.targetDockSlot;
  const from=current.active&&!reducedMotion.matches?current.ghost.querySelector('.app-tile').getBoundingClientRect():null;
  const joined=from&&combine&&current.folderDropTile?{id:targetId,rect:current.folderDropTile.querySelector('.app-tile').getBoundingClientRect()}:null;
  clearHover();
  try { document.body.releasePointerCapture(current.pointerId); } catch {}
  if(current.swipe){
    gesture=null;suppressClickUntil=Date.now()+350;
    finishIconPage(current,event,cancelled);
    return;
  }
  if (current.active) {
    let result={changed:false};
    if(!cancelled) {
      if(combine)result=dropEntry(poolFor(current.scope),current.id,targetId,{
        combine,columns:gridMetrics().columns,newFolderName:localization.t('Папка')
      });
      else if(Number.isInteger(targetDockSlot))result=placeDockEntry(poolFor(current.scope),current.id,targetDockSlot,gridMetrics().columns);
      else if(Number.isInteger(targetSlot))result=placeEntry(poolFor(current.scope),current.id,targetSlot,gridMetrics().columns);
      else if(targetId&&targetId!==current.id&&targetId!==current.parentId) {
        if(!panel) {
          const columns=gridMetrics().columns;
          const slot=arrangeEntries(poolFor(current.scope),columns).find(({entry})=>entry.id===targetId)?.slot;
          result=placeEntry(poolFor(current.scope),current.id,slot,columns);
        } else if(panel==='folder') result=dropEntry(poolFor(current.scope),current.id,targetId,{destinationFolderId:openFolderId});
      }
    }
    current.ghost.remove();
    gesture = null; suppressClickUntil=Date.now()+350;
    if(current.previewPage&&(!result.changed||!Number.isInteger(targetSlot)||targetSlot<current.previewPage.firstSlot))
      desktopPage=Math.min(desktopPage,current.previewPage.index-1);
    if (result.changed) updatePool(current.scope,result.items).catch(error=>{renderApps();reportError(error.message);});
    else if(current.previewPage)renderApps();
    else for(const item of document.querySelectorAll('.app-item.dragging'))item.classList.remove('dragging');
    if(result.folderFull)reportError('В папке уже 45 ярлыков');
    if(from)animateShortcutDrop(current,result,from,joined);
  } else {
    gesture=null;
    const shortTap = current.onTile && Date.now() >= suppressClickUntil
      && Math.hypot(event.clientX-current.x, event.clientY-current.y)<=current.holdSlop;
    if (current.held || current.wasEditing) suppressClickUntil=Date.now()+350;
    if (!cancelled && !current.held && (current.wasEditing || shortTap)) {
      const app=findEntry(poolFor(current.scope),current.id)?.entry;
      if(app){
        suppressReleaseClick=current.wasEditing||isFolder(app);
        activate(app,current.scope);
      }
    }
  }
}
let suppressReleaseClick=false;
// The folder or editor opens on pointerup. Its scrim must not consume that tap's click.
document.addEventListener('pointerdown',()=>{suppressReleaseClick=false;},true);
document.addEventListener('click',event=>{
  if(!suppressReleaseClick||event.detail===0)return;
  suppressReleaseClick=false;
  event.preventDefault();
  event.stopImmediatePropagation();
},true);
document.addEventListener('pointerup', event=>endGesture(event));
document.addEventListener('pointercancel', event=>endGesture(event,true));
async function openFolder(id,scope='public') { openFolderId=id;folderScope=scope;await setPanel('folder'); }
function folderOrigin() {
  const item = [...document.querySelectorAll('#apps .app-item,#desktop-dock .app-item')].find(item=>item.dataset.app===openFolderId&&item.dataset.scope===folderScope);
  return item?.querySelector('.app-tile').getBoundingClientRect();
}
function animateFolder(opening) {
  const sheet=$('sheet'), origin=folderOrigin(), rect=sheet.getBoundingClientRect();
  if (!origin || reducedMotion.matches) return Promise.resolve();
  const collapsed={ transform:`translate(${origin.x+origin.width/2-rect.x-rect.width/2}px,${origin.y+origin.height/2-rect.y-rect.height/2}px) scale(.16)`,opacity:.05 };
  const expanded={ transform:'translate(0,0) scale(1)',opacity:1 };
  folderAnimation?.cancel();
  const animation=folderAnimation=sheet.animate(opening?[collapsed,expanded]:[expanded,collapsed],{duration:opening?360:230,easing:'cubic-bezier(.2,.8,.2,1)'});
  return animation.finished.catch(()=>{}).finally(()=>{if(folderAnimation===animation)folderAnimation=null;});
}
function syncFolderEditing() {
  if(panel!=='folder'||!$('folder-name'))return;
  const button=$('folder-action'),label=localization.t(editing?'Готово':'Добавить ярлык');
  button.setAttribute('aria-label',label);
  button.title=label;
  button.innerHTML=icon(editing?'check':'plus');
  $('sheet-content').querySelector('.folder-hint').textContent=editing
    ?'Чтобы вынести приложение, перетащите его за край папки'
    :'Удерживайте иконку, чтобы переместить её';
}
function renderFolder() {
  const folder=findEntry(poolFor(folderScope),openFolderId)?.entry;
  if (!isFolder(folder)) { setPanel(null,{immediate:true}); return; }
  const previous=positions($('sheet-content'));
  const page = Math.round((document.querySelector('.folder-pages')?.scrollLeft||0)/(document.querySelector('.folder-pages')?.clientWidth||1));
  $('sheet-title').textContent=folder.name;
  $('sheet-content').innerHTML=`<div class="folder-heading"><input id="folder-name" aria-label="Название папки" maxlength="32" enterkeyhint="done" value="${escape(folder.name)}"><button id="folder-action" type="button"></button></div><div class="folder-card"><div class="folder-pages" id="folder-pages"></div><div class="folder-dots" id="folder-dots"></div></div><p class="folder-hint"></p>`;
  syncFolderEditing();
  for(let start=0;start<folder.children.length;start+=FOLDER_PAGE_SIZE){
    const grid=document.createElement('div'); grid.className='folder-page';
    folder.children.slice(start,start+FOLDER_PAGE_SIZE).forEach((app,index)=>grid.append(createItem(app,folder.id,index,folderScope)));
    $('folder-pages').append(grid);
    const dot=document.createElement('button'); dot.setAttribute('aria-label',`Страница ${start/FOLDER_PAGE_SIZE+1}`);
    dot.addEventListener('click',()=>$('folder-pages').scrollTo({left:grid.offsetLeft,behavior:reducedMotion.matches?'instant':'smooth'})); $('folder-dots').append(dot);
  }
  const updateDots=()=>{const index=Math.round($('folder-pages').scrollLeft/$('folder-pages').clientWidth);[...$('folder-dots').children].forEach((dot,i)=>dot.classList.toggle('active',i===index));};
  $('folder-pages').scrollLeft=page*$('folder-pages').clientWidth; updateDots(); $('folder-pages').addEventListener('scroll',updateDots);
  $('folder-action').addEventListener('click',()=>editing?setEditing(false):openAddShortcut());
  const name=$('folder-name'),scope=folderScope;
  name.addEventListener('focus',()=>name.select());
  name.addEventListener('change',async()=>{
    const current=findEntry(poolFor(scope),folder.id)?.entry;
    if(!isFolder(current))return;
    const oldName=current.name,nextName=name.value.trim()||oldName;
    name.value=nextName;
    if(nextName===oldName)return;
    current.name=nextName;
    try{
      await saveApps(scope,{render:false,layoutChanged:false});
      renderApps();
    }catch(error){
      if(current.name===nextName)current.name=oldName;
      if(name.value===nextName)name.value=oldName;
      reportError(error.message);
    }
  });
  name.addEventListener('keydown',event=>{
    if(event.key==='Enter'&&!event.isComposing){event.preventDefault();name.blur();}
  });
  animatePositions($('sheet-content'),previous);
}
function setAddressError(input,message='') {
  const status=$(input.id+'-error');
  if(!status)return;
  status.textContent=message?localization.t(message):'';
  status.hidden=!message;
  if(message){
    input.setAttribute('aria-invalid','true');
    const suggestions=$(input.id==='incognito-address'?'incognito-suggestions':'address-suggestions');
    if(suggestions)suggestions.hidden=true;
  }else input.removeAttribute('aria-invalid');
}
let addressLaunchPending=false;
async function launch(value,scope='public',options={},input=$('address')) {
  if(addressLaunchPending)return false;
  const url=normalizeAddressInput(value);
  if(!url||input.dataset?.invalidPastedAddress||isInvalidAddressInput(url)){setAddressError(input,'Введите корректный адрес сайта.');return false;}
  setAddressError(input);
  addressLaunchPending=true;
  try {
    setEditing(false);
    const result=await action('open', { url, webApp:state?.mode==='browse'&&Boolean(state.webApp), privateDesktop:scope==='private', ...options },{report:false});
    if(result?.mode!=='browse')throw new Error('Navigation did not open');
    input.blur();
    closeDesktopSearch();
    return true;
  }catch{setAddressError(input,'Не удалось открыть страницу. Попробуйте ещё раз.');return false;}
  finally{addressLaunchPending=false;}
}
async function launchShortcut(app,scope='public') {
  if(scope==='private'&&!vaultKey)return;
  setEditing(false);
  try { await action('shortcut/open',{url:app.url,shortcutId:`${scope}:${app.id}`});$('address').blur(); } catch {}
}
async function setPanel(name, options = {}) {
  let returnPage;
  if((panel==='edit'||panel==='add')&&name!==panel){
    if(!name&&options.restoreFolder!==false&&editorFolder&&isFolder(findEntry(poolFor(editorFolder.scope),editorFolder.id)?.entry)){
      ({id:openFolderId,scope:folderScope,page:returnPage}=editorFolder);
      name='folder';
    }
    editorFolder=null;
  }
  if(panel==='folder'&&name!=='folder')$('folder-name')?.blur();
  if(panel==='folder'&&!name&&options.dragOut&&!reducedMotion.matches){
    const overlay=$('overlay'),closing=animateFolder(false);
    panel=null;openFolderId=null;
    overlay.inert=true;
    overlay.classList.add('folder-drag-exit');
    document.body.classList.remove('folder-open');
    closing.then(()=>{if(!panel&&overlay.classList.contains('folder-drag-exit'))renderPanel();});
    try { await action('panel', { panel:null }); } catch {}
    return;
  }
  if (panel==='folder' && name!=='folder') {
    if(options.immediate||options.dragOut)folderAnimation?.cancel();
    else await animateFolder(false);
  }
  if(options.dragOut)openFolderId=null;
  if(panel==='pin'&&name!=='pin'){pinEpoch++;pinDigits='';firstPin=null;pinBusy=false;if(!options.keepVaultAction){pendingVaultMove=null;pendingVaultAdd=false;pendingVaultSite=null;}}
  const request={};
  pendingPanelRequest=request;
  panel = name; renderPanel();
  if(returnPage!==undefined){
    const pages=$('folder-pages');
    if(pages)pages.scrollLeft=returnPage*pages.clientWidth;
  }
  options.onRendered?.();
  try { await action('panel', { panel: name }); } catch {}
  finally {
    if(pendingPanelRequest===request){
      pendingPanelRequest=null;
      if(state&&state.panel!==panel){panel=state.panel;renderPanel();}
    }
  }
}
let disposeHistoryPanel;
// A save may outlive this panel. Reopening it shares the pending request,
// and its reply updates the latest native snapshot rather than a stale copy.
const pipGuard={
  get enabled(){return state?.fullscreenPiPGuard!==false;},
  set enabled(value){if(state)state.fullscreenPiPGuard=value;},
};
function renderPanel() {
  closeShortcutMenu();
  $('sheet-saved-heading').hidden=true;
  const error = $('sheet-error');
  error.hidden = true;
  error.textContent = '';
  disposeMediaPanel?.();disposeMediaPanel=null;
  disposeHistoryPanel?.();disposeHistoryPanel=null;
  $('sheet-content').classList.remove('cookie-browser');
  if(filePreviewUrl){URL.revokeObjectURL(filePreviewUrl);filePreviewUrl=null;}
  const wasFolder=$('overlay').classList.contains('folder-overlay')&&!$('overlay').classList.contains('folder-drag-exit');
  $('overlay').inert=false;
  $('overlay').classList.remove('folder-drag-exit');
  $('overlay').classList.toggle('folder-overlay',panel==='folder');
  $('overlay').classList.toggle('pin-overlay',panel==='pin');
  $('overlay').classList.toggle('tabs-overlay',panel==='tabs');
  $('overlay').dataset.panel = panel || '';
  $('history-clear').hidden=panel!=='history';
  document.body.classList.toggle('folder-open',panel==='folder');
  $('overlay').hidden = !panel;
  $('sheet-content').replaceChildren();
  if (!panel) return;
  const titles = {tabs:'Вкладки', history:'История', 'tab-history':'История вкладки', settings: 'Настройки', notifications:'Уведомления', cookies:'Куки', 'private-device':'Устройство инкогнито', wallpaper: 'Обои', appearance:'Оформление', 'app-icon':'Иконка приложения', add: 'Новое веб-приложение', edit: 'Веб-приложение', privacy:'Политика конфиденциальности',support:'Поддержка',about: window.webkit?.messageHandlers?.atma?'О браузере':'О предпросмотре' };
  $('sheet-title').textContent = titles[panel] || 'ATMA';
  if(panel==='media')$('sheet-title').textContent='Медиаплеер';
  if(panel==='pin')renderPIN();
  else if (panel === 'folder') { renderFolder(); if(!wasFolder) requestAnimationFrame(()=>{if(panel==='folder')animateFolder(true);}); }
  else if (panel === 'settings') renderSettings();
  else if (panel === 'notifications') renderNotificationSettings();
  else if(panel==='privacy'||panel==='support')renderLegalInfo($('sheet-content'),{
    kind:panel,language:localization.language,t:localization.t,
    diagnostics:panel==='support'&&document.body.dataset.runtime==='ios'?api:null,
    canTestPiP:()=>panel==='support'&&state?.privateBrowsing===false&&state?.privateDesktop===false,
    pipGuard,openMedia:()=>setPanel('media'),
    onOpen:async url=>{try{await action('tabs/new');await action('open',{url,webApp:false});}catch{reportError('Не удалось открыть страницу');}},
  });
  else if(panel==='media')disposeMediaPanel=renderMediaPlayer($('sheet-content'),{api,t:localization.t,
    openDownloads:document.body.dataset.runtime==='ios'?tabId=>setPanel(state?.activeTabId===tabId?null:'files'):null,
    openTab:async tabId=>{await action('tabs/select',{tabId});}});
  else if(panel==='appearance')renderAppearance();
  else if(panel==='app-icon')renderAppIconPicker();
  else if(panel==='tabs')renderTabs();
  else if(panel==='history')disposeHistoryPanel=renderBrowserHistory($('sheet-content'),{
    api,icon,t:localization.t,language:localization.language,privateDesktop:hasPrivateWorkspace(),bundledSiteArtwork,clearButton:$('history-clear'),
    onError:reportError,
    onOpen:async ({tabId,url})=>{await action('tabs/history/open',{tabId,url});chooseDesktopSurface(null);},
  });
  else if(panel==='tab-history')renderTabHistory();
  else if(panel==='private-device')renderPrivateDevices();
  else if(panel==='cookies')renderCookieBrowser($('sheet-content'),{api,onBack:()=>setPanel(null),reportError,t:localization.t,backLabel:'Рабочий стол'});
  else if (panel === 'files') {$('sheet-title').textContent='Загрузки';renderFiles();}
  else if (panel === 'wallpaper') renderWallpapers();
  else if (panel === 'add') renderAppForm();
  else if (panel === 'about') $('sheet-content').innerHTML = window.webkit?.messageHandlers?.atma?'<div class="setting-card"><div class="setting-row">Независимый браузер ATMA на WebKit Apple</div></div><p class="sheet-note">Сайты открываются через системный WebKit текущего iPhone или iPad. Cookie и входы сохраняются в браузере.</p>':'<div class="setting-card"><div class="setting-row">Локальный прототип ATMA в Responsively</div></div><p class="sheet-note">Это предпросмотр интерфейса. Работа сайтов в приложении iOS использует системный WebKit.</p><p class="sheet-note">Уведомления, синхронизация, перевод и диктовка Apple в этом этапе не подключены.</p>';
}
async function renderTabHistory() {
  const list = document.createElement('div');
  list.className = 'setting-card tab-history-list';
  $('sheet-content').append(list);
  const tabId = state?.activeTabId;
  try {
    const {entries, currentURL} = await api('tabs/navigation-history', {tabId});
    if (!list.isConnected || state?.activeTabId !== tabId) return;
    if (!entries.length) {
      list.className = 'sheet-note';
      list.textContent = 'В этой вкладке пока нет истории';
      return;
    }
    for (const {offset, title, url} of entries) {
      const button = document.createElement('button');
      button.type = 'button';
      button.className = 'setting-row tab-history-entry';
      if (offset === 0) button.setAttribute('aria-current', 'page');
      const labels = document.createElement('span');
      labels.dataset.noTranslate = '';
      const heading = document.createElement('strong');
      heading.textContent = title || url;
      const address = document.createElement('small');
      address.textContent = url;
      labels.append(heading, address);
      button.append(labels);
      button.insertAdjacentHTML('beforeend', icon(offset === 0 ? 'check' : 'right'));
      button.addEventListener('click', () => {
        action('tabs/navigation-history/open', {tabId, currentURL, offset, url}).catch(() => {});
      });
      list.append(button);
    }
    list.querySelector('[aria-current=page]')?.scrollIntoView({block:'nearest'});
  } catch {
    if (list.isConnected) {
      list.className = 'sheet-note';
      list.textContent = 'Не удалось загрузить историю вкладки';
    }
  }
}

function settingButton(text, glyph, handler) {
  const button = document.createElement('button'); button.className = 'setting-row'; button.innerHTML = `${icon(glyph)}<span>${escape(text)}</span>${icon('right')}`;
  button.addEventListener('click', handler); return button;
}
function fileSize(bytes) {
  const [value,unit]=bytes<1000?[bytes,'byte']:bytes<1e6?[bytes/1000,'kilobyte']:bytes<1e9?[bytes/1e6,'megabyte']:[bytes/1e9,'gigabyte'];
  return new Intl.NumberFormat(localization.language,{style:'unit',unit,maximumFractionDigits:1}).format(value);
}
const fileGlyphs=new Map([
  ['image','image'], ['video','play'], ['audio','file-audio'], ['archive','file-archive'],
]);
function fileSymbol(file) {
  const extension=(file.extension||'').replace(/^\./,'');
  const type=/^(zip|rar|7z|tar|gz|bz2|xz)$/i.test(extension)?'archive':file.kind;
  const glyph=fileGlyphs.get(type);
  return `<span class="file-symbol file-symbol-${glyph?type:'document'}" aria-hidden="true">${icon(glyph||'file-document')}</span>`;
}
async function transferAction(verb,id) {
  try { await api('download/'+verb,{id}); } catch(error) { reportError(error.message); }
}
function paintDownloadTransfers() {
  const root=$('download-transfers');
  if(root)renderTransfers(root,state?.downloadTasks||[],state?.downloadLabels||{},fileSize,transferAction,
    tabId=>action('tabs/select',{tabId}).catch(error=>reportError(error.message)));
}
window.atmaShowDownload=async fileID=>{
  await setPanel('files');
  if(fileID&&panel==='files')await showFile(fileID);
};
async function renderFiles(preserveSearch=false){
  if(preserveSearch!==true)fileViewGeneration++;
  const search=preserveSearch===true?$('file-search')?.value??'':'';
  $('sheet-content').classList.remove('cookie-browser');
  if(filePreviewUrl){URL.revokeObjectURL(filePreviewUrl);filePreviewUrl=null;}
  $('sheet-content').innerHTML=`<div id="file-list" class="file-list"><p class="files-empty">Загрузка…</p></div><div class="files-tools"><label class="model-search downloads-search" data-press-input>${icon('search')}<input id="file-search" placeholder="Поиск файлов" aria-label="Поиск файлов"></label><button id="files-refresh" aria-label="Обновить список файлов">${icon('refresh')}</button></div>`;
  const fileList=$('file-list');
  const transfers=document.createElement('section');transfers.id='download-transfers';
  fileList.before(transfers);paintDownloadTransfers();
  $('file-search').value=search;
  $('files-refresh').addEventListener('click',renderFiles);
  const savedHeading=$('sheet-saved-heading');
  savedHeading.hidden=true;
  savedHeading.textContent=state?.downloadLabels?.done||'';
  try{
    const {files}=await api('files');if(panel!=='files'||$('file-list')!==fileList)return;
    function list(){
      const filter=$('file-search').value.toLocaleLowerCase(),visible=files.filter(file=>file.name.toLocaleLowerCase().includes(filter));$('file-list').replaceChildren();
      savedHeading.hidden=!visible.length||!savedHeading.textContent;
      if(!visible.length){if(filter||transfers.hidden)$('file-list').innerHTML=`<p class="files-empty">${filter?'Файлы не найдены':'Здесь появятся файлы,<br>которые вы скачаете в ATMA'}</p>`;return;}
      for(const file of visible){
        const button=document.createElement('button');button.className='file-row';button.dataset.file=file.id;
        button.innerHTML=`${fileSymbol(file)}<span class="file-details"><strong data-no-translate>${escape(file.name)}</strong><small>${new Date(file.modified).toLocaleDateString(localization.language)} · ${fileSize(file.size)}</small></span>${icon('right')}`;
        button.addEventListener('click',async()=>{
          button.disabled=true;
          try {
            if(document.body.dataset.runtime==='ios'&&await api('file/open',{fileId:file.id})===true)return;
            if(panel==='files'&&$('file-list')===fileList)await showFile(file.id);
          } catch(error) {
            if(panel==='files'&&$('file-list')===fileList)reportError(error.message);
          } finally {
            button.disabled=false;
          }
        });
        fileList.append(button);
        if(state?.downloadLabels){
          const controls=document.createElement('div');controls.className='saved-actions';
          const retry=state.downloadTasks?.find(task=>task.fileID===file.id&&task.retry);
          if(retry)addFileAction(controls,state.downloadLabels.retry,'refresh',()=>transferAction('retry',retry.id));
          if(document.body.dataset.runtime==='ios'&&state.downloadLabels.saveDestination)
            addFileAction(controls,state.downloadLabels.saveDestination,'folder',()=>showFile(file.id));
          addFileAction(controls,state.downloadLabels.delete,'trash',async()=>{
            if(!window.confirm(state.downloadLabels.deleteQuestion+'\n'+file.name))return;
            await api('file/delete',{fileId:file.id});if(panel==='files'&&$('file-list')===fileList)await renderFiles(true);
          });
          fileList.append(controls);
        }
      }
    }
    $('file-search').addEventListener('input',list);list();
  }catch(error){if(panel==='files'&&$('file-list')===fileList)reportError(error.message);}
}
function addFileAction(root,label,glyph,run){
  const button=document.createElement('button');button.type='button';button.className='saved-action';
  if(glyph==='trash')button.classList.add('saved-action-delete');
  button.innerHTML=`<span class="saved-action-pill">${icon(glyph)}<span>${escape(label)}</span></span>`;
  button.onclick=async()=>{button.disabled=true;try{await run();}catch(error){reportError(error.message);}finally{button.disabled=false;}};
  root.append(button);
}
async function showFile(id){
  const generation=++fileViewGeneration;
  const isCurrent=()=>panel==='files'&&generation===fileViewGeneration;
  try{
    const file=await api('file',{fileId:id});if(!isCurrent())return;
    if(filePreviewUrl){URL.revokeObjectURL(filePreviewUrl);filePreviewUrl=null;}
    $('sheet-content').innerHTML=`<button class="file-back" id="file-back">${icon('left')}Загрузки</button><h2 class="file-title" data-no-translate>${escape(file.name)}</h2><p class="file-meta">${fileSize(file.size)}</p><div id="file-preview" class="file-preview"></div>`;
    $('sheet-saved-heading').hidden=true;
    $('file-back').addEventListener('click',renderFiles);
    if(state?.downloadLabels){
      const labels=state.downloadLabels;
      const source=state.downloadTasks?.find(task=>task.fileID===id&&task.retry);
      if(source)$('file-preview').before(settingButton(labels.retry,'refresh',()=>transferAction('retry',source.id)));
      const remove=settingButton(labels.delete,'trash',async()=>{
        if(!window.confirm(labels.deleteQuestion+'\n'+file.name))return;
        remove.disabled=true;
        try{await api('file/delete',{fileId:id});if(isCurrent())await renderFiles();}
        catch(error){if(isCurrent()){remove.disabled=false;reportError(error.message);}}
      });
      $('file-preview').before(remove);
    }
    if(document.body.dataset.runtime==='ios')$('file-preview').before(
      settingButton('Сохранить в «Файлы»','download',()=>api('file/save-to-files',{fileId:id}).catch(error=>{
        if(isCurrent())reportError(error.message);
      })));
    if(document.body.dataset.runtime==='ios'&&file.canSaveToPhotos){
      const save=settingButton('Сохранить в «Фото»','image',async()=>{
        save.disabled=true;
        try{await api('file/photos',{fileId:id});save.textContent=localization.t('Сохранено в «Фото»');}
        catch(error){save.disabled=false;reportError(localization.t(error.message));}
      });
      $('file-preview').before(save);
    }
    if(file.kind==='text'){const pre=document.createElement('pre');pre.className='file-text';pre.textContent=file.text+(file.truncated?'\n\n'+localization.t('…Файл показан не полностью.'):'');$('file-preview').append(pre);}
    else if(['image','pdf','audio','video'].includes(file.kind)){
      const bytes=Uint8Array.from(atob(file.base64),char=>char.charCodeAt(0));filePreviewUrl=URL.createObjectURL(new Blob([bytes],{type:file.mime}));
      const preview=$('file-preview');
      if(file.kind==='image'){
        const source=filePreviewUrl;
        retryArtwork(preview,()=>decodeArtwork(source,'file-image'),{isCurrent,onReady:image=>{
          image.alt=file.name;preview.append(image);
        }});
      }else{
        const element=document.createElement(file.kind==='pdf'?'iframe':file.kind);
        element.src=filePreviewUrl;element.className=file.kind==='pdf'?'file-pdf':'file-media';
        element.title=file.name;
        if(file.kind!=='pdf'){element.controls=true;element.preload='metadata';}
        preview.append(element);
      }
    }else{$('file-preview').textContent=file.note;}
  }catch(error){if(isCurrent())reportError(error.message);}
}
function settingsPickers(container) {
  for(const select of container.querySelectorAll('select')) {
    select.hidden=true;
    const trigger=document.createElement('button');trigger.type='button';trigger.className='setting-choice';
    const optionLabel=option=>option?.value==='auto'?'Язык устройства':option?.textContent||'';
    trigger.setAttribute('aria-label',select.getAttribute('aria-label'));trigger.setAttribute('aria-haspopup','dialog');
    trigger.dataset.settingPicker=select.id;trigger.disabled=select.disabled;
    const sync=()=>{trigger.innerHTML=`<span>${escape(optionLabel(select.selectedOptions[0]))}</span>${icon('down')}`;};
    sync();select.after(trigger);select.addEventListener('change',sync);
    trigger.addEventListener('click',event=>{
      event.preventDefault();
      container.querySelector('dialog[open]')?.close();
      const dialog=document.createElement('dialog');dialog.className='settings-picker';
      const titleId=`${select.id}-title`;dialog.setAttribute('aria-labelledby',titleId);
      dialog.innerHTML=`<div class="picker-heading"><h2 id="${titleId}">${escape(select.getAttribute('aria-label'))}</h2><button class="sheet-close" aria-label="Закрыть выбор">${icon('close')}</button></div><div class="picker-options"></div>`;
      for(const option of select.options) {
        const button=document.createElement('button');button.type='button';button.dataset.value=option.value;button.disabled=option.disabled;
        button.setAttribute('aria-pressed',String(option.selected));
        button.innerHTML=`<span>${escape(optionLabel(option))}</span>${option.selected?icon('check'):''}`;
        button.addEventListener('click',()=>{select.value=option.value;select.dispatchEvent(new Event('change',{bubbles:true}));dialog.close();});
        dialog.querySelector('.picker-options').append(button);
      }
      dialog.querySelector('.sheet-close').addEventListener('click',()=>dialog.close());
      dialog.addEventListener('close',()=>{dialog.remove();if(trigger.isConnected)trigger.focus({preventScroll:true});});
      dialog.addEventListener('click',event=>{
        if(event.target!==dialog)return;
        const r=dialog.getBoundingClientRect();
        if(event.clientX<r.left||event.clientX>r.right||event.clientY<r.top||event.clientY>r.bottom)dialog.close();
      });
      dialog.addEventListener('keydown',event=>{
        if(event.key==='Escape'){event.stopPropagation();return;}
        if(!['ArrowDown','ArrowUp'].includes(event.key))return;
        const choices=[...dialog.querySelectorAll('.picker-options button:not(:disabled)')],index=choices.indexOf(document.activeElement);
        event.preventDefault();choices[(index+(event.key==='ArrowDown'?1:-1)+choices.length)%choices.length]?.focus({preventScroll:true});
      });
      select.parentElement.append(dialog);dialog.showModal();
      dialog.querySelector('[aria-pressed="true"]')?.focus({preventScroll:true});
    });
  }
}
function renderPrivateDevices(){
  const root=$('sheet-content');
  if(!state?.privateBrowsing){root.textContent='Выбор устройства доступен только в инкогнито.';return;}
  root.replaceChildren();
  const search=document.createElement('input');search.id='private-device-filter';search.className='private-device-filter';search.placeholder='Найти устройство';search.setAttribute('aria-label','Найти устройство');
  const list=document.createElement('div');list.className='model-list';list.id='private-devices';
  const separate=document.createElement('input');separate.type='checkbox';
  const session=document.createElement('label');session.className='private-session-choice';
  session.append(separate,localization.t('Открыть в отдельном сеансе'));
  const note=document.createElement('p');note.className='sheet-note';
  note.textContent=localization.t('Отдельный сеанс открывает сайты без входов из других вкладок. Открытая страница остаётся в своей вкладке.');
  root.append(search,session,list,note);
  const render=()=>{
    list.replaceChildren();
    const needle=search.value.trim().toLocaleLowerCase();
    for(const profile of profiles.filter(item=>String(item.name||'').toLocaleLowerCase().includes(needle))){
      const button=document.createElement('button');button.className='model-row';button.dataset.profile=profile.id;
      button.classList.toggle('selected',profile.id===state.profileId);
      button.setAttribute('aria-pressed',String(profile.id===state.profileId));
      button.innerHTML=`<span class="model-symbol">${icon(profile.family==='Компьютер'?'computer':profile.family==='iPad'?'tablet':'phone')}</span><span class="model-name">${escape(profile.name)}</span>${profile.id===state.profileId?`<span class="model-check">${icon('check')}</span>`:''}`;
      button.addEventListener('click',async()=>{
        if(busy)return;busy=true;button.disabled=true;
        try{await action('private-device',{profileId:profile.id,separateSession:separate.checked});await setPanel(null);}
        catch(error){reportError(error.message);}finally{busy=false;button.disabled=false;}
      });
      list.append(button);
    }
  };
  search.addEventListener('input',render);render();
}
function renderSettings() {
  const root=$('sheet-content');
  function group() {
    const card=document.createElement('div');
    card.className='setting-card';
    root.append(card);
    return card;
  }
  function row(card,id,label,glyph,handler) {
    const button=settingButton(label,glyph,handler);
    button.id=id;
    card.append(button);
  }
  const main=group();
  row(main,'settings-new-tab','Новая вкладка','plus',newBrowserTab);
  row(main,'open-appearance','Оформление','image',()=>setPanel('appearance'));
  const search=document.createElement('div');search.className='setting-row';
  search.innerHTML=`${icon('search')}<span>Поисковая система</span><select id="search-engine" aria-label="Поисковая система"><option value="google">Google</option><option value="yandex">Яндекс</option><option value="bing">Bing</option><option value="duckduckgo">DuckDuckGo</option></select>`;
  const picker=search.querySelector('select');picker.value=searchEngine;
  picker.addEventListener('change',async()=>{
    const chosen=picker.value;
    try{
      await action('preferences',{searchEngine:chosen});
      searchEngine=chosen;
      if(document.body.dataset.runtime==='preview')localStorage.setItem('atma-preview-search',chosen);
    }catch{if(picker.isConnected)renderPanel();}
  });
  main.append(search);
  if(document.body.dataset.runtime==='ios'&&!state?.privateDesktop&&!state?.privateBrowsing){
    row(main,'open-atma-account','Аккаунт','lock',async()=>{
      try{await api('atma-account/open',{language:localization.language});}
      catch(error){reportError(error.message);}
    });
  }
  row(main,'settings-edit',editing?'Завершить редактирование':'Редактировать','edit',async()=>{
    if(document.body.dataset.surface==='home')await setPanel(null);
    else {
      try{await action('home');}catch{return;}
      showDesktopAfterNavigation(state.activeTabId);
    }
    setEditing(!editing);
  });

  const privacy=group();
  row(privacy,'open-incognito','Инкогнито','incognito',newIncognitoTab);
  if(state?.privateBrowsing)row(privacy,'open-private-device','Устройство инкогнито','phone',()=>setPanel('private-device'));
  row(privacy,'open-private-desktop','Приватный стол','lock',requestVault);

  const data=group();
  row(data,'open-history','История','history',openBrowserHistory);
  row(data,'open-downloads','Загрузки','download',()=>setPanel('files'));
  row(data,'open-notifications','Уведомления','bell',()=>setPanel('notifications'));
  if(pendingBadgeChoices().length)$('open-notifications').classList.add('has-badge-choice');
  if(document.body.dataset.runtime==='ios'&&state?.mode==='browse'&&/^https?:\/\//i.test(state.url??'')){
    data.append(settingButton(state?.canDownloadPDF?'Скачать PDF':'Скачать по этому адресу','download',async()=>{
      try{await api('download-current');if(panel==='settings')await setPanel(null);}
      catch(error){reportError(error.message);}
    }));
  }
  row(data,'open-cookies-settings','Куки и данные сайтов','globe',()=>setPanel('cookies'));
  if (state?.mode === 'browse' && state.capabilities?.pageTranslation) {
    const label = state.translationStatus === 'translated' ? 'Показать оригинал' : 'Перевести страницу';
    const translation = settingButton(label, 'globe', () => action('translation/toggle').catch(() => {}));
    translation.disabled = state.loading || state.translationStatus === 'translating';
    data.append(translation);
  }

  const info=group();
  row(info,'open-support','Поддержка','info',()=>setPanel('support'));
  const language=document.createElement('div');language.className='setting-row';
  language.innerHTML=`${icon('globe')}<span>Язык</span><select id="interface-language" aria-label="Язык">${interfaceLanguageOptions}</select>`;
  bindInterfaceLanguage(language.querySelector('select'));
  info.append(language);
  row(info,'open-about',window.webkit?.messageHandlers?.atma?'О браузере':'О предпросмотре','info',()=>setPanel('about'));
  row(info,'open-privacy','Политика конфиденциальности','lock',()=>setPanel('privacy'));
  settingsPickers(root);
}
function pendingBadgeChoices(){
  if(state?.privateBrowsing||state?.privateDesktop||!state?.capabilities?.messageBadges||!getMessagePreferences().shortcuts)return [];
  return legacyMessageProviders(apps).filter(provider=>localStorage.getItem('atma-badge-offer-'+provider)!=='dismissed');
}
async function setSiteBadges(providers,enabled){
  if(state?.privateBrowsing||state?.privateDesktop)return;
  const current=flattenApps(apps).filter(item=>item.type!=='system'&&providers.includes(messageProvider(item.url)));
  const before=current.map(item=>[item.messageNotifications,item.messageNotificationsChoice]);
  for(const item of current){item.messageNotifications=enabled;item.messageNotificationsChoice=true;}
  try{
    await saveApps('public',{layoutChanged:false,render:false});
  }catch(error){
    current.forEach((item,index)=>{[item.messageNotifications,item.messageNotificationsChoice]=before[index];});
    throw error;
  }
  messageContext++;
  for(const provider of providers)delete messageReadings[provider];
  if(!enabled)paintMessageCounts(Object.fromEntries(Object.entries(messageCounts).filter(([provider])=>!providers.includes(provider))));
  paintShortcutCounts();
  paintMessageStatuses();
}
function renderBadgeOffer(card,status){
  $('badge-offer')?.remove();
  const providers=pendingBadgeChoices();
  if(!providers.length)return;
  const offer=document.createElement('div');offer.id='badge-offer';offer.className='setting-card';
  const prompt=document.createElement('span');
  const names=providers.map(provider=>localization.t(provider==='avito'?'Авито':'ВКонтакте'));
  const sites=Intl.ListFormat?new Intl.ListFormat(document.documentElement.lang||'ru').format(names):names.join(', ');
  prompt.textContent=localization.t('Включить счётчики для {sites}?',{sites});
  const accept=document.createElement('button'),dismiss=document.createElement('button');
  accept.textContent=localization.t('Включить');
  dismiss.innerHTML=icon('close');dismiss.setAttribute('aria-label',localization.t('Закрыть'));
  accept.addEventListener('click',async()=>{
    if(providers.join(',')!==pendingBadgeChoices().join(','))return;
    try{
      await setSiteBadges(providers,true);
      if(panel==='notifications')renderPanel();
    }catch{status.textContent='Не удалось сохранить настройку.';}
  });
  dismiss.addEventListener('click',()=>{
    for(const provider of providers)localStorage.setItem('atma-badge-offer-'+provider,'dismissed');
    offer.remove();
  });
  offer.append(prompt,accept,dismiss);card.before(offer);
}
function renderNotificationSettings() {
  const root=$('sheet-content');
  const card=document.createElement('div');card.className='setting-card notification-settings';
  const status=document.createElement('p');status.className='sheet-note notification-status';status.setAttribute('role','status');
  const nativeAvailable=state?.capabilities?.messageNotifications===true;
  const controls=new Map();
  for(const [key,label] of [['shortcuts','Счётчики на ярлыках'],['appIcon','Общий счётчик на иконке ATMA'],['alerts','Уведомлять о новых сообщениях']]){
    const row=document.createElement('label');row.className='setting-row notification-switch';
    const text=document.createElement('span');text.textContent=label;
    const toggle=document.createElement('input');toggle.type='checkbox';toggle.setAttribute('role','switch');
    row.append(text,toggle);card.append(row);controls.set(key,toggle);
  }
  function refresh(busy=false){
    const preferences=getMessagePreferences();
    for(const [key,toggle] of controls){
      toggle.checked=preferences[key];
      toggle.disabled=busy||(key!=='shortcuts'&&!nativeAvailable);
    }
  }
  for(const [key,toggle] of controls){
    toggle.addEventListener('change',async()=>{
      const requested=toggle.checked;
      refresh(true);toggle.checked=requested;status.textContent='';
      try{
        if(!await setMessagePreference(key,requested)){
          status.textContent=key==='shortcuts'||!requested?'Не удалось сохранить настройку.':'Разрешите уведомления ATMA в настройках iOS и повторите попытку.';
        }
      }catch{
        status.textContent='Не удалось сохранить настройку.';
      }finally{
        refresh();
        if(card.isConnected){renderBadgeOffer(card,status);paintMessageStatuses();}
      }
    });
  }
  const note=document.createElement('p');note.className='sheet-note';
  note.textContent='Счётчики обновляются, пока ATMA открыт и сайт показывает число сообщений. После сворачивания на иконке остаётся последнее полученное число. ATMA не читает переписку.';
  const perSite=document.createElement('p');perSite.className='sheet-note';
  perSite.textContent='Счётчики по сайтам';
  root.append(appearanceBack('Настройки','settings'),card,status,note);
  renderBadgeOffer(card,status);
  // Include previously pinned shortcuts, whose old quick-add default was off.
  if(!state?.privateDesktop&&!state?.privateBrowsing){
    const sites=document.createElement('div');sites.className='setting-card notification-sites';
    const shortcutsFor=provider=>flattenApps(apps).filter(app=>app.type!=='system'&&messageProvider(app.url)===provider);
    for(const [provider,name] of [['vk','ВКонтакте'],['avito','Авито']]){
      const shortcuts=shortcutsFor(provider);
      if(!shortcuts.length)continue;
      const row=document.createElement('label');row.className='setting-row notification-switch';
      const text=document.createElement('span');text.textContent=localization.t(name);
      const detail=document.createElement('small');detail.dataset.messageSite=provider;detail.dataset.noTranslate='';
      text.append(detail);
      const toggle=document.createElement('input');toggle.type='checkbox';toggle.setAttribute('role','switch');
      toggle.checked=shortcuts.some(messagesEnabled);
      toggle.addEventListener('change',async()=>{
        if(state?.privateDesktop||state?.privateBrowsing)return;
        try{
          await setSiteBadges([provider],toggle.checked);
          renderBadgeOffer(card,status);
        }catch{
          toggle.checked=shortcutsFor(provider).some(messagesEnabled);
          status.textContent='Не удалось сохранить настройку.';
        }
      });
      row.append(text,toggle);sites.append(row);
    }
    if(sites.childElementCount)root.append(perSite,sites);
  }
  if(!nativeAvailable){
    const unavailable=document.createElement('p');unavailable.className='sheet-note';
    unavailable.textContent='Уведомления и счётчик на иконке ATMA недоступны в этой версии.';
    status.after(unavailable);
  }
  refresh();
  paintMessageStatuses();
  scheduleMessageBadgePoll();
  root.scrollTop=0;
}
function setWallpaperImage(target,source) {
  const current=target.querySelector('.wallpaper-image');
  if(!source){current?.remove();return;}
  if(current?.dataset.source===source)return;
  const image=new Image();
  image.alt='';
  image.draggable=false;
  image.className='wallpaper-image';
  image.dataset.source=source;
  current?.remove();
  target.prepend(image);
  image.src=source;
  watchLocalArtwork(image);
}
function applyWallpaper() {
  const choice = wallpaperForTheme(wallpaper, document.body.dataset.theme);
  const image = wallpaper === 'custom' ? customWallpaperURL : choice?.image;
  document.body.dataset.wallpaper = wallpaper;
  document.body.dataset.wallpaperTone = choice?.tone ?? '';
  setWallpaperImage(document.querySelector('.wallpaper'),image);
}
function useWallpaper(name) {
  localStorage.setItem(wallpaperKey, name);
  wallpaper = name;
  applyWallpaper();
  if (panel === 'wallpaper') renderWallpapers();
}
function renderWallpapers() {
  $('sheet-content').replaceChildren();
  const list = document.createElement('div'); list.className = 'wallpapers';
  for (const {id, label} of WALLPAPERS) {
    const preview = wallpaperForTheme(id, document.body.dataset.theme);
    const button = document.createElement('button');
    const title = document.createElement('span');
    title.textContent = label;
    button.className = 'wallpaper-choice';
    button.classList.toggle('selected', wallpaper === id);
    button.setAttribute('aria-pressed', String(wallpaper === id));
    button.dataset.wallpaper = id;
    button.dataset.tone = preview?.tone ?? '';
    setWallpaperImage(button,preview?.image);
    button.append(title);
    button.addEventListener('click', () => useWallpaper(id));
    list.append(button);
  }
  $('sheet-content').append(appearanceBack('Оформление','appearance'),list, settingButton('Выбрать фото', 'image', () => $('wallpaper-file').click()));
}
function wallpaperDB() { return new Promise((resolve, reject) => { const request = indexedDB.open('atma-preview-ui', 1); request.onupgradeneeded = () => request.result.createObjectStore('preferences'); request.onsuccess = () => resolve(request.result); request.onerror = () => reject(request.error); }); }
$('wallpaper-file').addEventListener('change', async event => {
  const file = event.target.files[0]; if (!file) return;
  if (!file.type.startsWith('image/')) return reportError('Выберите изображение');
  try {
    const db = await wallpaperDB(); const transaction = db.transaction('preferences', 'readwrite');
    transaction.objectStore('preferences').put(file, 'wallpaper');
    await new Promise((resolve, reject) => { transaction.oncomplete = resolve; transaction.onerror = () => reject(transaction.error); }); db.close();
    if (customWallpaperURL) URL.revokeObjectURL(customWallpaperURL);
    customWallpaperURL = URL.createObjectURL(file);
    useWallpaper('custom'); await setPanel(null);
  } catch { reportError('Не удалось сохранить обои'); }
});
function openAddShortcut() {
  if(panel==='folder'){
    const target=findEntry(poolFor(folderScope),openFolderId)?.entry;
    if(!isFolder(target))return;
    if(target.children.length>=MAX_FOLDER_SHORTCUTS)return reportError('В папке уже 45 ярлыков');
    editorFolder=folderEditorDestination();
  }else editorFolder=null;
  editorScope=editorFolder?.scope||shortcutDestination();
  if(editorScope==='private'&&!vaultKey){
    pendingVaultAdd=true;
    return requestVault();
  }
  return setPanel('add',{immediate:Boolean(editorFolder)});
}
function renderAppForm(app,field) {
  const editorPanel=panel,version=++appEditorVersion;
  const scope=editorScope,key=vaultKey;
  const destination=editorFolder;
  const submitLabel=app?(field==='icon'?'Установить':'Сохранить'):destination?'Добавить ярлык':scope==='private'?'Добавить на приватный стол':'Добавить на рабочий стол';
  const selectedIcon=normalizeShortcutIconStyle(app?.iconStyle);
  const initialPhoto=shortcutPhotoSource(app?.iconPhoto);
  const siteArtwork=brand({...app,id:app?.id||'site-preview',name:app?.name||'Сайт',iconStyle:'site'},true);
  const [siteIcon,...templates]=SHORTCUT_ICON_CHOICES;
  const options=[siteIcon,{id:'photo',label:'Своё фото'},...templates];
  const optionMarkup=options.map(({id,label})=>{
    const artwork=id==='site'?siteArtwork:id==='photo'?icon('image'):shortcutIconArtwork(id);
    return `<label class="shortcut-icon-option">
      <input type="radio" name="iconStyle" value="${id}" ${(id===selectedIcon||id==='site'&&selectedIcon==='photo'&&!initialPhoto)?'checked':''}>
      <span class="shortcut-icon-art">${artwork}</span><span>${label}</span></label>`;
  }).join('');
  const iconChoices=`<fieldset class="shortcut-icon-picker"><legend>Иконка ярлыка</legend><div class="shortcut-icon-options">${optionMarkup}</div><div class="shortcut-photo-editor"></div></fieldset>`;
  const messageChoice=`<label class="message-choice" id="message-choice" hidden><input type="checkbox" name="messageNotifications" ${!app||messagesEnabled(app)?'checked':''}><span><strong>Счётчик сообщений</strong><small>Появится, пока ATMA открыт и сайт показывает число у сообщений. Текст переписки не передаётся.</small></span></label>`;
  $('sheet-content').innerHTML = `<form id="app-form"${field==='icon'?' class="shortcut-icon-form"':''}><label class="field">Название<input name="name" aria-label="Название приложения" maxlength="36" placeholder="Например, мой банк" value="${escape(app?.name || '')}" required></label><label class="field">Адрес сайта<input name="url" aria-label="Адрес приложения" placeholder="https://example.com" value="${escape(app?.url || '')}" required autocomplete="off"></label>${iconChoices}${messageChoice}<button class="primary-button" type="submit">${submitLabel}</button></form>`;
  const urlInput=$('app-form').elements.namedItem('url'),messageToggle=$('app-form').elements.namedItem('messageNotifications');
  const gallery=$('app-form').querySelector('.shortcut-icon-picker');
  const photoRadio=gallery.querySelector('[value=photo]');
  const photoEditorRegion=gallery.querySelector('.shortcut-photo-editor');
  const photoEditor=field==='name'?null:createShortcutPhotoEditor(photoEditorRegion,{
    initialPhoto,translate:localization.t,onError:reportError,
    onChange:()=>{
      reportError('');
    }
  });
  gallery.addEventListener('change',event=>{
    if(field==='icon'&&event.target===photoRadio)$('sheet-content').scrollTop=0;
  });
  let previousMessageProvider=app?messageProvider(app.url):null;
  const updateMessageChoice=()=>{const raw=urlInput.value.trim(),value=/^[a-z][\w+.-]*:/i.test(raw)?raw:`https://${raw}`;const provider=messageProvider(value),supported=scope==='public'&&Boolean(provider);$('message-choice').hidden=!supported;messageToggle.disabled=!supported;if(supported&&provider!==previousMessageProvider){messageToggle.checked=defaultMessageNotifications(poolFor(scope),value);previousMessageProvider=provider;}};
  urlInput.addEventListener('input',updateMessageChoice);updateMessageChoice();
  $('app-form').addEventListener('submit', async event => {
    event.preventDefault(); reportError(''); const form = new FormData(event.currentTarget); let url;
    const iconStyle=normalizeShortcutIconStyle(form.get('iconStyle'));
    const iconPhoto=field!=='name'&&iconStyle==='photo'?shortcutPhotoSource(photoEditor.photo()):'';
    if(field!=='name'&&iconStyle==='photo'&&!iconPhoto)return reportError('Выберите изображение');
    if(app&&field){
      if(panel!==editorPanel||version!==appEditorVersion||scope==='private'&&(!vaultKey||vaultKey!==key))return;
      const found=findEntry(poolFor(scope),app.id);
      if(!found)return;
      const name=String(form.get('name')).trim();
      if(field==='name'&&!name)return reportError('Введите название приложения');
      const button=event.currentTarget.querySelector('[type="submit"]');
      if(button.disabled)return;
      button.disabled=true;
      const updated=field==='name'?{...found.entry,name}:{...found.entry,iconStyle,iconPhoto};
      if(field==='icon'&&!iconPhoto)delete updated.iconPhoto;
      found.list[found.index]=updated;
      try{
        await saveApps(scope,{layoutChanged:false});
        if(panel===editorPanel&&version===appEditorVersion)await setPanel(null);
      }catch(error){
        if(found.list[found.index]===updated)found.list[found.index]=found.entry;
        renderApps();
        reportError(error.message);
      }finally{button.disabled=false;}
      return;
    }
    try { const raw = String(form.get('url')).trim(); url = new URL(/^[a-z][\w+.-]*:/i.test(raw) ? raw : `https://${raw}`); if (!['http:', 'https:'].includes(url.protocol) || url.username || url.password) throw new Error(); }
    catch { return reportError('Введите корректный адрес http или https'); }
    const name=String(form.get('name')).trim();if(!name)return reportError('Введите название приложения');
    const submit=event.currentTarget.querySelector?.('[type="submit"]');
    if(submit?.disabled)return;if(submit){submit.disabled=true;submit.textContent='Сохраняю…';}
    const sameURL=app?.url===url.href;
    const stockArtwork=sameURL&&bundledShortcutArtwork(app);
    const iconUrl=iconStyle==='site'&&!stockArtwork?await resolveShortcutIcon({url:url.href,iconUrl:sameURL?app.iconUrl:''}):sameURL?app.iconUrl||'':'';
    if(panel!==editorPanel||version!==appEditorVersion||scope==='private'&&(!vaultKey||vaultKey!==key))return;
    const entry = { ...app, iconUrl, iconStyle, id: app?.id || `custom-${crypto.randomUUID()}`, name, url: url.href, color: app?.color || '#337b96', custom: Boolean(app?.custom||!app||!sameURL), messageNotifications: scope==='public'&&Boolean(messageProvider(url.href)&&form.get('messageNotifications')), messageNotificationsChoice:true };
    if(iconPhoto)entry.iconPhoto=iconPhoto;else delete entry.iconPhoto;
    delete entry.profileId;
    if (!entry.name) return;
    const pool=poolFor(scope);
    try {
      if(app){
        const found=findEntry(pool,app.id);
        if(found)found.list.splice(found.index,1,{...entry,slots:app.slots});
        await saveApps(scope,{layoutChanged:false});
      }else if(destination){
        const target=findEntry(pool,destination.id)?.entry;
        if(!isFolder(target)||target.children.length>=MAX_FOLDER_SHORTCUTS)throw new Error(localization.t('Не удалось добавить ярлык в папку'));
        target.children.push(entry);
        try{await saveApps(scope,{layoutChanged:false});}
        catch(error){target.children=target.children.filter(child=>child.id!==entry.id);renderApps();throw error;}
        destination.page=Math.floor((target.children.length-1)/FOLDER_PAGE_SIZE);
      }else await updatePool(scope,[...pool,entry]);
      if(panel===editorPanel&&version===appEditorVersion)await setPanel(null);
    }catch(error){reportError(error.message);}finally{if(submit){submit.disabled=false;submit.textContent=submitLabel;}}
  });
  if(!app)return;
  if(field){
    const form=$('app-form');
    for(const control of form.querySelectorAll('.field,.shortcut-icon-picker,.message-choice')){
      control.hidden=field==='name'?!control.contains(form.elements.name):!control.matches('.shortcut-icon-picker');
    }
    $('sheet-title').textContent=localization.t(field==='name'?'Переименовать':'Сменить иконку');
    if(field==='name'){form.elements.name.focus();form.elements.name.select();}
    return;
  }
  let pressedMove=false;
  const moveButton=settingButton(scope==='private'?'Вернуть на обычную страницу':'Перенести на закрытую страницу','lock',async event=>{
    // A touch released on the desktop can also produce a click after the editor opens.
    if(event.detail>0&&!pressedMove)return;
    pressedMove=false;
    if(panel!==editorPanel||version!==appEditorVersion||!findEntry(poolFor(scope),app.id))return;
    moveButton.disabled=true;
    try{
      if(scope==='private'){
        if(!vaultKey||vaultKey!==key)return;
        await updatePool('public',[...apps,detachFromLayout(app)]);
        await updatePool('private',removeEntry(vaultApps,app.id));
        await setPanel(null,{restoreFolder:false});
      }else{
        pendingVaultMove=app.id;
        if(vaultKey)await finishVaultUnlock();
        else await requestVault();
      }
    }catch(error){reportError(error.message);}finally{moveButton.disabled=false;}
  });
  moveButton.addEventListener('pointerdown',()=>{pressedMove=true;});
  moveButton.addEventListener('pointercancel',()=>{pressedMove=false;});
  $('sheet-content').append(moveButton);
}
function folderEditorDestination(){
  if(panel!=='folder')return null;
  const pages=$('folder-pages');
  return {id:openFolderId,scope:folderScope,page:Math.round((pages?.scrollLeft||0)/(pages?.clientWidth||1))};
}
async function openAppEditor(app,scope='public',field) {
  editorScope=scope;
  editorFolder=folderEditorDestination();
  // Focus the rename field during the user's tap so iOS can present the keyboard.
  await setPanel('edit',{immediate:Boolean(editorFolder),onRendered:()=>{
    if(scope!=='private'||vaultKey)renderAppForm(app,field);
  }});
}
async function requestVault() {
  if(panel==='pin'&&(pinBusy||pinSetup==='biometry'))return;
  if(vaultKey){
    try{await finishVaultUnlock();}catch(error){reportError(error.message);}
    return;
  }
  pinDigits='';firstPin=null;enableBiometryAfterPIN=false;
  const unavailable={available:false,kind:'none'};
  biometricStatus=unavailable;
  pinSetup=!vaultRecord?'choice':vaultRecord.biometric&&vaultRecord.vaultId?'biometry':'unlock';
  const epoch=++pinEpoch,openPanel=setPanel('pin');
  const status=await api('vault/biometry/status').catch(()=>unavailable);
  await openPanel;
  if(epoch!==pinEpoch||panel!=='pin')return;
  biometricStatus=status;
  if(pinSetup==='biometry'){
    if(status.available)return unlockWithBiometry();
    pinSetup='unlock';
  }
  renderPIN();
  if(vaultRecord?.auth==='biometric'&&!status.available)reportError('Не удалось подтвердить вход на устройстве');
}
const biometricName=()=>localization.t(biometricStatus.kind==='touchID'?'Touch ID или код устройства':
  biometricStatus.kind==='faceID'?'Face ID или код устройства':'Код устройства');
function renderPIN() {
  $('sheet-title').textContent='Приватный стол';
  const creating=!vaultRecord,biometricOnly=vaultRecord?.auth==='biometric';
  const artwork=`<div class="pin-lock">${brand({id:'atma-private-desktop'})}</div>`;
  const biometricText=key=>escape(localization.t(key,{method:biometricName()}));
  if(pinSetup==='biometry'){
    $('sheet-content').innerHTML=`${artwork}<h2>Приватный стол</h2><p class="pin-subtitle" role="status">Подтверждение на устройстве…</p><div class="vault-choices"><button data-pin="cancel" ${pinBusy?'disabled':''}>Отмена</button></div>`;
    document.querySelector('[data-pin="cancel"]').addEventListener('click',()=>pinKey('cancel'));
    return;
  }
  if(creating&&pinSetup==='choice'){
    $('sheet-content').innerHTML=`${artwork}<h2>Приватный стол</h2><p class="pin-subtitle">Выберите способ входа</p><div class="vault-choices"><button data-vault-choice="pin" ${pinBusy?'disabled':''}>Код из 6 цифр</button>${biometricStatus.available?`<button data-vault-choice="biometric" ${pinBusy?'disabled':''}>${biometricName()}</button><button data-vault-choice="both" ${pinBusy?'disabled':''}>${biometricText('Код и {method}')}</button>`:''}<button data-vault-choice="cancel" ${pinBusy?'disabled':''}>Отмена</button></div><p class="pin-note">Ключ приватного стола с системной защитой привязан к этому устройству.</p>`;
    for(const button of document.querySelectorAll('[data-vault-choice]'))button.addEventListener('click',()=>{
      if(pinBusy)return;
      const choice=button.dataset.vaultChoice;
      if(choice==='cancel'){setPanel(null);return;}
      if(choice==='biometric'){createBiometricVault();return;}
      pinSetup=choice;renderPIN();
    });
    return;
  }
  if(biometricOnly){
    $('sheet-content').innerHTML=`${artwork}<h2>Приватный стол</h2><p class="pin-subtitle">${biometricText('Вход через {method}')}</p><div class="vault-choices"><button data-vault-biometry ${!biometricStatus.available||pinBusy?'disabled':''}>${biometricText('Открыть через {method}')}</button><button data-pin="cancel">Отмена</button></div><p class="pin-note">При отключении кода устройства защищённый ключ станет недоступен.</p>`;
  }else{
    const title=creating?(firstPin?'Повторите код':'Придумайте код'):'Введите код';
    $('sheet-content').innerHTML=`${artwork}<h2>${title}</h2><p class="pin-subtitle">6 цифр для приватного стола</p><div class="pin-dots" aria-label="Введено ${pinDigits.length} из 6 цифр">${Array.from({length:6},(_,i)=>`<i class="${i<pinDigits.length?'filled':''}"></i>`).join('')}</div><div class="pin-keypad">${['1','2','3','4','5','6','7','8','9','cancel','0','back'].map(digit=>`<button data-pin="${digit}" ${pinBusy?'disabled':''} class="${digit.length>1?'pin-small':''}">${digit==='cancel'?'Отмена':digit==='back'?'⌫':digit}</button>`).join('')}</div>${!creating&&vaultRecord?.biometric&&biometricStatus.available?`<button class="vault-biometry-link" data-vault-biometry>${biometricText('Открыть через {method}')}</button>`:''}${!creating&&!vaultRecord?.biometric&&biometricStatus.available?`<label class="vault-biometry-optin"><input type="checkbox" id="vault-enable-biometry" ${enableBiometryAfterPIN?'checked':''}> ${biometricText('Включить {method} после ввода кода')}</label>`:''}<p class="pin-note">${creating?'Код нельзя восстановить. ':''}Входы на сайты хранятся отдельно в браузере.</p>`;
  }
  for(const button of document.querySelectorAll('[data-pin]'))button.addEventListener('click',()=>pinKey(button.dataset.pin));
  document.querySelector('[data-vault-biometry]')?.addEventListener('click',unlockWithBiometry);
  document.getElementById('vault-enable-biometry')?.addEventListener('change',event=>{enableBiometryAfterPIN=event.target.checked;});
}
function pinKey(value) {
  if(pinBusy)return;
  if(value==='cancel'){setPanel(null);return;}
  if(pinSetup==='choice'||pinSetup==='biometry'||vaultRecord?.auth==='biometric')return;
  if(value==='back')pinDigits=pinDigits.slice(0,-1);
  else if(/^\d$/.test(value)&&pinDigits.length<6)pinDigits+=value;
  renderPIN();if(pinDigits.length===6)submitPIN();
}
async function submitPIN() {
  const epoch=pinEpoch,pin=pinDigits;pinBusy=true;renderPIN();
  try {
    let throttle;try{throttle=JSON.parse(localStorage.getItem('atma-preview-vault-throttle'))}catch{}
    if(throttle?.until>Date.now())throw new Error(`Повторите через ${Math.ceil((throttle.until-Date.now())/1000)} сек.`);
    if(!vaultRecord) {
      if(!firstPin){firstPin=pin;pinDigits='';pinBusy=false;renderPIN();return;}
      if(pin!==firstPin){firstPin=null;throw new Error('Коды не совпали. Придумайте код ещё раз');}
      const created=await createVault(pin,[]);if(epoch!==pinEpoch)return;
      if(pinSetup==='both'){
        const vaultId=crypto.randomUUID(),secret=await pinVaultSecret(pin,created.record);
        await api('vault/biometry/enroll',{vaultId,secret});if(epoch!==pinEpoch)return;
        created.record={...created.record,vaultId,biometric:true};
      }
      localStorage.setItem('atma-preview-vault',JSON.stringify(created.record));vaultRecord=created.record;vaultKey=created.key;vaultApps=[];
    } else {
      await vaultWrite.catch(()=>{});if(epoch!==pinEpoch)return;
      let opened;
      try{opened=await openVault(pin,vaultRecord);}catch {
        if(epoch!==pinEpoch)return;
        const attempts=(throttle?.attempts||0)+1;localStorage.setItem('atma-preview-vault-throttle',JSON.stringify({attempts:attempts>=3?0:attempts,until:attempts>=3?Date.now()+30000:0}));throw new Error(attempts>=3?(vaultRecord.biometric&&biometricStatus.available?'Неверный код. Попробуйте Face ID/Touch ID или подождите 30 сек.':'Слишком много попыток. Подождите 30 сек.'):'Неверный код');
      }
      if(epoch!==pinEpoch)return;vaultKey=opened.key;vaultApps=collapseSingletonFolders(opened.items);
      if(vaultApps.length!==opened.items.length)await saveApps('private',{render:false});
      if(enableBiometryAfterPIN&&biometricStatus.available&&!vaultRecord.biometric){
        const vaultId=crypto.randomUUID(),secret=await pinVaultSecret(pin,vaultRecord);
        try{await api('vault/biometry/enroll',{vaultId,secret});if(epoch!==pinEpoch)return;
          vaultRecord={...vaultRecord,vaultId,biometric:true};localStorage.setItem('atma-preview-vault',JSON.stringify(vaultRecord));
        }catch(error){reportError(error.message);}
      }
    }
    localStorage.removeItem('atma-preview-vault-throttle');pinDigits='';firstPin=null;await finishVaultUnlock();
  } catch(error){if(epoch===pinEpoch){pinDigits='';reportError(error.message);}}
  finally{if(epoch===pinEpoch){pinBusy=false;if(panel==='pin')renderPIN();}}
}
async function createBiometricVault(){
  if(pinBusy||vaultRecord||!biometricStatus.available)return;
  const epoch=pinEpoch;pinBusy=true;renderPIN();
  try{
    const vaultId=crypto.randomUUID(),secret=randomVaultSecret();
    await api('vault/biometry/enroll',{vaultId,secret});if(epoch!==pinEpoch)return;
    const created=await createVaultWithSecret(secret,[],vaultId);if(epoch!==pinEpoch)return;
    localStorage.setItem('atma-preview-vault',JSON.stringify(created.record));
    vaultRecord=created.record;vaultKey=created.key;vaultApps=[];await finishVaultUnlock();
  }catch(error){if(epoch===pinEpoch)reportError(error.message);}
  finally{if(epoch===pinEpoch){pinBusy=false;if(panel==='pin')renderPIN();}}
}
async function unlockWithBiometry(){
  if(pinBusy||!vaultRecord?.biometric||!vaultRecord.vaultId||!biometricStatus.available)return;
  const epoch=pinEpoch;pinSetup='biometry';pinBusy=true;renderPIN();
  try{
    const {secret}=await api('vault/biometry/unlock',{vaultId:vaultRecord.vaultId});if(epoch!==pinEpoch)return;
    await vaultWrite.catch(()=>{});if(epoch!==pinEpoch)return;
    const opened=await openVaultWithSecret(secret,vaultRecord);if(epoch!==pinEpoch)return;
    vaultKey=opened.key;vaultApps=collapseSingletonFolders(opened.items);pinDigits='';firstPin=null;
    if(vaultApps.length!==opened.items.length)await saveApps('private',{render:false});
    localStorage.removeItem('atma-preview-vault-throttle');await finishVaultUnlock();
  }catch{
    if(epoch!==pinEpoch)return;
    pinSetup='unlock';
    reportError('Не удалось подтвердить вход на устройстве');
  }
  finally{if(epoch===pinEpoch){pinBusy=false;if(panel==='pin')renderPIN();}}
}
async function finishVaultUnlock() {
  const key=vaultKey,site=pendingVaultSite;
  if(!findEntry(vaultApps,PRIVATE_INCOGNITO_APP.id)){
    vaultApps=[...vaultApps,{...PRIVATE_INCOGNITO_APP}];
    void saveApps('private',{render:false}).catch(()=>{});
  }
  privateSwipeUntil=0;
  pendingVaultSite=null;
  if(site){
    await setPanel(null);
    if(vaultKey===key)await saveCurrentSite(site);
    return;
  }
  if(pendingVaultMove) {
    const moveId=pendingVaultMove;
    pendingVaultMove=null;
    const found=findEntry(apps,moveId);
    if(found){
      await updatePool('private',[...vaultApps,detachFromLayout(found.entry)]);
      await updatePool('public',removeEntry(freezeSlots(apps,gridMetrics().columns),moveId));
    }
  }
  const showHome=document.body.dataset.surface!=='home';
  await setPanel(null,{keepVaultAction:true});
  if(document.body.dataset.runtime==='ios')await action('desktop/scope',{privateDesktop:true});
  else if(showHome)await action('home');
  if(vaultKey!==key)return;
  chooseDesktopSurface(state.activeTabId);$('address').value='';
  desktopPage=privatePageStart;renderApps();
  if(pendingVaultAdd){pendingVaultAdd=false;editorScope='private';await setPanel('add');}
}
function detachFromLayout(app) {
  const entry=structuredClone(app);
  delete entry.dockSlot;
  entry.slots={};
  return entry;
}
function lockVault() {
  if(!vaultKey)return;
  closeShortcutMenu();
  const wasActive=state?.privateDesktop===true;
  vaultKey=null;vaultApps=[];privateSwipeUntil=0;
  $('lock-private').hidden=true;
  for(const page of $('apps').querySelectorAll('.private-page'))page.remove();
  if($('desktop-dock').dataset.scope==='private')renderDesktopDock('public');
  if($('desktop-focus-dock').dataset.scope==='private'){
    $('desktop-suggested-apps').replaceChildren();
    closeDesktopSearch();
    $('address').value='';
    $('address').dispatchEvent(new Event('input',{bubbles:true}));
  }
  if(gesture?.scope==='private'){
    gesture.viewport?.removeAttribute('data-icon-swipe');
    clearTimeout(gesture.hold);clearTimeout(gesture.hoverTimer);clearTimeout(gesture.pageTimer);clearTimeout(gesture.pageSettleTimer);
    setDesktopGrab(gesture,false);gesture.ghost?.remove();gesture=null;
  }
  if(folderScope==='private'&&$('overlay').classList.contains('folder-drag-exit'))renderPanel();
  if((panel==='folder'&&folderScope==='private')||(panel==='edit'&&editorScope==='private')||(panel==='add'&&editorScope==='private'))setPanel(null,{immediate:true});
  if(wasActive&&document.body.dataset.runtime==='ios'){
    if(panel){panel=null;renderPanel();}
    void action('desktop/scope',{privateDesktop:false}).then(()=>{
      chooseDesktopSurface(state.activeTabId);$('address').value='';renderApps();
    }).catch(()=>{});
  }else renderApps();
}
document.addEventListener('visibilitychange',()=>{if(!document.hidden)resumeArtworkLoads();});
$('lock-private').addEventListener('click',lockVault);
window.addEventListener('storage',event=>{
  if(event.key===APPEARANCE_KEY){appearance=parseAppearance(event.newValue);applyAppearance();renderApps();if(panel==='folder')renderFolder();if(panel==='appearance')updateAppearanceControls();if(panel==='app-icon')renderAppIconPicker();}
  if(event.key==='atma-preview-apps'&&event.newValue&&!gesture){try{apps=JSON.parse(event.newValue);renderApps();updateQuickAdd();}catch{}}
  if(event.key==='atma-preview-vault'){try{vaultRecord=JSON.parse(event.newValue);}catch{}lockVault();pinEpoch++;firstPin=null;pinDigits='';pinBusy=false;if(panel==='pin')renderPIN();}
});
$('address-form').addEventListener('submit', event => {
  event.preventDefault(); const value = $('address').value.trim(); if (!value) return;
  const scope=shortcutDestination(),matching=document.body.dataset.surface==='home'?flattenApps(poolFor(scope)).find(app=>[app.name,appLabel(app)].some(name=>name.toLocaleLowerCase()===value.toLocaleLowerCase())):null;
  document.body.classList.remove('address-submit-hold');
  if(matching){closeDesktopSearch();activate(matching,scope);}else launch(value,scope);
});
function holdSubmitLayout(input,button,className){
  let timer,touchSubmitted=false;
  const release=()=>{
    clearTimeout(timer);touchSubmitted=false;document.body.classList.remove(className);
    document.removeEventListener('click',consumeTouchClick,true);
    document.removeEventListener('pointerdown',release,true);
  };
  const consumeTouchClick=event=>{
    if(!touchSubmitted||event.detail===0)return;
    // The click can be retargeted when native navigation changes the layout
    // before pointerup. Consume the submitted touch even over another button.
    event.preventDefault();event.stopImmediatePropagation();release();
  };
  button.addEventListener('pointerdown',event=>{
    if(document.activeElement!==input)return;
    document.body.classList.add(className);
    clearTimeout(timer);timer=setTimeout(release,1500);
    // The native keyboard can start closing before click and move the whole WebKit viewport.
    // Submit on the touch start while the button is still in its original position.
    if(event.pointerType==='touch'){
      event.preventDefault();touchSubmitted=true;
      document.addEventListener('click',consumeTouchClick,true);
      document.addEventListener('pointerdown',release,true);
      button.form.requestSubmit(button);
    }
  });
  button.addEventListener('touchstart',event=>{if(touchSubmitted&&event.cancelable)event.preventDefault();},{passive:false});
  button.addEventListener('mousedown',event=>{if(document.activeElement===input)event.preventDefault();});
  button.addEventListener('pointercancel',()=>{document.body.classList.remove(className);if(!touchSubmitted)release();});
  button.addEventListener('click',()=>{if(!touchSubmitted)setTimeout(release,0);});
}
holdSubmitLayout($('address'),$('address-go'),'address-submit-hold');
holdSubmitLayout($('incognito-address'),$('incognito-form').querySelector('button[type=submit]'),'incognito-submit-hold');
selectAddressOnFirstTap($('address'), $('address-clear'));
selectAddressOnFirstTap($('incognito-address'), $('incognito-address-clear'));
for (const [inputId, listId] of [['address','address-suggestions'],['incognito-address','incognito-suggestions']]) {
  const input=$(inputId);
  input.addEventListener('input',()=>{delete input.dataset.invalidPastedAddress;setAddressError(input);});
  input.addEventListener('blur',()=>{if(input.hasAttribute('aria-invalid'))setAddressError(input);});
  installAddressPaste(input,()=>{input.dataset.invalidPastedAddress='true';setAddressError(input,'Введите корректный адрес сайта.');});
  document.addEventListener('atma-address-context-change',()=>{delete input.dataset.invalidPastedAddress;setAddressError(input);});
  let editingTabID;
  const reset = installAddressSuggestions($(inputId), $(listId), {
    suggest: value => {
      const entries=state?.privateBrowsing?[]:poolFor(shortcutDestination());
      return addressSuggestions(value,{...state,tabs:workspaceTabs()},flattenApps(entries).filter(app=>app.type!=='system'));
    },
    searchLabel: value => localization.t('Искать «{value}»',{value}),
    select: result => {
      const scope=shortcutDestination();
      if (result.kind === 'tab') selectBrowserTab(result.entry.id);
      else if (result.kind === 'shortcut') launchShortcut(result.entry,scope);
      else launch(result.query,scope,{},input);
    },
    editing: editing => {
      if (editing) editingTabID = state?.activeTabId;
      if (editingTabID && window.webkit?.messageHandlers?.atma) {
        api('address/editing', {tabID:editingTabID, editing}).catch(() => {});
      }
    },
  });
  document.addEventListener('atma-address-context-change', reset);
}
$('incognito-form').addEventListener('submit',async event=>{event.preventDefault();const input=$('incognito-address'),value=input.value.trim();if(!value)return;if(await launch(value,hasPrivateWorkspace()?'private':'public',{webApp:false},input))input.value='';});
$('end-incognito').addEventListener('click',async()=>{try{await action('tabs/private/close');chooseDesktopSurface(state.activeTabId);$('incognito-address').value='';}catch{}});
$('address').addEventListener('input', () => { if (document.body.hasAttribute('data-desktop-search')) renderDesktopQuickAccess(); });
$('settings').addEventListener('click', () => setPanel('settings'));
$('pin-site').addEventListener('click',()=>saveCurrentSite());
$('tabs-button').addEventListener('click',()=>{setEditing(false);if(workspaceTabs().length)setPanel('tabs');else newBrowserTab();});
$('new-tab-button').addEventListener('click',newBrowserTab);
$('desktop-new-tab').innerHTML=icon('plus');
$('desktop-new-tab').addEventListener('click',newBrowserTab);
const desktopDone=$('edit-apps');
let doneTouch;
desktopDone.addEventListener('pointerdown',event=>{
  if(event.isPrimary&&event.pointerType==='touch')doneTouch={id:event.pointerId,x:event.clientX,y:event.clientY};
});
desktopDone.addEventListener('pointerup',event=>{
  if(event.pointerType==='touch'&&event.pointerId===doneTouch?.id&&
      Math.hypot(event.clientX-doneTouch.x,event.clientY-doneTouch.y)<=12)setEditing(false);
  doneTouch=null;
});
desktopDone.addEventListener('pointercancel',()=>{doneTouch=null;});
desktopDone.addEventListener('click',()=>setEditing(false));
let emptyHomeTap=null,emptyHomeHold=null;
const emptyHomeTarget=target=>target instanceof Element&&target.closest('.home')&&!target.closest('.app-item,button,input,select,a,label');
const cancelEmptyHomeHold=()=>{clearTimeout(emptyHomeHold);emptyHomeHold=null;emptyHomeTap=null;};
document.querySelector('.home').addEventListener('pointerdown',event=>{
  cancelEmptyHomeHold();
  if(!event.isPrimary||event.button!==0||panel||gesture||!emptyHomeTarget(event.target))return;
  const press=emptyHomeTap={id:event.pointerId,x:event.clientX,y:event.clientY,wasEditing:editing,held:false};
  if(!editing)emptyHomeHold=setTimeout(()=>{
    if(emptyHomeTap!==press||panel||gesture)return;
    press.held=true;setEditing(true);suppressClickUntil=Date.now()+500;
  },DESKTOP_HOLD_MS);
});
document.addEventListener('pointermove',event=>{
  if(emptyHomeTap&&event.pointerId===emptyHomeTap.id&&Math.hypot(event.clientX-emptyHomeTap.x,event.clientY-emptyHomeTap.y)>7)cancelEmptyHomeHold();
});
document.addEventListener('pointerup',event=>{
  const tap=emptyHomeTap;cancelEmptyHomeHold();
  if(tap&&event.pointerId===tap.id&&tap.wasEditing&&!tap.held&&editing&&!panel&&!gesture&&emptyHomeTarget(event.target)&&Math.hypot(event.clientX-tap.x,event.clientY-tap.y)<=7)setEditing(false);
});
document.addEventListener('pointercancel',cancelEmptyHomeHold);
function showDesktopAfterNavigation(tabId){
  desktopPage=hasPrivateWorkspace()?Math.max(desktopPage,privatePageStart):0;
  chooseDesktopSurface(tabId);
  $('address').value='';
  document.dispatchEvent?.(new Event('atma-address-context-change'));
  renderApps();
  showDesktopPage(desktopPage);
}
$('go-home').addEventListener('click', async () => { try {await action('home');showDesktopAfterNavigation(state.activeTabId);} catch {} });
let privateDeviceTouchOpened=false;
const openPrivateDeviceChooser=()=>{$('incognito-address').blur();setPanel('private-device');};
$('incognito-device').addEventListener('pointerdown',event=>{
  if(event.pointerType!=='touch'||document.activeElement!==$('incognito-address'))return;
  // The keyboard moves this button before a touch click can reach it.
  event.preventDefault();privateDeviceTouchOpened=true;openPrivateDeviceChooser();
  setTimeout(()=>{privateDeviceTouchOpened=false;},500);
});
$('incognito-device').addEventListener('click',event=>{
  if(privateDeviceTouchOpened){event.preventDefault();privateDeviceTouchOpened=false;return;}
  openPrivateDeviceChooser();
});
$('go-back').addEventListener('click', () => action('back').catch(() => {}));
$('go-forward').addEventListener('click', () => action('forward').catch(() => {}));
$('shortcut-domain').addEventListener('click', () => action('shortcut/expand').catch(() => {}));
const tabStartButton = $('go-start');
let tabStartPress, suppressTabStartTap = false;
tabStartButton.addEventListener('pointerdown', event => {
  if (!event.isPrimary || event.button !== 0) return;
  suppressTabStartTap = false;
  const press = {id:event.pointerId, x:event.clientX, y:event.clientY, tabId:state?.activeTabId};
  press.timer = setTimeout(() => {
    if (state?.activeTabId !== press.tabId || state?.mode !== 'browse' || panel || tabStartButton.hidden) return;
    suppressTabStartTap = true;
    setPanel('tab-history');
  }, 1000);
  tabStartPress = press;
  tabStartButton.setPointerCapture(event.pointerId);
});
function endTabStartPress(event) {
  if (tabStartPress?.id !== event.pointerId) return;
  clearTimeout(tabStartPress.timer);
  tabStartPress = null;
}
tabStartButton.addEventListener('pointermove', event => {
  if (tabStartPress?.id !== event.pointerId ||
      Math.hypot(event.clientX - tabStartPress.x, event.clientY - tabStartPress.y) <= 12) return;
  suppressTabStartTap = true;
  endTabStartPress(event);
});
for (const name of ['pointerup', 'pointercancel', 'lostpointercapture']) tabStartButton.addEventListener(name, endTabStartPress);
tabStartButton.addEventListener('contextmenu', event => event.preventDefault());
tabStartButton.addEventListener('click', event => {
  if (suppressTabStartTap && event?.detail !== 0) return;
  if (!panel) return action('tabs/start',{tabId:state?.activeTabId}).catch(() => {});
});
$('refresh').addEventListener('click', () => action(state?.loading===true?'stop-loading':'refresh',{tabId:state?.activeTabId}).catch(() => {}));
$('show-original').addEventListener('click', () => action('translation/toggle').catch(() => reportError('Не удалось запустить перевод страницы')));
$('scrim').addEventListener('click', () => setPanel(null)); $('sheet-close').addEventListener('click', () => setPanel(null));
const downloadsHandle=$('downloads-handle');
let handleDrag=null;
downloadsHandle.addEventListener('pointerdown',event=>{
  if(panel!=='files'||event.button!==0||!event.isPrimary)return;
  handleDrag={id:event.pointerId,y:event.clientY};
  downloadsHandle.setPointerCapture(event.pointerId);
});
downloadsHandle.addEventListener('pointermove',event=>{
  if(handleDrag?.id!==event.pointerId||panel!=='files')return;
  $('sheet').style.translate='0 '+Math.max(0,event.clientY-handleDrag.y)+'px';
});
function endHandleDrag(event){
  if(handleDrag?.id!==event.pointerId)return;
  const distance=event.clientY-handleDrag.y;
  handleDrag=null;$('sheet').style.removeProperty('translate');
  if(panel==='files'&&event.type==='pointerup'&&distance>=48)setPanel(null);
}
for(const name of ['pointerup','pointercancel','lostpointercapture'])downloadsHandle.addEventListener(name,endHandleDrag);
downloadsHandle.addEventListener('click',event=>{if(event.detail===0&&panel==='files')setPanel(null);});
document.addEventListener('keydown', event => {
  if(event.key==='Escape'&&$('shortcut-popup')){closeShortcutMenu();return;}
  if(panel==='pin'&&(/^\d$/.test(event.key)||event.key==='Backspace')){event.preventDefault();pinKey(event.key==='Backspace'?'back':event.key);return;}
  if(event.key==='Escape'){if(panel)setPanel(null);else if(editing)setEditing(false);}
});
window.addEventListener('message', event => { if (event.source === parent && event.data?.type === 'atma-state' && event.data.state.id === context) consume(event.data.state); });
window.atmaShowDesktop=tabId=>{showDesktopAfterNavigation(tabId);};
// Position the side controls from the real caption width. ResizeObserver
// runs before paint and keeps layout reads out of the scroll callback.
new ResizeObserver(([entry])=>{
  const width=entry.borderBoxSize[0].inlineSize;
  if(width>0)$('browser-bar').style.setProperty('--caption-width',width+'px');
}).observe($('shortcut-domain'));
window.atmaToolbarProgress=(progress,revision)=>applyToolbarProgress(progress,revision);
window.addEventListener('atma-native-state',event=>{if(window.webkit?.messageHandlers?.atma)consume(event.detail);});
window.addEventListener('languagechange',()=>{
  if(localization.updateSystem(state?.preferredLanguages||navigator.languages)){
    renderApps();
    if(panel)renderPanel();
    syncPageTranslationLanguage();
  }
});

function syncPageTranslationLanguage() {
  if (window.webkit?.messageHandlers?.atma) {
    return api('translation/language', {language:localization.language,preference:localization.preference}).catch(() => {});
  }
}

async function shellStylesReady() {
  const styles = [...document.querySelectorAll('link[rel="stylesheet"]')];
  const loaded = () => styles.length > 0 && styles.every(link => link.sheet?.cssRules.length > 0);
  // The chrome can paint as soon as its styles exist. Images and wallpaper
  // decoding must not hold up the startup acknowledgement.
  for(let tries=0;tries<12&&!loaded()&&document.readyState!=='complete';tries++){
    await new Promise(resolve=>setTimeout(resolve,50));
  }
  return loaded();
}

const startupAttemptID=query.get('startup');
let startupAcknowledged=false;
async function refreshBrowserState() {
  const version=stateActionVersion;
  let next=await api('state');
  if(version!==stateActionVersion)return;
  if(!state&&next.privateDesktop===true&&!vaultKey&&document.body.dataset.runtime==='ios'){
    next=await api('desktop/scope',{privateDesktop:false});
  }
  if(version!==stateActionVersion)return;
  consume(next);
  if(!startupAttemptID||startupAcknowledged||!window.webkit?.messageHandlers?.atma||!document.body.dataset.mode)return;
  startupAcknowledged=true;
  try{await api('ui/ready',{attemptID:startupAttemptID,stylesReady:await shellStylesReady()});}
  catch(error){startupAcknowledged=false;throw error;}
}

async function start() {
  applyAppearance();
  if (wallpaper === 'custom') {
    const isCurrent=()=>wallpaper==='custom'&&!customWallpaperURL;
    retryArtwork(document.querySelector('.wallpaper'),async ()=>{
      const db=await wallpaperDB();
      try{
        return await new Promise((resolve,reject)=>{
          const request=db.transaction('preferences').objectStore('preferences').get('wallpaper');
          request.onsuccess=()=>resolve(request.result);
          request.onerror=()=>reject(request.error);
        });
      }finally{db.close();}
    },{isCurrent,onReady:photo=>{
      if(!photo)return;
      customWallpaperURL=URL.createObjectURL(photo);applyWallpaper();
    }});
  }
  renderApps();
  try {
    await refreshBrowserState();
    if(document.body.dataset.runtime==='preview')await api('preferences', {searchEngine:savedSearchEngine||'google'});
    else if(state?.searchEngine)searchEngine=state.searchEngine;
    await syncPageTranslationLanguage();
  }
  catch (error) { if(!startupAttemptID)reportError(error.message); }
  const poll=async()=>{
    try{await refreshBrowserState();}catch{}
    finally{setTimeout(poll,1000);}
  };
  setTimeout(poll,1000);
  window.atmaMessageBadgesChanged=scheduleMessageBadgePoll;
  setInterval(pollMessageBadges,10000);
  document.addEventListener('visibilitychange',()=>{if(!document.hidden)scheduleMessageBadgePoll();});
}
start();
