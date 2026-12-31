(() => {
  const providerOf = host => /(^|\.)vk\.(com|ru)$/i.test(host) ? 'vk'
    : /(^|\.)avito\.ru$/i.test(host) ? 'avito' : null;
  const provider = providerOf(location.hostname);
  if (location.protocol !== 'https:' || !provider || !document.querySelectorAll) return null;

  // Read only the site's message navigation controls. Ignore thread links and previews.
  const path = provider === 'vk' ? /^\/(?:im|mail|messenger)\/?$/i : /^\/(?:profile\/)?(?:messenger|messages)\/?$/i;
  const nav = 'header, nav, aside, footer, [role="navigation"], [role="tablist"], [role="banner"], ' +
    '[data-marker^="header/" i], [data-marker*="navigation" i], [data-marker*="tabbar" i], [data-marker*="bottom-menu" i], ' +
    '[data-testid*="navigation" i], [data-testid*="tabbar" i], [class*="tabbar" i], [class*="bottom-nav" i], ' +
    '#side_bar, #l_msg, [class~="LeftMenu" i], [class*="leftmenu__item" i]';
  const candidates = [
    'a[href*="/im"]', 'a[href*="/mail"]', 'a[href*="messenger"]', 'a[href*="messages"]',
    'button[aria-label]', '[role="button"][aria-label]', '[role="tab"][aria-label]', '[role="link"][aria-label]',
    'div[aria-label]', 'span[aria-label]',
    '[data-marker*="messenger" i]', '[data-marker*="messages" i]', '[data-testid*="messenger" i]',
    '[data-testid*="messages" i]', '[data-testid*="mail" i]', '[data-marker*="mail" i]',
    '[class*="messenger" i]', '[class*="messages" i]'
  ].join(',');
  const message = /сообщен|мессенджер|messages?|messenger|inbox/i;
  const counter = /counter|badge|unread|(?:^|[-_/ ])count|непрочит|(?:^|[-_/ ])(?:dot|indicator|loading|skeleton)/i;
  const marker = node => [node.getAttribute('data-testid'), node.getAttribute('data-marker'),
    typeof node.className === 'string' ? node.className : ''].join(' ');
  const number = value => {
    const match = String(value ?? '').trim().match(/^\(?(\d{1,3})\+?\)?$/);
    return match ? Number(match[1]) : null;
  };
  const labelled = value => {
    const text = String(value || '').trim();
    if (text.length > 85 || !/(?:unread|непрочит|сообщен|messages?|мессенджер|messenger)/i.test(text)) return null;
    const matches = text.match(/\d+/g);
    if (matches?.length !== 1) return null;
    const words = text.replace(/\d+\+?/g, '').replace(/[\s:,.!()\-–—]/g, ' ').trim();
    if (!/^(?:(?:unread|new|messages?|messenger|inbox|непрочитанн\w*|непрочитанн[а-яё]*|нов[а-яё]*|сообщени[а-яё]*|мессенджер)\s*)+$/i.test(words)) return null;
    return number(matches[0]);
  };
  const plainMessage = /^(?:сообщения|мессенджер|messages|messenger|inbox)$/i;
  const conversation = '[role="log"], [data-marker*="conversation" i], [data-testid*="conversation" i], [class*="message-body" i], [class*="message-text" i], [class*="chat-item" i]';
  const context = /thread|dialog|conversation|preview|message[-_ ]?(?:text|body|item)|chat[-_ ]?(?:item|row|message)|(?:favorite|listing|advertisement)/i;
  function read() {
    const counts = [];
    let clear = false, unknown = false;
    for (const link of document.querySelectorAll(candidates)) {
      // A nested badge must also satisfy its enclosing link's URL checks.
      const href = link.getAttribute('href') || link.closest('a[href]')?.getAttribute('href');
      const label = link.getAttribute('aria-label') || '';
      const stamp = marker(link);
      if (!link.closest(nav) || link.closest(conversation) || link.querySelector?.(conversation) ||
          context.test(stamp) || /notification/i.test(stamp) && !message.test(stamp)) continue;
      if (href) {
        let target;
        try { target = new URL(href, location.href); } catch { continue; }
        if (target.protocol !== 'https:' || providerOf(target.hostname) !== provider || !path.test(target.pathname)) continue;
        if (/(?:^|[?&#])(?:sel|peer|chat|dialog|conversation|thread|channel)(?:_?id)?[=/]/i.test(target.search + target.hash)) continue;
      } else {
        if (!message.test(label + ' ' + stamp)) continue;
        if (label && (context.test(label) || (/\d/.test(label) && labelled(label) === null))) continue;
        if (!label && !counter.test(stamp) && !link.matches?.('button,[role="button"],[role="tab"],[role="link"]') &&
            !/(?:header|navbar|navigation|tabbar|menu|bottom)[-_/ ]|(?:messenger|messages)[-_/ ](?:link|tab|button|entry|icon)/i.test(stamp)) continue;
      }
      if (link.closest('[hidden], [aria-hidden="true"]') || link.hidden) continue;
      if (link.closest('[aria-busy="true"]') || link.getAttribute('aria-busy') === 'true') {
        unknown = true;
        continue;
      }
      const marked = Array.from(link.querySelectorAll('[aria-label], [class], [data-testid], [data-marker]'))
        .slice(0, 40).filter(node => !node.hidden && !node.closest?.('[hidden], [aria-hidden="true"]') &&
          !node.closest?.(conversation) && !context.test(marker(node)) &&
          counter.test(marker(node) + ' ' + (node.getAttribute('aria-label') || '')));
      // A partial navigation render can coexist with an apparently empty duplicate control.
      const local = [];
      const add = n => { if (n !== null) local.push(n); };
      add(labelled(label));
      for (const node of marked) {
        add(labelled(node.getAttribute('aria-label')));
        add(number(node.textContent));
      }
      if (counter.test(stamp)) add(number(link.textContent));
      const text = String(link.textContent || '').trim();
      if (href && !marked.length && !label.match(/\d/)) add(number(text));
      if (!marked.length && text.length <= 50 && message.test(text)) add(labelled(text));
      if (local.some(n => n > 0)) {
        counts.push(...local);
      } else if (marked.some(node => number(node.textContent) === null && labelled(node.getAttribute('aria-label')) === null) ||
          (!local.length && counter.test(stamp)) ||
          (!marked.length && text && !plainMessage.test(text) && !local.length)) {
        unknown = true;
      } else if (local.length || plainMessage.test(label) || plainMessage.test(text)) {
        clear = true;
      } else {
        unknown = true;
      }
    }
    return counts.length ? Math.max(...counts) : clear && !unknown ? 0 : null;
  }
  const count = read();
  const bridge = globalThis.webkit?.messageHandlers?.atmaUnread;
  if (bridge && typeof MutationObserver === 'function' && !globalThis.__atmaStopUnread) {
    let previous = count, timer = null;
    const observer = new MutationObserver(records => {
      if (timer !== null) return;
      // Coalesce navigation re-renders without inspecting unrelated message bodies.
      if (!records.some(({target, type, addedNodes}) => {
        const node = target.nodeType === 1 ? target : target.parentElement;
        return node?.closest(nav + ',' + candidates) ||
          (type === 'childList' && Array.from(addedNodes).some(el => el.matches?.(nav + ',' + candidates)));
      })) return;
      timer = setTimeout(() => {
        timer = null;
        const next = read();
        if (next === previous) return;
        previous = next;
        bridge.postMessage('changed');
      }, 200);
    });
    observer.observe(document, {subtree:true, childList:true, characterData:true, attributes:true,
      attributeFilter:['aria-label','data-marker','data-testid','class','href','aria-hidden','hidden','aria-busy']});
    globalThis.__atmaStopUnread = () => {
      observer.disconnect();
      clearTimeout(timer);
      delete globalThis.__atmaStopUnread;
    };
  }
  return count === null ? null : {provider, count};
})()
