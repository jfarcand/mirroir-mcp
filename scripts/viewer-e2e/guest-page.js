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
// ABOUTME: Checks when the guest's page connects, gives up and comes back, with a stand-in for the Mac's socket and a clock of its own.
// ABOUTME: The page, its policy and its scripts are the ones serve sends; called by guest-e2e.js with a guest who was let in.

'use strict';

const WIDTH = 30;
const HEIGHT = 65;
/** Encoding of the message that says whether the phone is paused: mirroirStatus in rfb-wire.js. */
const STATUS_ENCODING = 0x6d697273;
const WAIT_MS = 10_000;
const MINUTE = 60_000;
/** Half a minute more than what the page must show, so that a slow start changes nothing. */
const SECONDS_LEFT = (6 * 60 + 12) * 60 + 30;
/** Close codes: by the Mac with no picture to show, and cut. */
const [NO_PICTURE, CUT] = [1000, 1001];

const number = (bytes, value) => { const buffer = Buffer.alloc(bytes); buffer.writeUIntBE(value, 0, bytes); return buffer; };
const update = (x, y, width, height, encoding, body) => Buffer.concat([
  number(1, 0), number(1, 0), number(2, 1), number(2, x), number(2, y), number(2, width), number(2, height), number(4, encoding), body]);
const picture = () => update(0, 0, WIDTH, HEIGHT, 0, Buffer.alloc(WIDTH * HEIGHT * 4, 90));
const paused = (isPaused) => {
  const text = Buffer.from(JSON.stringify({ paused: isPaused }));
  return update(0, 0, 0, 0, STATUS_ENCODING, Buffer.concat([number(4, text.length), text]));
};

/** What the Mac says to each message of the page, by its position. */
function answer(socket, count) {
  if (count === 1) socket.send(Buffer.from([1, 77]));
  if (count === 2) socket.send(number(4, 0));
  if (count === 3) {
    const name = Buffer.from('iPhone');
    socket.send(Buffer.concat([number(2, WIDTH), number(2, HEIGHT), Buffer.alloc(16), number(4, name.length), name]));
  }
  if (count === 6) socket.send(picture());
}

/** One guest's window. `mac` is what its Mac answers, and can be changed while it is open. */
async function open(browser, origin, storageState, mac) {
  const context = await browser.newContext({ ignoreHTTPSErrors: true, storageState });
  const page = await context.newPage();
  const window = { page, sockets: [], asked: 0, left: [], close: () => context.close() };
  await page.clock.install();
  await page.addInitScript(() => {
    let hidden = false;
    Object.defineProperty(document, 'hidden', { get: () => hidden });
    window.setHidden = (value) => { hidden = value; document.dispatchEvent(new Event('visibilitychange')); };
  });
  let loads = 0;
  await page.route(/\/watch(\?.*)?$/, (route) => {
    loads += 1;
    if (loads === 1) return route.continue();
    const { pathname, search } = new URL(route.request().url());
    window.left.push(pathname + search);
    return route.fulfill({ contentType: 'text/html', body: '<!DOCTYPE html><title>left</title>' });
  });
  await page.route(/\/watch\/state/, (route) => {
    window.asked += 1;
    return mac.isDown ? route.abort() : route.fulfill({ json: { state: 'live', secondsLeft: SECONDS_LEFT, elsewhere: false, ...mac.reply } });
  });
  await page.routeWebSocket(/\/watch\/socket/, (socket) => {
    const connection = { socket, sent: [], isClosed: false };
    window.sockets.push(connection);
    socket.onClose(() => { connection.isClosed = true; });
    if (mac.refusal) { socket.close({ code: mac.refusal, reason: 'refused' }); return; }
    socket.onMessage((message) => { connection.sent.push(Buffer.from(message)); answer(socket, connection.sent.length); });
    socket.send(Buffer.from('RFB 003.008\n'));
  });
  await page.goto(`${origin}/watch`);
  return window;
}

