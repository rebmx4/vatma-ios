import legal from './legal.js';

// Bundled and public pages use the same copy, including when the device is offline.
export function renderLegalInfo(container,{kind='privacy',language='ru',t=value=>value,onOpen,diagnostics}={}){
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
