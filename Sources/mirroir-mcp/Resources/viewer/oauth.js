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
// ABOUTME: The viewer page's OAuth client in public mode: PKCE (RFC 7636), the authorize URL, the callback and token calls.
// ABOUTME: No DOM and no storage here; app.js owns the page. Tokens travel in POST bodies only, never in a URL.

/** The viewer page's built-in client at the server. */
export const CLIENT_ID = 'mirroir-viewer';
/** The scope a viewer token carries. */
export const SCOPE = 'viewer';
/** Where the public listener serves the page. */
export const VIEWER_PATH = '/viewer/';

/** Whether the page runs on the public HTTPS listener, where it signs in with OAuth. */
export function isPublicMode(location) {
  return location.protocol === 'https:' && location.pathname.startsWith(VIEWER_PATH);
}

/** The URLs of one server, all derived from the page's origin. */
export function endpoints(origin) {
  return {
    authorize: `${origin}/oauth/authorize`,
    token: `${origin}/oauth/token`,
    resource: `${origin}/rfb`,
    redirect: `${origin}${VIEWER_PATH}`,
  };
}

/** `bytes` as base64url without padding. */
export function base64url(bytes) {
  let binary = '';
  for (const byte of bytes) binary += String.fromCharCode(byte);
  return btoa(binary).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}

/** 32 random bytes as base64url: a PKCE verifier (43 characters) or a state. */
export function randomValue(cryptoSource) {
  const bytes = new Uint8Array(32);
  cryptoSource.getRandomValues(bytes);
  return base64url(bytes);
}

/** The S256 code challenge of `verifier`. */
export async function challengeFor(verifier, subtle) {
  const digest = await subtle.digest('SHA-256', new TextEncoder().encode(verifier));
  return base64url(new Uint8Array(digest));
}

/** The authorization request the page sends the browser to. */
export function authorizeURL(origin, challenge, state) {
  const urls = endpoints(origin);
  const query = new URLSearchParams({
    response_type: 'code',
    client_id: CLIENT_ID,
    redirect_uri: urls.redirect,
    scope: SCOPE,
    resource: urls.resource,
    code_challenge: challenge,
    code_challenge_method: 'S256',
    state,
  });
  return `${urls.authorize}?${query}`;
}

/**
 * What the query the server sent the browser back with says:
 * `{ kind: 'none' }` when it is no authorization response,
 * `{ kind: 'error', message }` when it refused or cannot be trusted,
 * `{ kind: 'code', code }` otherwise. The issuer (RFC 9207) and the state
 * must both be this page's own.
 */
export function readCallback(search, origin, expectedState) {
  const params = new URLSearchParams(search);
  const code = params.get('code');
  const error = params.get('error');
  if (code === null && error === null) return { kind: 'none' };
  if (params.get('iss') !== origin) return { kind: 'error', message: 'The answer did not come from this server.' };
  if (!expectedState || params.get('state') !== expectedState) {
    return { kind: 'error', message: 'The answer does not match a sign-in started on this page.' };
  }
  if (error !== null) {
    return { kind: 'error', message: error === 'access_denied' ? 'Access was denied.' : `Sign-in failed (${error}).` };
  }
  return { kind: 'code', code };
}

/** Exchange an authorization code for tokens. */
export function exchangeCode(fetchFn, origin, code, verifier) {
  return tokenRequest(fetchFn, origin, {
    grant_type: 'authorization_code',
    code,
    redirect_uri: endpoints(origin).redirect,
    client_id: CLIENT_ID,
    code_verifier: verifier,
    resource: endpoints(origin).resource,
  });
}

/** Trade a refresh token for new tokens; the old refresh token stops working. */
export function refreshTokens(fetchFn, origin, refreshToken) {
  return tokenRequest(fetchFn, origin, {
    grant_type: 'refresh_token',
    refresh_token: refreshToken,
    client_id: CLIENT_ID,
  });
}

/** POST a form to the token endpoint; resolves to `{ accessToken, refreshToken, expiresAt }`. */
async function tokenRequest(fetchFn, origin, fields) {
  const response = await fetchFn(endpoints(origin).token, {
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams(fields).toString(),
    credentials: 'omit',
    cache: 'no-store',
  });
  const body = await response.json().catch(() => ({}));
  if (!response.ok || typeof body.access_token !== 'string') {
    throw new Error(body.error || `HTTP ${response.status}`);
  }
  return {
    accessToken: body.access_token,
    refreshToken: typeof body.refresh_token === 'string' ? body.refresh_token : null,
    expiresAt: Date.now() + (Number(body.expires_in) || 0) * 1000,
  };
}
