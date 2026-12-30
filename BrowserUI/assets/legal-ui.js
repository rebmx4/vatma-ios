import legal from './legal.js';

function renderPiPGuard(details,t,diagnostics,canTestPiP,guard){
 const row=document.createElement('label');row.className='media-background';
 row.style.cssText='margin-top:12px;line-height:1.35;font-weight:600;cursor:pointer';
 const title=document.createElement('span');title.textContent=t('PiP из полного экрана YouTube');
 const toggle=document.createElement('input');
 toggle.type='checkbox';toggle.id='pip-fullscreen-guard';toggle.setAttribute('role','switch');
 toggle.checked=guard.enabled!==false;
 const hint=document.createElement('p');hint.id='pip-guard-hint';
 hint.textContent=t('Действует во вкладках браузера. Выключите, чтобы вернуть поведение сборки 37.');
 toggle.setAttribute('aria-describedby',hint.id);
 const error=document.createElement('p');error.id='pip-guard-error';error.setAttribute('role','status');error.hidden=true;
 error.style.color='var(--appearance-danger)';
 const save=async enabled=>{
  const result=await diagnostics('support/pip-guard',{enabled});
  if(typeof result?.enabled!=='boolean')throw new Error();
  guard.enabled=result.enabled;
 };
 const waitForSave=async pending=>{
  toggle.checked=pending.enabled;toggle.disabled=true;error.hidden=true;
  try{await pending.request;}
  catch{error.textContent=t('Не удалось сохранить настройку. Попробуйте ещё раз.');error.hidden=false;}
  finally{
   if(guard.pending===pending)guard.pending=null;
   toggle.checked=guard.enabled!==false;toggle.disabled=false;
  }
 };
 toggle.addEventListener('change',()=>{
  if(guard.pending||!details.isConnected||!canTestPiP()){
   toggle.checked=guard.pending?.enabled??(guard.enabled!==false);
   return;
  }
  const enabled=toggle.checked;
  guard.pending={enabled,request:save(enabled)};
  return waitForSave(guard.pending);
 });
 if(guard.pending)waitForSave(guard.pending);
 row.append(title,toggle);details.append(row,hint,error);
}

function renderPiPTest(article,t,diagnostics,canTestPiP,pipGuard,openMedia){
 const details=document.createElement('details');
 details.id='support-pip-test';details.className='support-diagnostics';details.style.marginTop='10px';
 const summary=document.createElement('summary');
 summary.id='pip-test-title';summary.textContent=t('Проверка PiP');
 details.append(summary);
 if(openMedia){
  const media=document.createElement('button');media.type='button';media.className='setting-row';
  media.textContent=t('Медиаплеер');
  media.addEventListener('click',()=>{if(canTestPiP())openMedia();});
  details.append(media);
 }
 renderPiPGuard(details,t,diagnostics,canTestPiP,pipGuard);
 const comparison=document.createElement('h4');comparison.id='pip-comparison-title';
 comparison.style.cssText='border-top:1px solid var(--appearance-line);padding-top:14px;margin:14px 0 0;line-height:1.35';
 comparison.textContent=t('Сравнение без новой функции');
 const instructions=document.createElement('p');
 instructions.textContent=t('В каждом режиме запустите одно и то же видео на весь экран и нажмите системную кнопку PiP.');
 const modes=document.createElement('fieldset');
 modes.className='setting-card';modes.setAttribute('aria-labelledby',comparison.id);
 modes.style.cssText='padding:0;margin:0 0 12px;border:0;min-width:0';
 for(const [mode,title] of [
  ['webkit','Только WebKit'],
  ['player','Только плеер ATMA'],
  ['blocker','Плеер и блокировка рекламы'],
  ['background','Плеер, блокировка рекламы и фоновое воспроизведение'],
 ]){
  const row=document.createElement('label');row.className='setting-row';
  row.style.cssText='min-height:44px;padding:10px 12px;line-height:1.3;cursor:pointer';
  const option=document.createElement('input');
  option.type='radio';option.name='pip-test-mode';option.value=mode;option.checked=mode==='webkit';
  option.style.cssText='flex:none;width:18px;height:18px;margin:0;accent-color:var(--appearance-accent)';
  const label=document.createElement('span');label.textContent=t(title);
  row.append(option,label);modes.append(row);
 }
 const open=document.createElement('button');
 open.type='button';open.id='pip-test-open';open.className='primary-button';open.style.marginTop='0';
 open.textContent=t('Открыть YouTube');
 const error=document.createElement('p');error.setAttribute('role','alert');error.hidden=true;
 const note=document.createElement('p');note.style.marginBottom='0';
 note.textContent=t('Временное окно использует обычный сеанс YouTube. Настройки браузера не изменятся.');
 open.addEventListener('click',async()=>{
  if(open.disabled||!details.isConnected||!canTestPiP())return;
  const mode=modes.querySelector('input:checked').value;
  open.disabled=modes.disabled=true;
  error.hidden=true;
  try{await diagnostics('support/pip-test',{mode});}
  catch{error.textContent=t('Не удалось открыть окно проверки. Попробуйте ещё раз.');error.hidden=false;}
  finally{open.disabled=modes.disabled=false;}
 });
 details.append(comparison,instructions,modes,open,error,note);
 details.addEventListener('toggle',()=>{if(details.open)details.scrollIntoView({block:'start'});});
 article.append(details);
}

