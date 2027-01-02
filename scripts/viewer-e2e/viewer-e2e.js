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
// ABOUTME: Drives the viewer page in a headless browser: one-time link, a non-blank frame, then a click on FakeMirroring's "General".
// ABOUTME: The screen change is checked server-side, by describe_screen through the same serve's /mcp; run by viewer-e2e.sh.

'use strict';

const { execFileSync } = require('child_process');
const fs = require('fs');
const { chromium } = require('@playwright/test');

const VIEWER_PORT = process.env.VIEWER_PORT;
const BINARY = process.env.MIRROIR_BINARY;
const MCP_URL = process.env.MCP_URL;
const TOKEN_FILE = process.env.TOKEN_FILE;
const TOKEN = fs.readFileSync(TOKEN_FILE, 'utf8').trim();
// "chrome" uses the installed Google Chrome, whose WebCodecs decode H.264;
// Playwright's own Chromium has no H.264 decoder, so the page takes JPEG.
const CHANNEL = process.env.VIEWER_E2E_CHANNEL || undefined;

/** The first screen read compiles Vision's model on macOS 27, close to a minute. */
const FIRST_READ_TIMEOUT_MS = 180_000;
const SCREEN_CHANGE_TIMEOUT_MS = 20_000;
const CONNECT_TIMEOUT_MS = 30_000;
/** The screen General opens on FakeMirroring shows this row. */
const GENERAL_OPENED = 'Keyboard';

async function callTool(name, args) {
  const response = await fetch(MCP_URL, {
    method: 'POST',
    headers: { Authorization: `Bearer ${TOKEN}`, 'Content-Type': 'application/json', Accept: 'application/json' },
    body: JSON.stringify({ jsonrpc: '2.0', id: 1, method: 'tools/call', params: { name, arguments: args } }),
  });
  if (!response.ok) throw new Error(`${name}: HTTP ${response.status} ${await response.text()}`);
  const body = await response.json();
  return body.result.content.filter((item) => item.type === 'text').map((item) => item.text).join('\n');
}

const readScreen = () => callTool('describe_screen', { omit_screenshot: true });

/** Poll the screen until `test` passes on its text; the last text is returned either way. */
async function waitForScreen(test, timeoutMs) {
  const deadline = Date.now() + timeoutMs;
  let text = '';
  do {
    text = await readScreen();
    if (test(text)) return { ok: true, text };
    await new Promise((resolve) => setTimeout(resolve, 500));
  } while (Date.now() < deadline);
  return { ok: false, text };
}

function elementPoint(text, label) {
  const match = text.match(new RegExp(`- "${label}" at \\((\\d+), (\\d+)\\)`));
  return match ? { x: Number(match[1]), y: Number(match[2]) } : null;
}

const fail = (message) => { throw new Error(message); };

/** The page's address with a code that works once, from the command an owner runs. */
const oneTimeLink = () => execFileSync(
  BINARY, ['viewer', '--print', '--viewer-port', VIEWER_PORT, '--token-file', TOKEN_FILE], { encoding: 'utf8' },
).trim();

/** A connected viewer page with a frame on its canvas. */
async function openViewer(browser, withoutWebCodecs) {
  // A context of its own: Playwright opens a second page only in a context it was asked for.
  const page = await (await browser.newContext()).newPage();
  page.on('console', (message) => console.log(`[page] ${message.text()}`));
  if (withoutWebCodecs) await page.addInitScript(() => { delete window.VideoDecoder; });
  // Record every PointerEvent (type 5) the page sends: mask, x, y.
  await page.addInitScript(() => {
    window.sentPointers = [];
    const send = WebSocket.prototype.send;
    WebSocket.prototype.send = function record(data) {
      if (data instanceof Uint8Array && data.length === 6 && data[0] === 5) {
        window.sentPointers.push([data[1], (data[2] << 8) | data[3], (data[4] << 8) | data[5]]);
      }
      return send.call(this, data);
    };
  });
  await page.goto(oneTimeLink());
  await page.waitForSelector('body[data-state="connected"]', { timeout: CONNECT_TIMEOUT_MS });
  if (new URL(page.url()).hash !== '') fail('the one-time code stayed in the address');
  const stored = await page.evaluate(() => JSON.stringify(localStorage));
  if (stored.includes(TOKEN)) fail('the serve token reached the page');
  // A real frame has many colours; a blank or unpainted canvas has one or two.
  await page.waitForFunction(() => {
    const canvas = document.getElementById('screen');
    if (canvas.width === 0) return false;
    const data = canvas.getContext('2d').getImageData(0, 0, canvas.width, canvas.height).data;
    const colours = new Set();
    for (let i = 0; i < data.length; i += 4 * 997) colours.add((data[i] << 16) | (data[i + 1] << 8) | data[i + 2]);
    return colours.size > 3;
  }, null, { timeout: CONNECT_TIMEOUT_MS, polling: 250 });
  const decoder = await page.evaluate(() => document.body.dataset.decoder);
  console.log(`viewer e2e: a frame is on the canvas (decoder: ${decoder})`);
  return page;
}

