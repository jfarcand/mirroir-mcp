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
// ABOUTME: Shares FakeMirroring with two people through serve's public listener: two browsers, the owner's commands and the owner's page.
// ABOUTME: A guest sees and touches nothing, End cuts one guest only, and no file serve wrote holds a link, a code or a cookie.

'use strict';

const { execFileSync, spawn } = require('child_process');
const fs = require('fs');
const http = require('http');
const path = require('path');
const { chromium, webkit } = require('@playwright/test');
const { checkGuestPage } = require('./guest-page.js');

const BINARY = process.env.MIRROIR_BINARY;
const ORIGIN = process.env.PUBLIC_ORIGIN;
const SERVE_HOME = process.env.SERVE_HOME;
const SERVE_LOG = process.env.SERVE_LOG;
const MCP_URL = process.env.MCP_URL;
const TOKEN = fs.readFileSync(process.env.TOKEN_FILE, 'utf8').trim();
const ENVIRONMENT = { ...process.env, CFFIXED_USER_HOME: SERVE_HOME, MIRROIR_SETTINGS_FILE: path.join(SERVE_HOME, 'settings.json') };

/** The first screen read compiles Vision's model on macOS 27, close to a minute. */
const SCREEN_TIMEOUT_MS = 180_000;
const STEP_TIMEOUT_MS = 30_000;
/** A guest's page learns of the end well within this. */
const END_TIMEOUT_MS = 10_000;
/** The screen General opens on FakeMirroring shows this row. */
const GENERAL_OPENED = 'Keyboard';
const OWNER_PAGE = `${ORIGIN}/owner/sharing`;

/** Everything that must be in no file. */
const secrets = new Map();
const fail = (message) => { throw new Error(message); };
const check = (ok, what) => { if (!ok) fail(what); console.log(`guest e2e: ${what}`); };
const run = (...args) => execFileSync(BINARY, args, { encoding: 'utf8', env: ENVIRONMENT, cwd: SERVE_HOME });

/** A command that stays open, and what it printed. */
function start(...args) {
  const child = spawn(BINARY, args, { env: ENVIRONMENT, cwd: SERVE_HOME, stdio: ['pipe', 'pipe', 'inherit'] });
  let text = '';
  child.stdout.on('data', (data) => { text += data; });
  const until = async (pattern) => {
    const deadline = Date.now() + STEP_TIMEOUT_MS;
    while (Date.now() < deadline) {
      const match = text.match(pattern);
      if (match) return match;
      await new Promise((resolve) => setTimeout(resolve, 50));
    }
    return fail(`\`${args.join(' ')}\` did not print ${pattern}:\n${text}`);
  };
  return { until, stop: () => child.kill('SIGTERM') };
}

async function callTool(name, args) {
  const response = await fetch(MCP_URL, {
    method: 'POST',
    headers: { Authorization: `Bearer ${TOKEN}`, 'Content-Type': 'application/json', Accept: 'application/json' },
    body: JSON.stringify({ jsonrpc: '2.0', id: 1, method: 'tools/call', params: { name, arguments: args } }),
  });
  if (!response.ok) fail(`${name}: HTTP ${response.status}`);
  return (await response.json()).result.content.map((item) => item.text || '').join('\n');
}

const screenText = () => callTool('describe_screen', { omit_screenshot: true });

async function generalOnScreen() {
  const deadline = Date.now() + SCREEN_TIMEOUT_MS;
  let text = '';
  while (Date.now() < deadline) {
    text = await screenText();
    const match = text.match(/- "General" at \((\d+), (\d+)\)/);
    if (match) return { x: Number(match[1]), y: Number(match[2]) };
  }
  return fail(`FakeMirroring's Settings screen is not showing:\n${text}`);
}

const heading = (page, text) => page.getByRole('heading', { name: text, exact: true }).waitFor({ timeout: STEP_TIMEOUT_MS });
const watching = (page) => page.waitForFunction(() => document.getElementById('status')?.textContent === 'Watching', null, { timeout: STEP_TIMEOUT_MS });

async function keepCookies(context, who) {
  for (const cookie of await context.cookies()) secrets.set(`${who}'s ${cookie.name} cookie`, cookie.value);
}

function share(name) {
  const link = run('share', 'add', name, '--for', '2h').match(/https:\/\/\S+/)?.[0] || fail(`no link for ${name}`);
  secrets.set(`${name}'s link`, new URL(link).searchParams.get('t') || fail(`no token in ${name}'s link`));
  return link;
}

