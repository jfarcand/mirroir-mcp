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
// ABOUTME: The guest's page: shows the iPhone's picture, sends nothing to it, and says when it stops.
// ABOUTME: The browser's cookie opens the connection; this script holds no secret. It asks the Mac before it connects again.

import { Painter, h264Supported } from './painter.js';
import { RFBSession } from './rfb-session.js';

/** The close code of a connection the Mac ended by itself. One that is cut or lost has another. */
const NORMAL = 1000;
/** A window opened less than this long ago takes another one's place, also when its first tries fail. */
const JUST_OPENED_MS = 10 * 1000;
/** Seconds between tries, longest last. */
const RETRY_DELAYS = [1, 2, 4, 8, 15, 30];
/** A page nobody looks at for this long disconnects, and comes back when it is looked at. */
const HIDDEN_LIMIT_MS = 5 * 60 * 1000;
/** How often the time left is asked again: the owner may give more. */
const ASK_AGAIN_MS = 5 * 60 * 1000;
const TIME_LEFT_MS = 15 * 1000;

const $ = (id) => document.getElementById(id);
const ui = {
  canvas: $('screen'), status: $('status'), watching: $('watching'), stopped: $('stopped'), left: $('left'),
};

/** Bytes of a window's name: as many as HostCookie.freshValue takes, whose form the Mac expects. */
const PAGE_NAME_BYTES = 32;
/** This window's own name, so that the Mac can tell it from another window of the same browser. */
const PAGE = btoa(String.fromCharCode(...crypto.getRandomValues(new Uint8Array(PAGE_NAME_BYTES))))
  .replaceAll('+', '-').replaceAll('/', '_').replaceAll('=', '');

let session = null;
let everWatched = false;
let attempt = 0;
let retryTimer = null;
let hiddenTimer = null;
let hiddenSince = 0;
/** Disconnected because nobody was looking. */
let away = false;
let endsAt = null;
let videoEnabled = null;

const painter = new Painter(ui.canvas, () => { if (session) session.disableVideo(); });

function show(text, kind) {
  ui.status.textContent = text;
  ui.status.className = `status ${kind}`;
}

function showStopped(stopped) {
  ui.watching.hidden = stopped;
  ui.stopped.hidden = !stopped;
  ui.canvas.classList.toggle('stale', stopped);
}

/** `seconds` in the two largest units that matter. */
function duration(seconds) {
  const minutes = Math.floor(seconds / 60);
  const [days, hours] = [Math.floor(minutes / 1440), Math.floor((minutes % 1440) / 60)];
  if (days > 0) return `${days} ${days === 1 ? 'day' : 'days'}${hours ? ` ${hours} h` : ''}`;
  if (hours > 0) return `${hours} h${minutes % 60 ? ` ${minutes % 60} min` : ''}`;
  return minutes > 0 ? `${minutes} min` : 'Less than a minute';
}

function showTimeLeft() {
  if (endsAt !== null) ui.left.textContent = duration(Math.max(0, (endsAt - Date.now()) / 1000));
}

/** Leave for a page that says what happened; it runs no script, so nothing comes back from there by itself. */
function leave(why) {
  location.replace(why ? `/watch?stopped=${why}` : '/watch');
}

/** What the Mac says of this browser now. Throws when it does not answer. */
async function ask() {
  const response = await fetch(`/watch/state?page=${PAGE}`, { cache: 'no-store' });
  if (!response.ok) throw new Error(`state ${response.status}`);
  const reply = await response.json();
  if (typeof reply.secondsLeft === 'number') endsAt = Date.now() + reply.secondsLeft * 1000;
  showTimeLeft();
  return reply;
}

/** Whether the guest has just opened this window and it has shown nothing yet. */
const isJustOpened = () => !everWatched && performance.now() < JUST_OPENED_MS;

/**
 * Ask the Mac, then connect if this browser may still watch. Only a window the
 * guest has just opened takes another one's place.
 */
async function join() {
  clearTimeout(retryTimer);
  let reply;
  try {
    reply = await ask();
  } catch {
    tryLater();
    return;
  }
  if (away || session) return;
  if (reply.state !== 'live') {
    leave();
    return;
  }
  if (reply.elsewhere && !isJustOpened()) {
    leave('elsewhere');
    return;
  }
  if (videoEnabled === null) videoEnabled = await h264Supported();
  if (away || session) return;
  connect();
}

function tryLater() {
  if (away) return;
  show('Reconnecting', 'wait');
  showStopped(true);
  clearTimeout(retryTimer);
  retryTimer = setTimeout(join, RETRY_DELAYS[Math.min(attempt, RETRY_DELAYS.length - 1)] * 1000);
  attempt += 1;
}

function connect() {
  const current = new RFBSession({
    url: `wss://${location.host}/watch/socket?page=${PAGE}`, token: null, painter, video: { enabled: videoEnabled },
    callbacks: {
      onEstablished: () => {
        everWatched = true;
        attempt = 0;
        show('Watching', 'on');
        showStopped(false);
      },
      onResize: () => {},
      onName: () => {},
      onCutText: () => {},
      onStatus: (status) => { if (session === current) show(status.paused ? 'Paused' : 'Watching', status.paused ? 'wait' : 'on'); },
      onClosed: ({ code }) => closed(current, code),
    },
  });
  session = current;
  current.start();
}

function closed(which, code) {
  if (which !== session) return;
  session = null;
  if (!everWatched && code === NORMAL) {
    // The Mac let this browser connect and had no picture to show.
    leave('off');
    return;
  }
  if (attempt === 0 && !away) {
    // At once, because sharing may just have ended, or another window may have taken over.
    attempt = 1;
    show('Reconnecting', 'wait');
    showStopped(true);
    join();
    return;
  }
  tryLater();
}

function goAway() {
  away = true;
  clearTimeout(retryTimer);
  const current = session;
  session = null;
  if (current) current.stop('nobody is looking');
  show('Reconnecting', 'wait');
}

function visibilityChanged() {
  clearTimeout(hiddenTimer);
  if (document.hidden) {
    hiddenSince = Date.now();
    hiddenTimer = setTimeout(goAway, HIDDEN_LIMIT_MS);
    return;
  }
  // A device that slept ran no timer.
  if (!away && hiddenSince && Date.now() - hiddenSince >= HIDDEN_LIMIT_MS) goAway();
  hiddenSince = 0;
  if (!away) return;
  away = false;
  attempt = 0;
  join();
}

document.addEventListener('visibilitychange', visibilityChanged);
// A page the browser kept whole and shows again has a connection that is long gone.
window.addEventListener('pageshow', (event) => { if (event.persisted) location.reload(); });
setInterval(showTimeLeft, TIME_LEFT_MS);
setInterval(() => { if (session && !document.hidden) ask().catch(() => {}); }, ASK_AGAIN_MS);
if (document.hidden) visibilityChanged();
join();
