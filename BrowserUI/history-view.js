function element(tag, className, text = '') {
  const node = document.createElement(tag);
  node.className = className;
  if (text) node.textContent = text;
  return node;
}

export function renderBrowserHistory(root, {api, icon, t, language, privateDesktop, bundledSiteArtwork, clearButton, onOpen, onError}) {
  const search = element('label', 'history-search');
  search.dataset.pressInput = '';
  search.innerHTML = icon('search');
  const input = element('input', 'history-query');
  input.type = 'search';
  input.autocomplete = 'off';
  input.placeholder = t('Поиск по истории');
  input.setAttribute('aria-label', input.placeholder);
  search.append(input);
  const list = element('div', 'history-results');
  list.append(element('p', 'sheet-note', t('Загрузка…')));
  root.append(search, list);

  const today = new Date();
  today.setHours(0, 0, 0, 0);
  const week = new Date(today);
  week.setDate(week.getDate() - 6);
  const time = new Intl.DateTimeFormat(language, {hour:'2-digit', minute:'2-digit'});
  const cachedIcons = new Map();
  let visits = [], busy = false, observer;

  function showIcon(target, visit) {
    const local = bundledSiteArtwork(visit.url);
    const place = source => {
      if (!target.isConnected || !source) return;
      const image = new Image();
      image.alt = '';
      image.onload = () => { if (target.isConnected) target.replaceChildren(image); };
      image.src = source;
    };
    if (local) { place(local); return; }
    if (privateDesktop || !visit.iconUrl) return;
    const load = () => {
      if (!cachedIcons.has(visit.iconUrl)) {
        cachedIcons.set(visit.iconUrl, api('site-resource', {kind:'image', url:visit.iconUrl})
          .then(result => /^data:image\/[\w.+-]+;base64,/i.test(result.dataUrl || '') ? result.dataUrl : '').catch(() => ''));
      }
      cachedIcons.get(visit.iconUrl).then(place);
    };
    if (observer) {
      target.loadHistoryIcon = load;
      observer.observe(target);
    } else load();
  }

  function render() {
    observer?.disconnect();
    if (typeof IntersectionObserver === 'function') observer = new IntersectionObserver((entries, observing) => {
      for (const entry of entries) if (entry.isIntersecting && entry.target.isConnected) {
        observing.unobserve(entry.target);
        entry.target.loadHistoryIcon();
      }
    }, {root:list, rootMargin:'64px'});
    list.replaceChildren();
    const needle = input.value.trim().toLocaleLowerCase();
    const groups = [[], [], []];
    for (const visit of visits) {
      if (needle && ![visit.title, visit.url].some(value => String(value || '').toLocaleLowerCase().includes(needle))) continue;
      const timestamp = typeof visit.visitedAt === 'number' ? visit.visitedAt * 1000 : 0;
      groups[timestamp >= today.getTime() ? 0 : timestamp >= week.getTime() ? 1 : 2].push({visit, timestamp});
    }
    const labels = ['Сегодня', 'За неделю', 'Ранее'];
    for (const [index, group] of groups.entries()) {
      if (!group.length) continue;
      const section = element('section', 'history-group');
      const rows = element('div', 'setting-card');
      section.append(element('h2', 'history-date', t(labels[index])), rows);
      list.append(section);
      for (const {visit, timestamp} of group) {
        let domain = visit.url;
        try { domain = new URL(visit.url).hostname; } catch {}
        const button = element('button', 'history-entry');
        button.type = 'button';
        const art = element('span', 'history-art', domain[0]?.toUpperCase() || '');
        art.setAttribute('aria-hidden', 'true');
        const details = element('span', 'history-entry-text');
        details.dataset.noTranslate = '';
        details.append(element('strong', '', visit.title || domain), element('small', '', domain));
        button.append(art, details);
        if (timestamp) button.append(element('time', 'history-time', time.format(timestamp)));
        button.addEventListener('click', () => onOpen(visit).catch(() => {}));
        rows.append(button);
        showIcon(art, visit);
      }
    }
    if (!list.children.length) list.append(element('p', 'sheet-note', t(needle ? 'Ничего не найдено' : 'История пока пуста')));
    clearButton.disabled = busy || !visits.length;
  }

  clearButton.innerHTML = icon('trash');
  clearButton.disabled = true;
  clearButton.setAttribute('aria-label', t('Очистить историю'));
  clearButton.onclick = async () => {
    if (busy || !window.confirm(t('Очистить историю просмотра?'))) return;
    busy = true;
    clearButton.disabled = true;
    try {
      await api('tabs/history/clear');
      if (list.isConnected) { visits = []; cachedIcons.clear(); }
    } catch (error) {
      if (list.isConnected) onError(error.message);
    } finally {
      busy = false;
      if (list.isConnected) render();
    }
  };
  input.addEventListener('input', render);
  api('tabs/history').then(result => {
    if (!list.isConnected) return;
    visits = Array.isArray(result.entries) ? result.entries : [];
    render();
  }).catch(() => {
    if (list.isConnected) list.replaceChildren(element('p', 'sheet-note', t('Не удалось загрузить историю')));
  });
  return () => { observer?.disconnect(); clearButton.onclick = null; };
}
