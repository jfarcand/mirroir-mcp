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
// ABOUTME: The viewer page's controller: sign-in (serve token on loopback, OAuth on the public listener), the connection,
// ABOUTME: reconnects, banner and buttons. Tokens live in sessionStorage only, never in a URL or the console.

import { Painter, h264Supported } from './painter.js';
import { RFBSession } from './rfb-session.js';
import { KEYSYM_RETURN, attachInput, keysymForCharacter } from './input.js';
import {
  authorizeURL, challengeFor, exchangeCode, isPublicMode, randomValue, readCallback, refreshTokens,
} from './oauth.js';

/** sessionStorage key of the token the socket presents: the serve token, or an OAuth access token. */
const TOKEN_KEY = 'mirroir.viewer.token';
/** sessionStorage keys of the OAuth refresh token, the access token's expiry, and a sign-in in progress. */
const REFRESH_KEY = 'mirroir.viewer.refresh';
const EXPIRY_KEY = 'mirroir.viewer.expiry';
const PENDING_KEY = 'mirroir.viewer.pending';
/** On the public listener the page signs in with OAuth; on loopback it asks for the serve token. */
const PUBLIC = isPublicMode(location);
/** Reconnect delays after an established session drops, in seconds. */
const RECONNECT_DELAYS = [1, 2, 4, 8, 15, 30];
/**
 * Milliseconds between handing pasted text to the Mac and pressing Command+V
 * on the phone: the text reaches the phone by Universal Clipboard, which is
 * asynchronous, and a paste sent first pastes the phone's previous clipboard.
 */
const CLIPBOARD_SYNC_MS = 1000;
/** Command+digit shortcuts the server reads as phone buttons (RFBKeysym.swift). */
const PHONE_BUTTONS = { home: '1', switcher: '2', spotlight: '3', resume: '4' };

const $ = (id) => document.getElementById(id);
const ui = {
  canvas: $('screen'),
  resumeButton: $('button-resume'),
  tokenForm: $('token-form'),
  tokenInput: $('token'),
  tokenError: $('token-error'),
  signIn: $('sign-in'),
  signInMessage: $('sign-in-message'),
  connection: $('connection'),
  banner: $('banner'),
  dragMode: $('drag-mode'),
  clipboard: $('clipboard'),
  clipboardText: $('clipboard-text'),
  typeForm: $('type-form'),
  typeInput: $('type-text'),
};

let session = null;
let everEstablished = false;
let reconnectAttempt = 0;
let reconnectTimer = null;
let videoEnabled = null;

function readStored(key) {
  try {
    return sessionStorage.getItem(key);
  } catch {
    return null;
  }
}

function store(key, value) {
  try {
    if (value === null) sessionStorage.removeItem(key); else sessionStorage.setItem(key, value);
  } catch {
    // Storage refused (a private window): the value lasts as long as this page.
  }
}

function storeToken(token) {
  store(TOKEN_KEY, token);
}

let currentToken = readStored(TOKEN_KEY);
/** Whether a refresh was already tried since the last established session. */
let refreshTried = false;

/** Keep tokens from the token endpoint; null forgets them all. */
function storeTokens(tokens) {
  currentToken = tokens ? tokens.accessToken : null;
  storeToken(currentToken);
  store(REFRESH_KEY, tokens ? tokens.refreshToken : null);
  store(EXPIRY_KEY, tokens ? String(tokens.expiresAt) : null);
}

/** Send the browser to the authorize page, remembering the PKCE verifier and state for its answer. */
async function signIn() {
  const verifier = randomValue(crypto);
  const state = randomValue(crypto);
  store(PENDING_KEY, JSON.stringify({ verifier, state }));
  location.assign(authorizeURL(location.origin, await challengeFor(verifier, crypto.subtle), state));
}

/** Ask the owner to sign in; never redirects on its own, so a refusal cannot loop. */
function showSignIn(message) {
  setState('idle', 'Not signed in');
  ui.signIn.hidden = false;
  ui.signInMessage.textContent = message || 'Sign in to see the phone. You approve it on the Mac, in the mirroir menu or with mirroir-mcp auth approve.';
}

