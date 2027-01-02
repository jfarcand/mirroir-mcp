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
// ABOUTME: The viewer page's controller: sign-in (the owner's yes on loopback, OAuth on the public listener), the connection,
// ABOUTME: reconnects, banner and buttons. Tokens live in the browser's storage, never in a URL or the console.

import { Painter, h264Supported } from './painter.js';
import { RFBSession } from './rfb-session.js';
import { KEYSYM_RETURN, attachInput, keysymForCharacter } from './input.js';
import {
  authorizeURL, challengeFor, exchangeCode, isPublicMode, randomValue, readCallback, refreshTokens,
} from './oauth.js';
import { ANSWER_POLL_MS, askOwner, forgetToken, linkCode, redeemLink, tokenState } from './access.js';

/** Storage key of the token the socket presents: a viewer token on this Mac, or an OAuth access token. */
const TOKEN_KEY = 'mirroir.viewer.token';
/** sessionStorage keys of the OAuth refresh token, the access token's expiry, and a sign-in in progress. */
const REFRESH_KEY = 'mirroir.viewer.refresh';
const EXPIRY_KEY = 'mirroir.viewer.expiry';
const PENDING_KEY = 'mirroir.viewer.pending';
/** On the public listener the page signs in with OAuth; on loopback the Mac's owner lets it in. */
const PUBLIC = isPublicMode(location);
/**
 * A viewer token is kept for every tab, so the Mac asks once per browser: it
 * lives in serve's memory and is worth nothing once serve restarts. OAuth
 * tokens stay in their tab.
 */
const storage = () => (PUBLIC ? sessionStorage : localStorage);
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
  signIn: $('sign-in'),
  signInMessage: $('sign-in-message'),
  signInButton: $('sign-in-button'),
  askNumber: $('ask-number'),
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
    return storage().getItem(key);
  } catch {
    return null;
  }
}

function store(key, value) {
  try {
    if (value === null) storage().removeItem(key); else storage().setItem(key, value);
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

/** Offer to have the Mac ask; it never asks on its own, so a page someone else opened puts nothing on the Mac. */
function showConnect(message) {
  setState('idle', 'Not connected');
  ui.askNumber.hidden = true;
  ui.signInButton.hidden = false;
  ui.signInButton.textContent = 'Connect';
  ui.signInMessage.textContent = message || 'See and use the iPhone from this browser. The Mac asks you once.';
  ui.signIn.hidden = false;
}

/** Keep a viewer token, or forget it. */
function keepToken(token) {
  currentToken = token;
  storeToken(token);
}

/** This Mac: use the link the page was opened with, the token this browser has, or offer to ask. */
async function startLocal() {
  const code = linkCode(location.hash);
  if (code) {
    history.replaceState(null, '', location.pathname);
    try {
      const token = await redeemLink(fetch, code);
      if (token) keepToken(token);
      else if (!currentToken) {
        showConnect('This link was already used, or is more than a minute old. Connect to ask the Mac instead.');
        return;
      }
    } catch (error) {
      showConnect(`mirroir did not answer (${error.message}).`);
      return;
    }
  }
  connect();
}

/** The token whose answer the page waits for; null when it waits for none. */
let awaitedToken = null;

/** Have the Mac ask its owner, and wait for the answer. */
async function askMac() {
  ui.signInButton.hidden = true;
  let asked;
  try {
    asked = await askOwner(fetch);
  } catch (error) {
    showConnect(error.message);
    return;
  }
  setState('connecting', 'Waiting for the Mac…');
  ui.signInMessage.textContent = 'Click Allow on the Mac, if its window shows this number:';
  ui.askNumber.textContent = asked.number;
  ui.askNumber.hidden = false;
  awaitedToken = asked.token;
  for (;;) {
    await new Promise((resolve) => { setTimeout(resolve, ANSWER_POLL_MS); });
    let state;
    try {
      state = await tokenState(fetch, asked.token);
    } catch {
      state = 'unknown';
    }
    // Signed out meanwhile: the answer is for nobody.
    if (awaitedToken !== asked.token) return;
    if (state === 'waiting') continue;
    awaitedToken = null;
    if (state === 'allowed') {
      keepToken(asked.token);
      everEstablished = false;
      connect();
    } else {
      showConnect({
        refused: 'The Mac answered Don’t Allow.',
        unanswered: 'Nobody answered on the Mac.',
      }[state] || 'mirroir restarted before the answer. Try again.');
    }
    return;
  }
}

function setState(state, text) {
  document.body.dataset.state = state;
  ui.connection.textContent = text;
  for (const button of document.querySelectorAll('[data-needs-connection]')) {
    button.disabled = state !== 'connected';
  }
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

/** Whether this Mac's serve still knows the token. When it does not, the page offers to ask again. */
async function stillAllowed() {
  try {
    if (await tokenState(fetch, currentToken) === 'allowed') return true;
  } catch {
    // serve does not answer: the socket fails too, and its retry comes back here.
    return true;
  }
  // Another page of this browser may have been let in since: its token stays.
  if (readStored(TOKEN_KEY) === currentToken) storeToken(null);
  currentToken = null;
  showConnect(everEstablished ? 'Signed out, or mirroir restarted. Connect to ask the Mac again.' : null);
  return false;
}

async function connect() {
  clearTimeout(reconnectTimer);
  if (PUBLIC && currentToken && Number(readStored(EXPIRY_KEY)) <= Date.now()) await refreshAccess();
  if (!currentToken) {
    if (PUBLIC) {
      showSignIn('The session ended. Sign in again.');
      return;
    }
    showConnect();
    return;
  }
  if (!PUBLIC && !(await stillAllowed())) return;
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
    showConnect(`The viewer did not connect (${reason}). Check that serve runs with --viewer.`);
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

ui.signInButton.addEventListener('click', () => { if (PUBLIC) signIn(); else askMac(); });

$('forget-token').addEventListener('click', () => {
  const known = currentToken || awaitedToken;
  if (!PUBLIC && known) forgetToken(fetch, known).catch(() => {});
  awaitedToken = null;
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
  showConnect('Signed out of this browser.');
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

// A link opened in the tab that already shows the page changes only the fragment: load the page with it.
if (!PUBLIC) addEventListener('hashchange', () => { if (linkCode(location.hash)) location.reload(); });

if (PUBLIC) startPublic(); else startLocal();
