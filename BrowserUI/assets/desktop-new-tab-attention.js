const button = document.getElementById('desktop-new-tab');
const overlay = document.getElementById('overlay');
const reducedMotion = matchMedia('(prefers-reduced-motion: reduce)');
let shown = false;
let timers = [];
let pulse;

function stopAttention() {
  timers.forEach(clearTimeout);
  timers = [];
  pulse?.cancel();
  pulse = undefined;
}

function isDesktopShown() {
  const body = document.body;
  return !document.hidden && !reducedMotion.matches &&
    body.dataset.surface === 'home' && !body.classList.contains('editing') &&
    !body.hasAttribute('data-desktop-search') && overlay.hidden;
}

function syncAttention() {
  const desktopShown = isDesktopShown();
  if (shown === desktopShown) return;
  shown = desktopShown;
  stopAttention();
  if (!shown) return;
  timers = [5000, 10000, 15000].map(delay => setTimeout(() => {
    if (!isDesktopShown()) return;
    pulse = button.animate([
      {scale:'1', easing:'ease-in-out'},
      {scale:'1.1', easing:'ease-in-out'},
      {scale:'1'}
    ], {duration:900});
    pulse.finished.then(() => { pulse = undefined; }, () => {});
  }, delay));
}

const observer = new MutationObserver(syncAttention);
observer.observe(document.body, {attributes:true, attributeFilter:['data-surface','data-desktop-search','class']});
observer.observe(overlay, {attributes:true, attributeFilter:['hidden']});
for (const event of ['pointerdown','wheel','keydown','focusin']) {
  document.addEventListener(event, stopAttention, {capture:true, passive:true});
}
document.addEventListener('visibilitychange', syncAttention);
reducedMotion.addEventListener('change', syncAttention);
window.addEventListener('pagehide', () => { shown = false; stopAttention(); });
window.addEventListener('pageshow', syncAttention);
syncAttention();