/** Trade the stored refresh token for new tokens; false when there is none or it is refused. */
async function refreshAccess() {
  const refreshToken = readStored(REFRESH_KEY);
  if (!refreshToken) return false;
  try {
    storeTokens(await refreshTokens(fetch, location.origin, refreshToken));
    return true;
  } catch {
    storeTokens(null);
    return false;
  }
}

/** Public mode: finish a sign-in the server sent the browser back from, refresh, or sign in. */
async function startPublic() {
  ui.tokenForm.hidden = true;
  const pending = JSON.parse(readStored(PENDING_KEY) || 'null');
  const callback = readCallback(location.search, location.origin, pending && pending.state);
  if (callback.kind !== 'none') {
    store(PENDING_KEY, null);
    history.replaceState(null, '', location.pathname);
  }
  if (callback.kind === 'error') {
    showSignIn(callback.message);
    return;
  }
  if (callback.kind === 'code') {
    try {
      storeTokens(await exchangeCode(fetch, location.origin, callback.code, pending.verifier));
    } catch (error) {
      showSignIn(`Sign-in failed (${error.message}).`);
      return;
    }
  }
  if (!currentToken && callback.kind === 'none' && !(await refreshAccess())) {
    await signIn();
    return;
  }
  connect();
}

function setState(state, text) {
  document.body.dataset.state = state;
  ui.connection.textContent = text;
  for (const button of document.querySelectorAll('[data-needs-connection]')) {
    button.disabled = state !== 'connected';
  }
}

function showTokenForm(message) {
  ui.tokenForm.hidden = false;
  ui.tokenError.textContent = message || '';
  ui.tokenInput.focus();
}

const painter = new Painter(ui.canvas, () => {
  // The decoder failed: carry on with JPEG frames.
  document.body.dataset.decoder = 'jpeg';
  if (session) session.disableVideo();
});

function socketURL() {
  const scheme = location.protocol === 'https:' ? 'wss:' : 'ws:';
  return `${scheme}//${location.host}/rfb`;
}

async function connect() {
  clearTimeout(reconnectTimer);
  if (PUBLIC && currentToken && Number(readStored(EXPIRY_KEY)) <= Date.now()) await refreshAccess();
  if (!currentToken) {
    if (PUBLIC) {
      showSignIn('The session ended. Sign in again.');
      return;
    }
    setState('idle', 'Not connected');
    showTokenForm();
    return;
  }
  if (videoEnabled === null) videoEnabled = await h264Supported();
  setState('connecting', 'Connecting…');
  const video = { enabled: videoEnabled };
  document.body.dataset.decoder = video.enabled ? 'h264' : 'jpeg';
  const current = new RFBSession({
    url: socketURL(), token: currentToken, painter, video,
    callbacks: {
      onEstablished: (width, height, name) => {
        everEstablished = true;
        reconnectAttempt = 0;
        refreshTried = false;
        ui.tokenForm.hidden = true;
        ui.signIn.hidden = true;
        document.title = `${name} · mirroir viewer`;
        ui.canvas.setAttribute('aria-label', `Live screen of ${name}, ${width} by ${height} pixels. Shift+Escape leaves it.`);
        setState('connected', 'Connected');
      },
      onResize: () => {},
      onName: (name) => { document.title = `${name} · mirroir viewer`; },
      onStatus: showStatus,
      onCutText: showCopiedText,
      onClosed: ({ established, reason }) => closed(current, established, reason),
    },
  });
  session = current;
  current.start();
}

function closed(which, established, reason) {
  if (which !== session) return;
  releaseInput();
  session = null;
  showStatus(null);
  if (PUBLIC && !established) {
    // The access token may have expired or been revoked: refresh once, then ask for a sign-in.
    if (refreshTried) {
      storeTokens(null);
      showSignIn(`The viewer did not connect (${reason}). Sign in again.`);
      return;
    }
    refreshTried = true;
    refreshAccess().then(() => connect());
    return;
  }
  if (!established && !everEstablished) {
    setState('idle', 'Not connected');
    showTokenForm(`The viewer did not connect (${reason}). Check the token, and that serve runs with --viewer.`);
    return;
  }
  const delay = RECONNECT_DELAYS[Math.min(reconnectAttempt, RECONNECT_DELAYS.length - 1)];
  reconnectAttempt += 1;
  setState('reconnecting', `Disconnected (${reason}). Reconnecting in ${delay} s…`);
  reconnectTimer = setTimeout(connect, delay * 1000);
}

