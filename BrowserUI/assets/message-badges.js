export function messageProvider(value) {
  try {
    const url = new URL(value);
    if (url.protocol !== 'https:' || url.port || url.username || url.password) return null;
    const host = url.hostname.toLowerCase();
    if (['vk.com', 'vk.ru'].some(domain => host === domain || host.endsWith(`.${domain}`))) return 'vk';
    if (host === 'avito.ru' || host.endsWith('.avito.ru')) return 'avito';
    // Additional sites can supply their own explicit count, scoped to one exact host.
    if (/(?:^|\.)(?:vk\.(?:ru|com)|avito\.ru)\./.test(host) || host.length > 253 ||
        !/^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z][a-z0-9-]*$/.test(host)) return null;
    return 'site:' + host;
  } catch {}
  return null;
}

export function messagesEnabled(app) {
  if (!app || app.type === 'system' || app.messageNotificationsPrivate === true || !messageProvider(app.url)) return false;
  return app.messageNotifications !== false;
}

function providerShortcuts(items, provider) {
  return items.flatMap(item => Array.isArray(item.children) ? providerShortcuts(item.children, provider) :
    item.type !== 'system' && item.messageNotificationsPrivate !== true && messageProvider(item.url) === provider ? [item] : []);
}

function isLegacyAutoDisabled(app) {
  return app.custom && app.messageNotifications === false && app.messageNotificationsChoice !== true;
}

export function defaultMessageNotifications(items, url) {
  const provider = messageProvider(url);
  if (!provider) return false;
  return providerShortcuts(items, provider).every(app => messagesEnabled(app) || isLegacyAutoDisabled(app));
}

export function migrateMessageNotifications(items, dismissedProviders = []) {
  // Unknown hosts never had a per-site switch in older builds. Only migrate
  // unmarked defaults here. A pin originating in a private session stays off.
  const migrateOtherSites = list => {
    for (const item of list) {
      if (Array.isArray(item.children)) migrateOtherSites(item.children);
      else if (item.type !== 'system' && !item.messageNotificationsPrivate && isLegacyAutoDisabled(item) &&
               messageProvider(item.url)?.startsWith('site:')) item.messageNotifications = true;
    }
  };
  migrateOtherSites(items);
  for (const provider of ['avito', 'vk']) {
    const shortcuts = providerShortcuts(items, provider);
    const preserveDisabled = dismissedProviders.includes(provider) ||
      shortcuts.some(app => !messagesEnabled(app) && !isLegacyAutoDisabled(app));
    for (const app of shortcuts.filter(isLegacyAutoDisabled)) {
      app.messageNotifications = !preserveDisabled;
      app.messageNotificationsChoice = preserveDisabled;
    }
  }
  return items;
}

export function enabledMessageProviders(items, tabs) {
  const providers = new Set();
  const visit = item => {
    if (Array.isArray(item.children)) item.children.forEach(visit);
    else if (messagesEnabled(item)) providers.add(messageProvider(item.url));
  };
  items.forEach(visit);
  if (!tabs) return [...providers].sort();
  // Only ask WebKit about matching, already open ordinary tabs. Prefer the
  // current page and bound the work independently of the number of pins.
  const named = [...providers].filter(key => !key.startsWith('site:')).sort();
  const sites = new Set();
  for (const tab of tabs) {
    if (tab.privateBrowsing || tab.privateDesktop) continue;
    const key = messageProvider(tab.url);
    if (key?.startsWith('site:') && providers.has(key)) sites.add(key);
    if (sites.size === 32) break;
  }
  return [...named, ...sites];
}

export function shortcutMessageCount(app, scope, counts) {
  if (scope === 'private') return 0;
  if (app.id === 'atma-home') return Object.values(counts).reduce((sum, count) => sum + count, 0);
  if (Array.isArray(app.children)) {
    return enabledMessageProviders(app.children).reduce((sum, provider) => sum + (counts[provider] || 0), 0);
  }
  return messagesEnabled(app) ? counts[messageProvider(app.url)] || 0 : 0;
}

export function badgeLabel(count) { return count > 99 ? '99+' : String(count); }
