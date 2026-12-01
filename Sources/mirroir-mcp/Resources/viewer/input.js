/*
 * Copyright 2026 Async-IO.org
 *
 * Licensed under the Apache License, Version 2.0 (the "License"); you may not
 * use this file except in compliance with the License. You may obtain a copy of
 * the License at
 *
 * http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS, WITHOUT
 * WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied. See the
 * License for the specific language governing permissions and limitations under
 * the License.
 */
// ABOUTME: Turns the browser's pointer, touch, wheel and keyboard events on the canvas into RFB pointer and key events.
// ABOUTME: Mouse and touch share Pointer Events; keys become X11 keysyms, the Mac's Command key as Super_L.

import { KEYSYM_SUPER_L } from './rfb-session.js';

/** RFB button mask bits: button 1, and wheel buttons 4 to 7. */
const BUTTON_PRIMARY = 1;
const WHEEL_UP = 1 << 3;
const WHEEL_DOWN = 1 << 4;
const WHEEL_LEFT = 1 << 5;
const WHEEL_RIGHT = 1 << 6;

/** CSS pixels of wheel travel per wheel notch sent. */
const WHEEL_PIXELS_PER_NOTCH = 40;
/** Most notches one wheel event sends, so a fast fling stays bounded. */
const WHEEL_MAX_NOTCHES = 10;
/** CSS pixels per wheel "line" (deltaMode 1). */
const WHEEL_LINE_PIXELS = 16;

/** Keysyms of the modifier keys, by KeyboardEvent.code (X11 keysymdef.h). */
const MODIFIER_KEYSYMS = Object.freeze({
  ShiftLeft: 0xffe1, ShiftRight: 0xffe2,
  ControlLeft: 0xffe3, ControlRight: 0xffe4,
  AltLeft: 0xffe9, AltRight: 0xffea,
  MetaLeft: KEYSYM_SUPER_L, MetaRight: 0xffec,
  OSLeft: KEYSYM_SUPER_L, OSRight: 0xffec,
});

/** Keysyms of named keys, by KeyboardEvent.key. */
const NAMED_KEYSYMS = Object.freeze({
  Backspace: 0xff08, Tab: 0xff09, Enter: 0xff0d, Escape: 0xff1b,
  Home: 0xff50, ArrowLeft: 0xff51, ArrowUp: 0xff52, ArrowRight: 0xff53, ArrowDown: 0xff54,
  End: 0xff57,
});

/** The keysym Return, for text sent from the text field. */
export const KEYSYM_RETURN = 0xff0d;

/** The keysym of one character: Latin-1 as itself, the rest in the Unicode block. */
export function keysymForCharacter(character) {
  const code = character.codePointAt(0);
  return code < 0x100 ? code : 0x01000000 + code;
}

/** The keysym of a keyboard event, or null for a key with none. */
function keysymForEvent(event) {
  if (MODIFIER_KEYSYMS[event.code] !== undefined) return MODIFIER_KEYSYMS[event.code];
  if (NAMED_KEYSYMS[event.key] !== undefined) return NAMED_KEYSYMS[event.key];
  if ([...event.key].length === 1) return keysymForCharacter(event.key);
  return null;
}

/**
 * Wire the canvas to a session-like sink with pointer(mask, x, y),
 * key(down, keysym) and paste(text). Returns a function that releases
 * whatever is held, for a lost focus or a closing connection.
 */
