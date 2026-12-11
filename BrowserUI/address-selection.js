export function selectAddressOnFirstTap(input, clearButton) {
  let firstTap, selectionFrame;
  const resetTap = () => {
    firstTap = undefined;
    if (selectionFrame !== undefined) cancelAnimationFrame(selectionFrame);
    selectionFrame = undefined;
  };
  function selectAfterTap(event) {
    if (firstTap?.released === undefined || event.timeStamp - firstTap.released > 300 ||
        input.ownerDocument.activeElement !== input) return;
    resetTap();
    const value = input.value;
    if (!value) return;
    // Focusing can move the toolbar before the browser dispatches click.
    // Wait for caret placement once, cancelling on any new editing gesture.
    selectionFrame = requestAnimationFrame(() => {
      selectionFrame = undefined;
      if (input.ownerDocument.activeElement === input && input.value === value &&
          input.selectionStart === input.selectionEnd) input.select();
    });
  }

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
    else {
      firstTap.released = event.timeStamp;
      selectAfterTap(event);
    }
  });
  input.addEventListener('focus', selectAfterTap);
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
