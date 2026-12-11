import test from 'node:test';
import assert from 'node:assert/strict';
import {selectAddressOnFirstTap} from '../BrowserUI/address-selection.js';

class AddressInput extends EventTarget {
  constructor(value) {
    super();
    this.value = value;
    this.ownerDocument = {activeElement: null};
    this.selection = [0, 0];
    this.selectCount = 0;
  }
  get selectionStart() { return this.selection[0]; }
  get selectionEnd() { return this.selection[1]; }
  select() { this.selectCount++; this.selection = [0, this.value.length]; }
  focus() {
    if (this.ownerDocument.activeElement === this) return;
    this.ownerDocument.activeElement = this;
    this.dispatchEvent(new Event('focus'));
  }
}

function event(type, props) {
  return Object.assign(new Event(type, {cancelable: true}), props);
}

function setup(value) {
  const input = new AddressInput(value);
  const clear = new EventTarget();
  selectAddressOnFirstTap(input, clear);
  return {input, clear};
}

function pointer(input, type, x, at) {
  const touch = event(type, {isPrimary: true, button: 0, pointerType: 'touch', pointerId: 1, clientX: x, clientY: 0});
  Object.defineProperty(touch, 'timeStamp', {value: at});
  input.dispatchEvent(touch);
}

function click(input, x, at) {
  const tap = event('click', {detail: 1, clientX: x, clientY: 0});
  Object.defineProperty(tap, 'timeStamp', {value: at});
  input.dispatchEvent(tap);
}

function tap(input, x, at, selection = [x, x]) {
  pointer(input, 'pointerdown', x, at);
  input.focus();
  input.selection = selection;
  pointer(input, 'pointerup', x, at + 40);
  click(input, x, at + 50);
}

test('a first short tap selects once and later taps leave native caret and word selection alone', () => {
  const {input} = setup('https://example.com/upload');
  tap(input, 4, 10);
  assert.deepEqual(input.selection, [0, input.value.length]);
  tap(input, 11, 110);
  assert.deepEqual(input.selection, [11, 11]);
  tap(input, 10, 210, [8, 19]);
  assert.deepEqual(input.selection, [8, 19]);
  assert.equal(input.selectCount, 1);
});

test('a long press, drag, context menu, or cancelled pointer leaves native selection alone on first focus', () => {
  for (const gesture of ['long press', 'drag', 'contextmenu', 'pointercancel']) {
    const {input} = setup('https://example.com/upload');
    pointer(input, 'pointerdown', 4, 0);
    input.focus();
    if (gesture === 'drag') pointer(input, 'pointermove', 20, 20);
    else if (gesture !== 'long press') pointer(input, gesture, 4, 20);
    const release = gesture === 'long press' ? 600 : 60;
    pointer(input, 'pointerup', 4, release);
    click(input, 4, release + 10);
    assert.equal(input.selectCount, 0, gesture);
  }
});

test('an empty field and keyboard focus do not call select', () => {
  const empty = setup('').input, filled = setup('https://example.com').input;
  tap(empty, 0, 10);
  filled.focus();
  assert.equal(empty.selectCount, 0);
  assert.equal(filled.selectCount, 0);
});

test('the clear button empties the address, keeps focus and emits an input event', () => {
  const {input, clear} = setup('https://example.com/');
  input.focus();
  let inputs = 0;
  input.addEventListener('input', () => inputs++);
  assert.equal(clear.dispatchEvent(event('pointerdown')), false);
  clear.dispatchEvent(event('click'));
  assert.equal(input.value, '');
  assert.equal(input.ownerDocument.activeElement, input);
  assert.equal(inputs, 1);
});
