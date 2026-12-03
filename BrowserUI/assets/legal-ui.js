import legal from './legal.js';

// Bundled and public pages use the same copy, including when the device is offline.
export function renderLegalInfo(container,{kind='privacy',language='ru',onOpen,diagnostics}={}){
 const locale=language==='ru'?'ru':'en',copy=legal.locales[locale];
 const article=document.createElement('article');
 article.dataset.noTranslate='';article.style.padding='4px 4px 24px';article.style.lineHeight='1.55';
 const add=(tag,text)=>{const node=document.createElement(tag);node.textContent=text;article.append(node);return node;};
 add('p',copy.updatedLabel).className='sheet-note';
 add('p',copy.contact);
 if(kind==='support')add('p',copy.free);
 if(diagnostics){
  const ru=locale==='ru';
  const details=add('details');details.className='support-diagnostics';
  const summary=document.createElement('summary');
  summary.textContent=ru?'Журнал сбоев ATMA':'ATMA startup diagnostics';
  const note=document.createElement('p');note.setAttribute('role','status');
  const report=document.createElement('pre');report.hidden=true;
  const share=document.createElement('button');share.type='button';share.className='setting-row';share.hidden=true;
  share.textContent=ru?'Поделиться отчётом':'Share report';
  share.addEventListener('click',async()=>{
   try{await diagnostics('support/diagnostics/share');}
   catch{note.textContent=ru?'Не удалось поделиться отчётом.':'Could not share the report.';}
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
     ?(ru?'Отчёт хранится на этом устройстве. Его можно отправить через меню «Поделиться».':'This report stays on this device. Use Share to send it.')
     :(ru?'Сбоев запуска пока не записано.':'No startup incidents recorded.');
   }catch{if(details.isConnected)note.textContent=ru?'Не удалось загрузить журнал.':'Could not load the report.';}
  });
 }
 for(const section of copy[kind]){
  const heading=add('h3',section.title);heading.style.marginTop='24px';
  for(const paragraph of section.paragraphs)add('p',paragraph);
 }
 if(onOpen&&kind==='privacy'){
  const source=add('button',locale==='en'?'View source code':'Проверить исходный код');source.className='setting-row';source.addEventListener('click',()=>onOpen('https://github.com/rebmx4/vatma-ios/tree/atma-browser-testflight'));
 }
 if(onOpen){
  const button=add('button',locale==='en'?'Open public page':'Открыть публичную страницу');
  button.className='setting-row';
  button.addEventListener('click',()=>onOpen(legal.baseUrl+(locale==='en'?'en/':'')+kind+'.html'));
 }
 container.append(article);
}