export function attachInput(canvas, sink) {
  let mask = 0;
  let activePointer = null;
  let pendingMove = null;
  let lastPoint = { x: 0, y: 0 };
  let wheelCarry = { x: 0, y: 0 };
  const heldKeys = new Map();

  /** Framebuffer pixel under a client point; the canvas is CSS-scaled. */
  function framebufferPoint(event) {
    const box = canvas.getBoundingClientRect();
    return {
      x: (event.clientX - box.left) * (canvas.width / box.width),
      y: (event.clientY - box.top) * (canvas.height / box.height),
    };
  }

  function sendPointer(point) {
    lastPoint = point;
    sink.pointer(mask, point.x, point.y);
  }

  function flushMove() {
    if (pendingMove) sendPointer(pendingMove);
    pendingMove = null;
  }

  canvas.addEventListener('pointerdown', (event) => {
    if (!event.isPrimary || event.button !== 0) return;
    event.preventDefault();
    canvas.focus();
    canvas.setPointerCapture(event.pointerId);
    activePointer = event.pointerId;
    mask |= BUTTON_PRIMARY;
    sendPointer(framebufferPoint(event));
  });

  canvas.addEventListener('pointermove', (event) => {
    if (event.pointerId !== activePointer) return;
    // Moves are coalesced to one per animation frame.
    if (pendingMove === null) requestAnimationFrame(flushMove);
    pendingMove = framebufferPoint(event);
  });

  function endPointer(event) {
    if (event.pointerId !== activePointer) return;
    pendingMove = null;
    activePointer = null;
    mask &= ~BUTTON_PRIMARY;
    sendPointer(framebufferPoint(event));
  }
  canvas.addEventListener('pointerup', endPointer);
  canvas.addEventListener('pointercancel', endPointer);
  canvas.addEventListener('contextmenu', (event) => event.preventDefault());

  canvas.addEventListener('wheel', (event) => {
    event.preventDefault();
    const scale = event.deltaMode === 1 ? WHEEL_LINE_PIXELS : event.deltaMode === 2 ? canvas.clientHeight : 1;
    wheelCarry = { x: wheelCarry.x + event.deltaX * scale, y: wheelCarry.y + event.deltaY * scale };
    const point = framebufferPoint(event);
    const notches = (carry, positive, negative) => {
      const count = Math.min(Math.trunc(Math.abs(carry) / WHEEL_PIXELS_PER_NOTCH), WHEEL_MAX_NOTCHES);
      for (let i = 0; i < count; i += 1) {
        sink.pointer(mask | (carry > 0 ? positive : negative), point.x, point.y);
        sink.pointer(mask, point.x, point.y);
      }
      return count === 0 ? carry : carry % WHEEL_PIXELS_PER_NOTCH;
    };
    wheelCarry.y = notches(wheelCarry.y, WHEEL_DOWN, WHEEL_UP);
    wheelCarry.x = notches(wheelCarry.x, WHEEL_RIGHT, WHEEL_LEFT);
  }, { passive: false });

  canvas.addEventListener('keydown', (event) => {
    if (event.isComposing) return;
    // Shift+Escape leaves the screen (Tab goes to the phone), so the keyboard is never trapped in it.
    if (event.key === 'Escape' && event.shiftKey) {
      event.preventDefault();
      canvas.blur();
      return;
    }
    // Command+V is the browser's paste: the paste event carries the text.
    if (event.metaKey && event.key.toLowerCase() === 'v') return;
    const keysym = keysymForEvent(event);
    if (keysym === null) return;
    event.preventDefault();
    heldKeys.set(event.code, keysym);
    sink.key(true, keysym);
  });

  canvas.addEventListener('keyup', (event) => {
    const keysym = heldKeys.get(event.code);
    if (keysym === undefined) return;
    event.preventDefault();
    heldKeys.delete(event.code);
    sink.key(false, keysym);
    // macOS sends no keyup for keys pressed while Command was down.
    if (event.code.startsWith('Meta') || event.code.startsWith('OS')) releaseKeys();
  });

  canvas.addEventListener('compositionend', (event) => {
    for (const character of event.data) {
      const keysym = keysymForCharacter(character);
      sink.key(true, keysym);
      sink.key(false, keysym);
    }
  });

  document.addEventListener('paste', (event) => {
    if (document.activeElement !== canvas) return;
    const text = event.clipboardData ? event.clipboardData.getData('text/plain') : '';
    if (!text) return;
    event.preventDefault();
    sink.paste(text);
  });

  function releaseKeys() {
    for (const keysym of heldKeys.values()) sink.key(false, keysym);
    heldKeys.clear();
  }

  function releaseAll() {
    releaseKeys();
    pendingMove = null;
    activePointer = null;
    if (mask !== 0) {
      // Released where it was last seen, so the release is not a drag.
      mask = 0;
      sendPointer(lastPoint);
    }
  }

  canvas.addEventListener('blur', releaseAll);
  document.addEventListener('visibilitychange', () => {
    if (document.hidden) releaseAll();
  });
  return releaseAll;
}
