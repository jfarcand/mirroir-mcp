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
// ABOUTME: One RFB session over the viewer's WebSocket: the 3.8 handshake with mirroir's token security type, then updates.
// ABOUTME: Reads FramebufferUpdate rectangles, resizes, the desktop name, mirroir's status and the phone's copied text.

import {
  ByteQueue, Encoding, PROTOCOL_VERSION, SECURITY_MIRROIR_TOKEN, StreamClosed,
  clientCutText, decodeLatin1, decodeUTF8, keyEvent, pointerEvent, setEncodings,
  setPixelFormatRGBX, updateRequest,
} from './rfb-wire.js';

/** The subprotocol the server answers with; the token rides beside it. */
const PROTOCOL_NAME = 'mirroir.rfb';
const TOKEN_PREFIX = 'mirroir.token.';

/** Server-to-client message types (RFC 6143 7.6). */
const SERVER_UPDATE = 0;
const SERVER_BELL = 2;
const SERVER_CUT_TEXT = 3;

/** Tight compression-control high nibble for JpegCompression. */
const TIGHT_JPEG = 0x9;

/** Super_L, which the server reads as Command (RFBKeysym.swift). */
export const KEYSYM_SUPER_L = 0xffeb;

/** A refusal or protocol fault the server or this client named. */
export class SessionError extends Error {}

/**
 * The client side of one connection. Callbacks:
 * onEstablished(width, height, name), onResize(width, height), onName(name),
 * onStatus(status), onCutText(text), onClosed({ established, reason, code }), where
 * `code` is the WebSocket's close code, or null before it closed.
 * `token` is null for a page whose cookie opens the socket.
 */
export class RFBSession {
  constructor({ url, token, painter, video, callbacks }) {
    this.url = url;
    this.token = token;
    this.painter = painter;
    this.video = video;
    this.callbacks = callbacks;
    this.queue = new ByteQueue();
    this.socket = null;
    this.established = false;
    this.closed = false;
    this.closeCode = null;
    this.width = 0;
    this.height = 0;
  }

  /** Open the socket and run the session until it ends. */
  start() {
    try {
      this.socket = new WebSocket(this.url, this.token === null
        ? [PROTOCOL_NAME] : [PROTOCOL_NAME, TOKEN_PREFIX + this.token]);
    } catch {
      // The browser's message can quote the subprotocols, token included.
      this.finish('the socket could not be opened');
      return;
    }
    this.socket.binaryType = 'arraybuffer';
    this.socket.onmessage = (event) => {
      if (event.data instanceof ArrayBuffer) this.queue.push(new Uint8Array(event.data));
    };
    this.socket.onclose = (event) => {
      this.closeCode = event.code;
      this.queue.close(event.reason || `socket closed (${event.code})`);
    };
    this.socket.onerror = () => this.queue.close('socket error');
    this.run();
  }

  /** Close on purpose; onClosed still fires once. */
  stop(reason) {
    this.queue.close(reason);
    if (this.socket) this.socket.close();
  }

  async run() {
    try {
      await this.handshake();
      for (;;) await this.readMessage();
    } catch (error) {
      const reason = error instanceof StreamClosed || error instanceof SessionError
        ? error.message
        : `protocol error: ${error.message}`;
      this.finish(reason);
    }
  }

  finish(reason) {
    if (this.closed) return;
    this.closed = true;
    if (this.socket && this.socket.readyState <= WebSocket.OPEN) this.socket.close();
    this.callbacks.onClosed({ established: this.established, reason, code: this.closeCode });
  }

  send(bytes) {
    if (this.socket && this.socket.readyState === WebSocket.OPEN) this.socket.send(bytes);
  }

  // MARK: - Handshake

  async handshake() {
    const version = decodeLatin1(await this.queue.read(12));
    if (version !== PROTOCOL_VERSION) throw new SessionError(`unexpected server version ${JSON.stringify(version)}`);
    this.send(new TextEncoder().encode(PROTOCOL_VERSION));

    const count = await this.queue.u8();
    if (count === 0) throw new SessionError(decodeUTF8(await this.queue.lengthPrefixed()));
    const types = await this.queue.read(count);
    if (!types.includes(SECURITY_MIRROIR_TOKEN)) {
      throw new SessionError(`the server offers security types ${Array.from(types)}, not ${SECURITY_MIRROIR_TOKEN}`);
    }
    this.send(Uint8Array.of(SECURITY_MIRROIR_TOKEN));
    if (await this.queue.u32() !== 0) throw new SessionError(decodeUTF8(await this.queue.lengthPrefixed()));

    // ClientInit: shared, so other viewers stay connected.
    this.send(Uint8Array.of(1));
    this.width = await this.queue.u16();
    this.height = await this.queue.u16();
    await this.queue.read(16);
    const name = decodeUTF8(await this.queue.lengthPrefixed());

    this.painter.resize(this.width, this.height);
    this.send(setPixelFormatRGBX());
    this.sendEncodings();
    this.established = true;
    this.callbacks.onEstablished(this.width, this.height, name);
    this.requestKeyframe();
  }