async function checkGuestPage(browser, origin, storageState, browserName) {
  const until = async (what, test) => {
    const deadline = Date.now() + WAIT_MS;
    while (!(await test())) {
      if (Date.now() > deadline) throw new Error(`${browserName}: ${what}`);
      await new Promise((resolve) => setTimeout(resolve, 50));
    }
    console.log(`guest page, ${browserName}: ${what}`);
  };
  const expect = (what, ok) => until(what, async () => ok || Promise.reject(new Error(`${browserName}: ${what}`)));
  const shows = (window, text) => async () => (await window.page.locator('#status').textContent()) === text;
  const leftFor = (window, address) => async () => window.left.join() === address;
  const scenario = async (mac, steps) => {
    const window = await open(browser, origin, storageState, mac);
    try { await steps(window, mac); } finally { await window.close(); }
  };
  const watching = (mac, steps) => scenario(mac, async (window) => {
    await until('watches', shows(window, 'Watching'));
    await steps(window, mac);
  });

  await watching({}, async (window) => {
    await until('says how much time is left', async () => (await window.page.locator('#left').textContent()) === '6 h 12 min');
    const before = window.sockets[0].sent.length;
    await window.page.mouse.click(200, 300);
    await window.page.keyboard.type('hello');
    const input = window.sockets[0].sent.slice(before).filter((message) => [4, 5, 6].includes(message[0]));
    await expect('sends no click and no key', input.length === 0);
    window.sockets[0].socket.send(paused(true));
    await until('says when the owner paused', shows(window, 'Paused'));
  });
  await watching({}, async (window, mac) => {
    mac.reply = { state: 'ended' };
    window.sockets[0].socket.close({ code: CUT });
    await until('leaves for the page that says sharing has ended', leftFor(window, '/watch'));
  });
  await watching({}, async (window, mac) => {
    mac.reply = { elsewhere: true };
    window.sockets[0].socket.close({ code: CUT });
    await until('gives way to another window', leftFor(window, '/watch?stopped=elsewhere'));
    await expect('and does not fight it', window.sockets.length === 1);
  });
  await scenario({ reply: { elsewhere: true } }, (window) => until('takes over when it was just opened', shows(window, 'Watching')));
  await scenario({ refusal: NO_PICTURE }, (window) => until('says the live view is off', leftFor(window, '/watch?stopped=off')));
  await watching({}, async (window, mac) => {
    mac.isDown = true;
    window.sockets[0].socket.close({ code: CUT });
    await until('says the picture stopped', () => window.page.locator('#stopped').isVisible());
    const before = window.asked;
    for (let i = 0; i < 6; i += 1) {
      await window.page.clock.runFor(31_000);
      await window.page.waitForTimeout(50);
    }
    const tries = window.asked - before;
    await expect(`asks the Mac slowly (${tries} times in 3 minutes)`, tries >= 4 && tries <= 9);
    await expect('opens no connection before the Mac answers', window.sockets.length === 1);
    mac.isDown = false;
    await window.page.clock.runFor(31_000);
    await until('comes back by itself', shows(window, 'Watching'));
  });
  await watching({}, async (window) => {
    await window.page.evaluate(() => window.setHidden(true));
    await window.page.clock.runFor(5 * MINUTE - 1000);
    await expect('stays connected for five minutes out of sight', !window.sockets[0].isClosed);
    await window.page.clock.runFor(2000);
    await until('then disconnects', async () => window.sockets[0].isClosed);
    const before = window.asked;
    await window.page.clock.runFor(15 * MINUTE);
    await expect('and sleeps', window.asked === before && window.sockets.length === 1);
    await window.page.evaluate(() => window.setHidden(false));
    await until('until it is looked at', async () => window.sockets.length === 2 && shows(window, 'Watching')());
  });
}

module.exports = { checkGuestPage };