/** The banner lines for mirroir's status pseudo-encoding. */
function showStatus(status) {
  const lines = [];
  if (status) {
    if (status.agentDriving) lines.push(['agent', 'An agent is driving the phone. Your input is dropped until its call ends.']);
    // A refusal that says why Resume cannot help replaces the generic paused line.
    if (status.paused && !status.inputRefusal) {
      lines.push(['paused', 'iPhone Mirroring is paused. Press Resume, or the Resume button on the screen.']);
    }
    if (status.hostFocusBorrowed) lines.push(['focus', 'A drag is borrowing the Mac’s front app and pointer.']);
    if (status.inputRefusal) lines.push(['refusal', status.inputRefusal]);
    ui.dragMode.textContent = status.dragMode === 'scroll'
      ? 'Drag scrolls (focus-free)'
      : 'Drag borrows the Mac’s pointer';
  }
  ui.banner.replaceChildren(...lines.map(([kind, text]) => {
    const item = document.createElement('li');
    item.dataset.kind = kind;
    item.textContent = text;
    return item;
  }));
  ui.banner.hidden = lines.length === 0;
  ui.resumeButton.hidden = !status?.paused;
  ui.resumeButton.disabled = !session || Boolean(status?.agentDriving);
}

/** Text the phone copied: offered to the browser's clipboard. */
function showCopiedText(text) {
  ui.clipboardText.value = text;
  ui.clipboard.hidden = false;
  if (navigator.clipboard) navigator.clipboard.writeText(text).catch(() => {});
}

const releaseInput = attachInput(ui.canvas, {
  pointer: (mask, x, y) => session && session.pointer(mask, x, y),
  key: (down, keysym) => session && session.key(down, keysym),
  paste: (text) => {
    if (!session) return;
    session.cutText(text);
    const pasting = session;
    setTimeout(() => pasting.commandKey(keysymForCharacter('v')), CLIPBOARD_SYNC_MS);
  },
});

function typeText(text) {
  if (!session) return;
  for (const character of text) {
    const keysym = character === '\n' ? KEYSYM_RETURN : keysymForCharacter(character);
    session.key(true, keysym);
    session.key(false, keysym);
  }
}

ui.tokenForm.addEventListener('submit', (event) => {
  event.preventDefault();
  const token = ui.tokenInput.value.trim();
  // It travels as a WebSocket subprotocol name, so only HTTP token characters fit.
  if (!/^[!#$%&'*+.^_`|~0-9A-Za-z-]+$/.test(token)) {
    ui.tokenError.textContent = 'That is not a serve token: paste the contents of ~/.mirroir-mcp/serve-token on the Mac.';
    return;
  }
  ui.tokenInput.value = '';
  currentToken = token;
  storeToken(token);
  everEstablished = false;
  connect();
});

$('sign-in-button').addEventListener('click', () => { signIn(); });

$('forget-token').addEventListener('click', () => {
  currentToken = null;
  storeTokens(null);
  everEstablished = false;
  clearTimeout(reconnectTimer);
  const current = session;
  session = null;
  if (current) current.stop('token forgotten');
  showStatus(null);
  if (PUBLIC) {
    showSignIn('Signed out of this tab.');
    return;
  }
  setState('idle', 'Not connected');
  showTokenForm();
});

for (const [id, digit] of Object.entries(PHONE_BUTTONS)) {
  $(`button-${id}`).addEventListener('click', () => session && session.commandKey(keysymForCharacter(digit)));
}

ui.typeForm.addEventListener('submit', (event) => {
  event.preventDefault();
  typeText(ui.typeInput.value);
  ui.typeInput.value = '';
});
$('button-return').addEventListener('click', () => typeText('\n'));

$('clipboard-copy').addEventListener('click', () => {
  if (navigator.clipboard) navigator.clipboard.writeText(ui.clipboardText.value).catch(() => {});
});
$('clipboard-close').addEventListener('click', () => { ui.clipboard.hidden = true; });

if (PUBLIC) startPublic(); else connect();
