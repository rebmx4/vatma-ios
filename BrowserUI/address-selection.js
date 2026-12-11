export function selectAddressOnFirstTap(input, clearButton) {
  let firstTap;
  const resetTap = () => { firstTap = undefined; };

  input.addEventListener('pointerdown', event => {
    resetTap();
    if (event.button !== 0 || !event.isPrimary || input.ownerDocument.activeElement === input) return;
    firstTap = {id: event.pointerId, at: event.timeStamp, x: event.clientX, y: event.clientY};
  });
  function withinTapDistance(event) {
    return Math.hypot(event.clientX - firstTap.x, event.clientY - firstTap.y) <= 8;
  }
  input.addEventListener('pointermove', event => {
    if (firstTap?.id === event.pointerId && !withinTapDistance(event)) resetTap();
  });
  input.addEventListener('pointerup', event => {
    if (firstTap?.id !== event.pointerId) return;
    if (event.timeStamp - firstTap.at > 250 || !withinTapDistance(event)) resetTap();
    else firstTap.released = event.timeStamp;
  });
  input.addEventListener('click', event => {
    const tap = firstTap;
    resetTap();
    // Leave selection handles, the edit menu and keyboard input to WebKit.
    if (event.detail > 0 && tap?.released !== undefined && event.timeStamp - tap.released <= 300 &&
        input.value && input.ownerDocument.activeElement === input &&
        input.selectionStart === input.selectionEnd) input.select();
  });
  for (const type of ['blur', 'input', 'pointercancel', 'keydown', 'contextmenu']) {
    input.addEventListener(type, resetTap);
  }

  const keepInputFocused = event => {
    if (input.ownerDocument.activeElement === input) event.preventDefault();
  };
  clearButton.addEventListener('pointerdown', keepInputFocused);
  clearButton.addEventListener('mousedown', keepInputFocused);
  clearButton.addEventListener('click', () => {
    input.focus({preventScroll: true});
    input.value = '';
    input.dispatchEvent(new Event('input', {bubbles: true}));
  });
}