/** `name` opens the link, and types the code the owner reads from the command. */
async function join(browser, name, link) {
  const context = await browser.newContext({ ignoreHTTPSErrors: true });
  const page = await context.newPage();
  await page.goto(link);
  const asks = () => /waiting for you/i.test(run('share', 'list'));
  check(!asks(), `loading ${name}'s link asks the owner nothing`);
  await page.getByRole('button', { name: 'Continue' }).click();
  const mark = (await page.locator('.mark').innerText()).trim();
  check(asks(), `${name} pressing Continue does`);
  const admit = start('share', 'admit', name);
  try {
    const [, ownersMark] = await admit.until(/It must be\s+(\S+)/);
    const [, code] = await admit.until(/Then read them this code\s+(\d{3} \d{3})/);
    secrets.set(`${name}'s code`, code);
    check(ownersMark === mark, `${name}'s page and the Mac show the same mark`);
    await page.locator('input.digits').fill(code === '000 000' ? '111 111' : '000 000');
    await page.getByRole('button', { name: 'Watch' }).click();
    await page.getByRole('alert').waitFor({ timeout: STEP_TIMEOUT_MS });
    await keepCookies(context, `${name} waiting`);
    await page.locator('input.digits').fill(code);
    await page.getByRole('button', { name: 'Watch' }).click();
    await admit.until(new RegExp(`${name} is in`));
  } finally {
    admit.stop();
  }
  await watching(page);
  await page.waitForFunction(() => {
    const canvas = document.getElementById('screen');
    if (canvas.width === 0) return false;
    const data = canvas.getContext('2d').getImageData(0, 0, canvas.width, canvas.height).data;
    const colours = new Set();
    for (let i = 0; i < data.length; i += 4 * 997) colours.add((data[i] << 16) | (data[i + 1] << 8) | data[i + 2]);
    return colours.size > 3;
  }, null, { timeout: STEP_TIMEOUT_MS, polling: 250 });
  await keepCookies(context, name);
  check(true, `${name} sees the iPhone`);
  return { context, page };
}

async function signInOwner(browser) {
  const context = await browser.newContext({ ignoreHTTPSErrors: true });
  const page = await context.newPage();
  await page.goto(OWNER_PAGE);
  const approve = start('auth', 'approve');
  try {
    await page.getByRole('button', { name: 'Sign in' }).click();
    const [, code] = await approve.until(/Code\s+([A-Z]{4}-[A-Z]{4})/);
    secrets.set("the owner's sign-in code", code);
    await keepCookies(context, 'the owner waiting');
    await page.getByLabel('Code shown on your Mac').fill(code);
    await page.getByRole('button', { name: 'Sign in' }).click();
    await heading(page, 'Robin and Priya are watching');
  } finally {
    approve.stop();
  }
  await keepCookies(context, 'the owner');
  for (const input of await page.locator('input[name="token"]').all()) secrets.set("the owner page's form token", await input.inputValue());
  check(true, 'the owner signs in and sees both guests');
  return { context, page };
}

/** A link on another site opens the page, without a button to press and with nothing unfolded. */
async function openFromAnotherSite(owner) {
  const site = http.createServer((request, response) => {
    response.writeHead(200, { 'content-type': 'text/html' });
    response.end(`<a href="${OWNER_PAGE}#:~:text=Each%20person%20will%20need%20a%20new%20link">go</a>`);
  });
  await new Promise((resolve) => site.listen(0, '127.0.0.1', resolve));
  try {
    const page = await owner.context.newPage();
    await page.goto(`http://127.0.0.1:${site.address().port}/`);
    await page.click('a');
    await page.waitForURL(`${ORIGIN}/**`);
    const armed = await page.locator('details[open], form button.danger').count();
    check(armed === 0, 'a page another site opened has nothing to press by mistake');
    await page.close();
  } finally {
    site.close();
  }
}

function filesUnder(directory) {
  return fs.readdirSync(directory, { withFileTypes: true }).flatMap((entry) => {
    const file = path.join(directory, entry.name);
    return entry.isDirectory() ? filesUnder(file) : entry.isFile() ? [file] : [];
  });
}