async function main() {
  const before = await waitForScreen((text) => elementPoint(text, 'General') !== null, FIRST_READ_TIMEOUT_MS);
  if (!before.ok) fail(`FakeMirroring's Settings screen is not showing:\n${before.text}`);
  const general = elementPoint(before.text, 'General');
  const orientation = await callTool('get_orientation', {});
  const size = orientation.match(/window: (\d+)x(\d+)/) || fail(`no window size in: ${orientation}`);
  const windowWidth = Number(size[1]);

  const browser = await chromium.launch({ channel: CHANNEL });
  try {
    // Without WebCodecs the page must not ask for H.264, and draws Tight JPEG.
    const jpegPage = await openViewer(browser, true);
    const jpegDecoder = await jpegPage.evaluate(() => document.body.dataset.decoder);
    if (jpegDecoder !== 'jpeg') fail(`without WebCodecs the page chose ${jpegDecoder}`);
    await jpegPage.close();

    const page = await openViewer(browser, false);
    const decoder = await page.evaluate(() => document.body.dataset.decoder);
    if (process.env.VIEWER_E2E_SCREENSHOT) await page.screenshot({ path: process.env.VIEWER_E2E_SCREENSHOT });
    const box = (await page.locator('#screen').boundingBox()) || fail('the canvas has no box');
    const scale = box.width / windowWidth;
    const click = () => page.mouse.click(box.x + general.x * scale, box.y + general.y * scale);
    await click();
    // The click reached the socket as a press and a release on General's pixel.
    const width = await page.evaluate(() => document.getElementById('screen').width);
    const expected = [general.x * width / windowWidth, general.y * width / windowWidth];
    const sent = await page.evaluate(() => window.sentPointers);
    const near = ([, x, y]) => Math.abs(x - expected[0]) <= 1 && Math.abs(y - expected[1]) <= 1;
    if (!sent.some((p) => p[0] === 1 && near(p)) || !sent.some((p) => p[0] === 0 && near(p))) {
      fail(`the click was not sent at General's pixel ${expected}: ${JSON.stringify(sent)}`);
    }
    let after = await waitForScreen((text) => text.includes(GENERAL_OPENED), SCREEN_CHANGE_TIMEOUT_MS);
    if (!after.ok) {
      // A freshly launched FakeMirroring may take the first click as focus only.
      await click();
      after = await waitForScreen((text) => text.includes(GENERAL_OPENED), SCREEN_CHANGE_TIMEOUT_MS);
    }
    if (!after.ok) {
      const banner = await page.locator('#banner').innerText();
      fail(`the click on General did not open it.\nBanner: ${banner}\nScreen:\n${after.text}`);
    }
    // Sign out ends every page of this browser, not only the one it is clicked on.
    const secondPage = await page.context().newPage();
    await secondPage.goto(new URL('/', page.url()).href);
    await secondPage.waitForSelector('body[data-state="connected"]', { timeout: CONNECT_TIMEOUT_MS });
    await page.click('#forget-token');
    await secondPage.waitForSelector('body[data-state="idle"]', { timeout: CONNECT_TIMEOUT_MS });
    console.log(`viewer e2e: passed; the click opened General (decoder: ${decoder})`);
  } finally {
    await browser.close();
  }
}

main().catch((error) => {
  console.error(`viewer e2e: FAILED: ${error.message}`);
  process.exit(1);
});
