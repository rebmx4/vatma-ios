const delays = [300, 1000, 2500];
const jobs = new WeakMap();
const watched = new WeakSet();
let retryGeneration = 0;

export function retryArtwork(owner, load, {
 isCurrent = () => owner.isConnected,
 onReady,
 afterFailure = false,
} = {}) {
 jobs.get(owner)?.stop();
 let attempts = afterFailure ? 1 : 0;
 let timer, running = false;
 const job = {stop, resume};
 jobs.set(owner, job);

 function stop() {
  clearTimeout(timer);
  if (jobs.get(owner) !== job) return;
  jobs.delete(owner);
  owner.removeAttribute('data-artwork-retry');
 }
 function active() {
  return jobs.get(owner) === job && isCurrent();
 }
 function schedule() {
  if (!active()) return stop();
  owner.setAttribute('data-artwork-retry', '');
  if (!document.hidden && attempts <= delays.length) timer = setTimeout(run, delays[attempts - 1]);
 }
 function resume() {
  if (running) return;
  clearTimeout(timer);
  attempts = afterFailure ? 1 : 0;
  void run();
 }
 async function run() {
  if (!active()) return stop();
  if (attempts && document.hidden) return;
  running = true;
  let result;
  try {
   result = await load(attempts++);
  } catch {
   running = false;
   schedule();
   return;
  }
  const ready = active();
  stop();
  if (ready) onReady?.(result);
 }
 if (afterFailure) schedule();
 else void run();
}

export function resumeArtworkLoads() {
 retryGeneration++;
 for (const owner of document.querySelectorAll('[data-artwork-retry]')) jobs.get(owner)?.resume();
}

function imageRequest(image, attribute, source) {
 return new Promise((resolve, reject) => {
  const finish = callback => {
   clearTimeout(timer);
   image.removeEventListener('load', loaded);
   image.removeEventListener('error', failed);
   callback();
  };
  const loaded = () => finish(() => resolve(image));
  const failed = () => finish(reject);
  const timer = setTimeout(failed, 5000);
  image.addEventListener('load', loaded);
  image.addEventListener('error', failed);
  if (attribute === 'src') image.src = source;
  else image.setAttribute(attribute, source);
 });
}

export function decodeArtwork(source, className = '') {
 const image = new Image();
 image.alt = '';
 image.draggable = false;
 image.className = className;
 image.referrerPolicy = 'no-referrer';
 return imageRequest(image, 'src', source);
}

// WebKit can retain a failed image request for the life of the document.
export function watchLocalArtwork(image, onFailure) {
 const attribute = image.localName === 'image' ? 'href' : 'src';
 const source = image.getAttribute(attribute);
 const bundled = source?.startsWith('/assets/');
 if ((!bundled && !/^(blob:|data:image\/)/i.test(source || '')) || watched.has(image)) return;
 watched.add(image);
 const failed = () => {
  if (image.hasAttribute('data-artwork-missing')) return;
  image.removeEventListener('error', failed);
  image.setAttribute('data-artwork-missing', '');
  const fallback = onFailure?.();
  retryArtwork(image, attempt => {
   if (!bundled) {
    image.removeAttribute(attribute);
    return imageRequest(image, attribute, source);
   }
   const url = new URL(source, location.href);
   url.searchParams.set('artwork-retry', `${retryGeneration}-${attempt}`);
   return imageRequest(image, attribute, url.href);
  }, {
   afterFailure: true,
   onReady: () => {
    image.removeAttribute('data-artwork-missing');
    fallback?.remove();
   },
  });
 };
 image.addEventListener('error', failed, {once:true});
 if (attribute === 'src' && image.complete && !image.naturalWidth) queueMicrotask(() => {
  if (image.complete && !image.naturalWidth) failed();
 });
}

export function observeLocalArtwork(root) {
 const selector = 'img[src^="/assets/"], image[href^="/assets/"]';
 const watch = node => {
  if (node.nodeType !== 1) return;
  if (node.matches(selector)) watchLocalArtwork(node);
  for (const image of node.querySelectorAll(selector)) watchLocalArtwork(image);
 };
 watch(root);
 new MutationObserver(records => {
  for (const record of records) for (const node of record.addedNodes) watch(node);
 }).observe(root, {childList:true, subtree:true});
}
