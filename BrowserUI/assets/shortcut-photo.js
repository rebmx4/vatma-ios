const PHOTO_SIZE = 256;
const MAX_ZOOM = 5;
const clamp = (value, min, max) => Math.min(max, Math.max(min, value));

export function shortcutPhotoSource(value) {
  return typeof value === 'string' && /^data:image\/jpeg;base64,[A-Za-z0-9+/]+=*$/.test(value) ? value : '';
}

export function createShortcutPhotoEditor(root, {initialPhoto, translate, onChange, onError}) {
  root.innerHTML = `
    <input type="file" accept="image/*" hidden>
    <button class="shortcut-photo-select" type="button"></button>
    <div class="shortcut-photo-crop" hidden>
      <canvas width="${PHOTO_SIZE}" height="${PHOTO_SIZE}"></canvas>
      <label><span></span><input type="range" min="1" max="${MAX_ZOOM}" step=".01" value="1"></label>
    </div>`;
  const fileInput = root.querySelector('input[type=file]');
  const chooseButton = root.querySelector('button');
  const crop = root.querySelector('.shortcut-photo-crop');
  const canvas = root.querySelector('canvas');
  const zoomInput = root.querySelector('input[type=range]');
  const context = canvas.getContext('2d', {alpha:false});
  root.querySelector('label span').textContent = translate('Масштаб');
  canvas.setAttribute('role', 'img');
  canvas.setAttribute('aria-label', translate('Предпросмотр ярлыка'));
  chooseButton.textContent = translate(initialPhoto ? 'Заменить фото' : 'Выбрать фото');
  const points = new Map();
  let image, request = 0, zoom = 1, x = 0.5, y = 0.5, modified = false;

  function paint() {
    const cover = zoom / Math.min(image.naturalWidth, image.naturalHeight);
    const width = image.naturalWidth * cover, height = image.naturalHeight * cover;
    x = clamp(x, 1 - width / 2, width / 2);
    y = clamp(y, 1 - height / 2, height / 2);
    context.fillStyle = '#fff';
    context.fillRect(0, 0, PHOTO_SIZE, PHOTO_SIZE);
    context.drawImage(image, (x-width/2)*PHOTO_SIZE, (y-height/2)*PHOTO_SIZE, width*PHOTO_SIZE, height*PHOTO_SIZE);
    zoomInput.value = zoom;
  }

  async function load(source, selected) {
    const id = ++request;
    const next = new Image();
    next.src = source;
    try {
      await next.decode();
      if (id !== request || !root.isConnected) return;
      image = next;
      x = y = 0.5;
      zoom = 1;
      modified = selected;
      crop.hidden = false;
      chooseButton.textContent = translate('Заменить фото');
      paint();
      if (selected) onChange();
    } catch {
      if (id === request && root.isConnected) onError('Не удалось открыть изображение');
    }
  }

  function position(event) {
    const rect = canvas.getBoundingClientRect();
    return {x:(event.clientX-rect.left)/rect.width, y:(event.clientY-rect.top)/rect.height};
  }
  function gestureCenter() {
    const [a, b] = points.values();
    return b ? {x:(a.x+b.x)/2, y:(a.y+b.y)/2, distance:Math.hypot(a.x-b.x,a.y-b.y)}
             : {...a, distance:0};
  }
  function transform(before, after, nextZoom) {
    const factor = nextZoom / zoom;
    x = after.x + (x-before.x)*factor;
    y = after.y + (y-before.y)*factor;
    zoom = nextZoom;
    modified = true;
    paint();
    onChange();
  }
  canvas.addEventListener('pointerdown', event => {
    if (!image || points.size >= 2 || event.button !== 0) return;
    points.set(event.pointerId, position(event));
    canvas.setPointerCapture(event.pointerId);
  });
  canvas.addEventListener('pointermove', event => {
    if (!points.has(event.pointerId)) return;
    const before = gestureCenter();
    points.set(event.pointerId, position(event));
    const after = gestureCenter();
    const nextZoom = before.distance > 0.005 ? clamp(zoom * after.distance / before.distance, 1, MAX_ZOOM) : zoom;
    transform(before, after, nextZoom);
  });
  for (const type of ['pointerup','pointercancel','lostpointercapture']) {
    canvas.addEventListener(type, event => points.delete(event.pointerId));
  }
  zoomInput.addEventListener('input', () => {
    const center = {x:0.5, y:0.5};
    transform(center, center, Number(zoomInput.value));
  });
  chooseButton.addEventListener('click', () => fileInput.click());
  fileInput.addEventListener('change', async () => {
    const file = fileInput.files[0];
    fileInput.value = '';
    if (!file) return;
    const url = URL.createObjectURL(file);
    try { await load(url, true); }
    finally { URL.revokeObjectURL(url); }
  });
  if (initialPhoto) load(initialPhoto, false);
  return {photo: () => modified ? canvas.toDataURL('image/jpeg', 0.86) : initialPhoto};
}
