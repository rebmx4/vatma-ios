(() => {
  const providerOf = host => /(^|\.)vk\.(com|ru)$/i.test(host) ? 'vk'
    : /(^|\.)avito\.ru$/i.test(host) ? 'avito' : null;
  const provider = providerOf(location.hostname);
  if (location.protocol !== 'https:' || location.port || !document.querySelectorAll) return null;

  // Generic sites must declare the unread message count on a navigation control.
  // No page text, child badges, message content, or mutation observer is used.
  if (!provider) {
    const host = location.hostname.toLowerCase();
    if (/(?:^|\.)(?:vk\.(?:ru|com)|avito\.ru)\./i.test(host)) return null;
    const conversationRoute = /(?:^|\/)(?:thread|threads|conversation|conversations|dialog|dialogs|chat|chats|inbox)(?:\/|$)|(?:^|\/)(?:messages?|messenger|mail|direct)\/.+/i;
    if (conversationRoute.test(location.pathname) ||
        /(?:^|[?&#])(?:sel|peer|chat|dialog|conversation|thread|channel)(?:_?id)?[=/]/i.test(location.search + location.hash)) return null;
    const navigation = 'header, nav, [role="navigation"], [role="banner"], [role="tablist"]';
    const controls = 'button[aria-label], a[href][aria-label], [role="button"][aria-label], [role="link"][aria-label], [role="tab"][aria-label], ' +
      'button[data-unread-messages], a[href][data-unread-messages], [role="button"][data-unread-messages], [role="link"][data-unread-messages], [role="tab"][data-unread-messages]';
    const conversation = '[role="log"], [data-marker*="conversation" i], [data-testid*="conversation" i], [class*="message-body" i], [class*="message-text" i], [class*="chat-item" i], [class*="thread" i], [class*="inbox" i], [class*="conversation" i]';
    const messageRoute = /^\/(?:account\/|profile\/|user\/)?(?:messages?|messenger|mail|inbox|direct(?:\/inbox)?|im)\/?$/i;
    const labels = [
      /^#\s+unread\s+messages?$|^messages?\s+#\s+unread$|^messages?\s+unread\s+#$/i,
      /^#\s+непрочитанн[а-яё]*\s+сообщени[а-яё]*$|^сообщени[а-яё]*\s+#\s+непрочитанн[а-яё]*$/i,
      /^#\s+mensajes?\s+no\s+leídos?$|^mensajes?\s+#\s+no\s+leídos?$/i,
      /^#\s+ungelesene[nr]?\s+nachrichten?$|^nachrichten?\s+#\s+ungelesen$/i,
      /^#\s+messages?\s+non\s+lus?$|^messages?\s+#\s+non\s+lus?$/i,
      /^#\s+mensage(?:m|ns)\s+não\s+lidas?$|^mensage(?:m|ns)\s+#\s+não\s+lidas?$/i,
      /^#\s+messagg[io]\s+non\s+lett[io]$|^messagg[io]\s+#\s+non\s+lett[io]$/i,
      /^#\s*条?\s*未读消息$|^未读消息\s*#\s*条?$|^消息\s*#\s*条?\s*未读$/,
      /^읽지\s*않은\s*메시지\s*#\s*개?$|^#\s*개?\s*읽지\s*않은\s*메시지$|^메시지\s*#\s*개?\s*읽지\s*않음$/,
      /^未読(?:の)?メッセージ\s*#\s*件?$|^#\s*件?\s*(?:の)?未読メッセージ$|^メッセージ\s*#\s*件?\s*未読$/,
    ];
    function explicitCount(value) {
      const label = String(value || '').trim();
      if (label.length > 85) return null;
      const numbers = label.match(/\d+/g);
      if (numbers?.length !== 1 || numbers[0].length > 3) return null;
      const words = label.replace(/\d+/g, '#').replace(/[(),:]/g, ' ').replace(/\s+/g, ' ').trim();
      return labels.some(pattern => pattern.test(words)) ? Number(numbers[0]) : null;
    }
    const counts = [];
    for (const control of document.querySelectorAll(controls)) {
      if (!control.matches?.('button,a[href],[role="button"],[role="link"],[role="tab"]') ||
          !control.closest(navigation) || control.closest(conversation) ||
          control.hidden || control.closest('[hidden], [aria-hidden="true"], [aria-busy="true"]')) continue;
      const href = control.getAttribute('href') || control.closest('a[href]')?.getAttribute('href');
      if (href) {
        let target;
        try { target = new URL(href, location.href); } catch { continue; }
        if (target.origin !== location.origin || target.username || target.password ||
            !messageRoute.test(target.pathname) || target.search || target.hash) continue;
      }
      const data = control.getAttribute('data-unread-messages');
      const count = data !== null && /^\d{1,3}$/.test(data) ? Number(data) : explicitCount(control.getAttribute('aria-label'));
      if (count !== null) counts.push(count);
    }
    return counts.length ? {provider:'site:' + host, count:Math.max(...counts)} : null;
  }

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
