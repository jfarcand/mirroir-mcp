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
// ABOUTME: How the page is let in on this Mac: with a one-time link, or after its owner clicks Allow there.
// ABOUTME: Talks to /connect of the loopback listener; a link's code is taken out of the address as soon as it is read.

/** Where the page asks, relative to it. */
const CONNECT_PATH = 'connect';
/** Milliseconds between two looks at whether the owner answered. */
export const ANSWER_POLL_MS = 1000;

/** The code of a one-time link, from the page's fragment; null when it has none. */
export function linkCode(hash) {
  return new URLSearchParams(hash.replace(/^#/, '')).get('link') || null;
}

async function call(fetcher, method, authorization) {
  const response = await fetcher(CONNECT_PATH, {
    method, cache: 'no-store', headers: authorization ? { Authorization: authorization } : {},
  });
  const type = response.headers.get('content-type') || '';
  const body = type.startsWith('application/json') ? await response.json() : { error: (await response.text()).trim() };
  return { status: response.status, body };
}

/** Trade a link's code for a viewer token; null when it was used or has expired. */
export async function redeemLink(fetcher, code) {
  const { status, body } = await call(fetcher, 'POST', `Mirroir-Link ${code}`);
  return status === 200 ? body.token : null;
}

/** Have the Mac ask its owner. Resolves to the token to wait on and the number both sides show. */
export async function askOwner(fetcher) {
  const { status, body } = await call(fetcher, 'POST');
  if (status !== 200) throw new Error(body.error || `status ${status}`);
  return { token: body.token, number: body.number };
}

/** Where a token stands: allowed, waiting, refused, unanswered, or unknown to this mirroir. */
export async function tokenState(fetcher, token) {
  const { status, body } = await call(fetcher, 'GET', `Bearer ${token}`);
  return status === 200 ? body.state : 'unknown';
}

/** Tell the Mac to forget a token. */
export async function forgetToken(fetcher, token) {
  await call(fetcher, 'DELETE', `Bearer ${token}`);
}
