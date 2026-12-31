const explicitHTTP = /^https?:\/\//i;

// A copied address can be split next to URL delimiters. Preserve literal path
// and query text elsewhere, and leave normal search queries untouched.
export function normalizeAddressInput(value) {
  const text = String(value).trim();
  if (!explicitHTTP.test(text)) return text;
  const normalized=text.replace(/^(https?:\/\/)[ \r\n]+/i, '$1');
  const query=normalized.indexOf('?'),fragment=normalized.indexOf('#');
  if(query<0 || fragment>=0 && fragment<query)return normalized;
  const end=fragment<0?normalized.length:fragment;
  const parameters=normalized.slice(query+1,end).replace(/^[ \r\n]+(?=[^\s&#=]+=)/, '');
  return normalized.slice(0,query+1)+parameters+normalized.slice(end);
}

export function isInvalidAddressInput(value) {
  if (/[\x00-\x1f\x7f]/.test(value)) return true;
  if (!explicitHTTP.test(value)) {
    const colon=value.indexOf(':');
    return colon>=0 && !value.slice(0,colon).includes('.');
  }
  const authority = value.slice(value.indexOf('://') + 3).split(/[/?#]/, 1)[0];
  if (!authority || /[\s\\]/.test(authority)) return true;
  try {
    const url = new URL(value);
    return !url.hostname || Boolean(url.username || url.password);
  } catch { return true; }
}

export function installAddressPaste(input, onInvalid) {
  input.addEventListener('paste', event => {
    const raw = event.clipboardData?.getData('text/plain');
    if (!raw || !explicitHTTP.test(raw.trim())) return;
    const normalized = normalizeAddressInput(raw);
    const invalid=isInvalidAddressInput(normalized);
    if (!invalid && normalized === raw) return;
    event.preventDefault();
    input.setRangeText(normalized, input.selectionStart, input.selectionEnd, 'end');
    input.dispatchEvent(new Event('input', {bubbles:true}));
    if(invalid)onInvalid();
  });
}