// Bundled and public pages use the same copy, including when the device is offline.
export function renderLegalInfo(container,{kind='privacy',language='ru',t=value=>value,onOpen,diagnostics,canTestPiP,pipGuard={},openMedia}={}){
 const locale=language==='ru'?'ru':'en',copy=legal.locales[locale];
 const article=document.createElement('article');
 article.lang=language;article.style.padding='4px 4px 24px';article.style.lineHeight='1.55';
 const add=(tag,text)=>{const node=document.createElement(tag);node.textContent=text;article.append(node);return node;};
 const documentText=(tag,text)=>{
  const node=add(tag,text);node.dataset.noTranslate='';node.lang=locale;return node;
 };
 documentText('p',copy.updatedLabel).className='sheet-note';
 documentText('p',copy.contact);
 if(kind==='support')documentText('p',copy.free);
 if(diagnostics){
  const details=add('details');details.className='support-diagnostics';
  const summary=document.createElement('summary');
  summary.textContent=t('Журнал сбоев ATMA');
  const note=document.createElement('p');note.setAttribute('role','status');
  const report=document.createElement('pre');report.hidden=true;
  const share=document.createElement('button');share.type='button';share.className='setting-row';share.hidden=true;
  share.textContent=t('Поделиться отчётом');
  share.addEventListener('click',async()=>{
   try{await diagnostics('support/diagnostics/share');}
   catch{note.textContent=t('Не удалось поделиться отчётом.');}
  });
  details.append(summary,note,report,share);
  details.addEventListener('toggle',async()=>{
   if(!details.open)return;
   try{
    const result=await diagnostics('support/diagnostics');
    if(!details.isConnected||!details.open)return;
    report.textContent=result.report||'';
    report.hidden=share.hidden=!result.report;
    note.textContent=result.report
     ?t('Отчёт хранится на этом устройстве. Его можно отправить через меню «Поделиться».')
     :t('Сбоев пока не записано.');
   }catch{if(details.isConnected)note.textContent=t('Не удалось загрузить журнал.');}
  });
  if(kind==='support'&&canTestPiP?.())renderPiPTest(article,t,diagnostics,canTestPiP,pipGuard,openMedia);
 }
 for(const section of copy[kind]){
  const heading=documentText('h3',section.title);heading.style.marginTop='24px';
  for(const paragraph of section.paragraphs)documentText('p',paragraph);
 }
 if(onOpen&&kind==='privacy'){
  const source=add('button',t('Проверить исходный код'));source.className='setting-row';source.addEventListener('click',()=>onOpen('https://github.com/rebmx4/vatma-ios/tree/atma-browser-testflight'));
 }
 if(onOpen){
  const button=add('button',t('Открыть публичную страницу'));
  button.className='setting-row';
  button.addEventListener('click',()=>onOpen(legal.baseUrl+(locale==='en'?'en/':'')+kind+'.html'));
 }
 container.append(article);
}