  /** Advertise what this client decodes; H.264 only while video is on. */
  sendEncodings() {
    const encodings = this.video.enabled ? [Encoding.openH264] : [];
    encodings.push(
      Encoding.tight, Encoding.raw, Encoding.jpegQuality,
      Encoding.extendedDesktopSize, Encoding.desktopSize, Encoding.desktopName, Encoding.mirroirStatus);
    this.send(setEncodings(encodings));
  }

  /** Stop asking for H.264; the server sends Tight JPEG from the next frame. */
  disableVideo() {
    if (!this.video.enabled) return;
    this.video.enabled = false;
    this.painter.resetVideo();
    this.sendEncodings();
    this.requestKeyframe();
  }

  /** A non-incremental request: the whole frame, or a keyframe for video. */
  requestKeyframe() {
    this.send(updateRequest(false, this.width, this.height));
  }

  // MARK: - Input

  pointer(mask, x, y) {
    if (!this.established) return;
    const px = Math.max(0, Math.min(this.width - 1, Math.round(x)));
    const py = Math.max(0, Math.min(this.height - 1, Math.round(y)));
    this.send(pointerEvent(mask, px, py));
  }

  key(down, keysym) {
    if (this.established) this.send(keyEvent(down, keysym));
  }

  /** Command plus a key, pressed and released. */
  commandKey(keysym) {
    this.key(true, KEYSYM_SUPER_L);
    this.key(true, keysym);
    this.key(false, keysym);
    this.key(false, KEYSYM_SUPER_L);
  }

  cutText(text) {
    if (this.established) this.send(clientCutText(text));
  }

  // MARK: - Server messages

  async readMessage() {
    const type = await this.queue.u8();
    switch (type) {
      case SERVER_UPDATE:
        await this.readUpdate();
        // Pixel updates are sent on request; video ignores the request.
        this.send(updateRequest(true, this.width, this.height));
        break;
      case SERVER_BELL:
        break;
      case SERVER_CUT_TEXT: {
        await this.queue.read(3);
        this.callbacks.onCutText(decodeLatin1(await this.queue.lengthPrefixed()));
        break;
      }
      default:
        throw new SessionError(`unknown server message type ${type}`);
    }
  }

  async readUpdate() {
    await this.queue.read(1);
    const count = await this.queue.u16();
    for (let index = 0; index < count; index += 1) {
      const x = await this.queue.u16();
      const y = await this.queue.u16();
      const width = await this.queue.u16();
      const height = await this.queue.u16();
      const encoding = await this.queue.s32();
      await this.readRect(encoding, x, y, width, height);
    }
  }

  async readRect(encoding, x, y, width, height) {
    switch (encoding) {
      case Encoding.raw:
        this.painter.raw(x, y, width, height, await this.queue.read(width * height * 4));
        break;
      case Encoding.tight:
        await this.readTight(x, y, width, height);
        break;
      case Encoding.openH264: {
        const length = await this.queue.u32();
        const flags = await this.queue.u32();
        this.painter.h264(x, y, width, height, flags, await this.queue.read(length));
        break;
      }
      case Encoding.desktopSize:
        this.resize(width, height);
        break;
      case Encoding.extendedDesktopSize: {
        const screens = await this.queue.u8();
        await this.queue.read(3 + 16 * screens);
        this.resize(width, height);
        break;
      }
      case Encoding.desktopName:
        this.callbacks.onName(decodeUTF8(await this.queue.lengthPrefixed()));
        break;
      case Encoding.mirroirStatus:
        this.callbacks.onStatus(JSON.parse(decodeUTF8(await this.queue.lengthPrefixed())));
        break;
      default:
        throw new SessionError(`the server sent encoding ${encoding}, which this client did not ask for`);
    }
  }

  async readTight(x, y, width, height) {
    const control = await this.queue.u8();
    if (control >> 4 !== TIGHT_JPEG) throw new SessionError(`Tight compression-control ${control} is not JPEG`);
    // The compact length: 7 bits per byte, low first; the third byte has 8.
    let length = 0;
    for (let shift = 0; shift <= 14; shift += 7) {
      const byte = await this.queue.u8();
      length |= (shift === 14 ? byte : byte & 0x7f) << shift;
      if (shift === 14 || (byte & 0x80) === 0) break;
    }
    await this.painter.jpeg(x, y, width, height, await this.queue.read(length));
  }

  resize(width, height) {
    if (width === this.width && height === this.height) return;
    this.width = width;
    this.height = height;
    this.painter.resize(width, height);
    this.callbacks.onResize(width, height);
  }
}