/** No file holds what lets somebody in, and only the owner reads what sharing keeps. */
function checkFiles() {
  const files = [SERVE_LOG, ...filesUnder(path.join(SERVE_HOME, '.mirroir-mcp'))];
  const sharing = files.filter((file) => file.includes('/sharing/'));
  if (sharing.length === 0 || secrets.size < 8) fail(`too little to check: ${files}, ${[...secrets.keys()]}`);
  for (const file of files) {
    const text = fs.readFileSync(file, 'latin1');
    for (const [what, value] of secrets) {
      const plain = value.replace(/[ -]/g, '');
      // Six digits also end longer numbers.
      const isDigits = /^\d+$/.test(plain);
      const found = text.includes(value) || (isDigits ? new RegExp(`(?<![\\d.])${plain}(?!\\d)`).test(text) : text.includes(plain));
      if (found) fail(`${path.basename(file)} holds ${what}`);
    }
  }
  for (const file of sharing) {
    if ((fs.statSync(file).mode & 0o077) !== 0) fail(`others can read ${path.basename(file)}`);
  }
  console.log(`guest e2e: none of ${secrets.size} secrets is in any of ${files.length} files`);
}

/** What every open page shows, for the log of a failed run. */
async function showPages(browsers) {
  for (const page of browsers.flatMap((browser) => browser.contexts()).flatMap((context) => context.pages())) {
    const text = await page.locator('body').innerText().catch((error) => String(error));
    const canvas = await page.evaluate(() => { const at = document.getElementById('screen'); return at && [at.width, at.height]; }).catch(String);
    // The last part of a link lets somebody in.
    console.error(`guest e2e: ${new URL(page.url()).pathname.replace(/^\/share\/.*/, '/share/...')} (canvas ${canvas}):\n${text}`);
  }
}

async function main() {
  const general = await generalOnScreen();
  const browsers = [await chromium.launch({ channel: process.env.VIEWER_E2E_CHANNEL || undefined }), await webkit.launch()];
  try {
    const robin = await join(browsers[0], 'Robin', share('Robin'));
    const priya = await join(browsers[1], 'Priya', share('Priya'));

    const box = (await robin.page.locator('#screen').boundingBox()) || fail('the canvas has no box');
    const [, width] = (await callTool('get_orientation', {})).match(/window: (\d+)x\d+/) || fail('no window size');
    const scale = box.width / Number(width);
    // Twice, as a freshly launched FakeMirroring may take a first click as focus only.
    for (let i = 0; i < 2; i += 1) await robin.page.mouse.click(box.x + general.x * scale, box.y + general.y * scale);
    await robin.page.keyboard.type('hello');
    const after = await screenText();
    check(after.includes('General') && !after.includes(GENERAL_OPENED), 'what a guest clicks and types reaches nothing');

    const curious = await robin.context.newPage();
    await curious.goto(OWNER_PAGE);
    check(!(await curious.content()).includes('Priya'), 'a guest learns nothing from the owner\'s page');
    await curious.close();

    const owner = await signInOwner(browsers[0]);
    await openFromAnotherSite(owner);
    const pressed = Date.now();
    await owner.page.getByRole('button', { name: 'End the share of Robin' }).click();
    await robin.page.getByRole('heading', { name: 'Sharing has ended' }).waitFor({ timeout: END_TIMEOUT_MS });
    console.log(`guest e2e: Robin's page said so ${Date.now() - pressed} ms after End was pressed`);
    await heading(owner.page, 'Priya is watching');
    check(await priya.page.locator('#status').innerText() === 'Watching', 'Priya goes on watching');
    await robin.page.goto(`${ORIGIN}/watch`);
    await heading(robin.page, 'Sharing has ended');

    for (const [index, browser] of browsers.entries()) {
      await checkGuestPage(browser, ORIGIN, await priya.context.storageState(), ['chromium', 'webkit'][index]);
    }
    run('share', 'stop');
    await priya.page.getByRole('heading', { name: 'Sharing has ended' }).waitFor({ timeout: END_TIMEOUT_MS });
    check(true, 'stopping all sharing ends Priya\'s too');
    checkFiles();
  } catch (error) {
    await showPages(browsers);
    throw error;
  } finally {
    for (const browser of browsers) await browser.close();
  }
}

main().then(() => process.exit(0), (error) => {
  console.error(`guest e2e: FAILED: ${error.message}`);
  process.exit(1);
});
