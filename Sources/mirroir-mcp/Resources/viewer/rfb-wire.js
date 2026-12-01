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
// ABOUTME: RFB wire basics for the viewer page: a byte queue read field by field, and the client-to-server messages.
// ABOUTME: Message layouts follow RFC 6143 section 7.5; numbers are big-endian, text is Latin-1 as the RFC asks.

/** Encoding numbers (RFC 6143 7.7 and the rfbproto registry). */
export const Encoding = Object.freeze({
  raw: 0,
  tight: 7,
  openH264: 50,
  desktopSize: -223,
  desktopName: -307,
  extendedDesktopSize: -308,
  // JPEG quality level 7 of 0..9: -32 + 7.
  jpegQuality: -25,
  // mirroir's status pseudo-encoding: the ASCII bytes "mirs".
  mirroirStatus: 0x6d697273,
});

/** Security type of a WebSocket that already presented the serve token. */
export const SECURITY_MIRROIR_TOKEN = 77;

/** The protocol version this client speaks, with its newline. */
export const PROTOCOL_VERSION = 'RFB 003.008\n';

/** Thrown when the socket ends while a field is still being read. */
export class StreamClosed extends Error {}

/**
 * Bytes as they arrive from the socket, read back as whole fields. A message
 * may span WebSocket frames, so every read waits until enough bytes are in.
 */
export class ByteQueue {
  constructor() {
    this.chunks = [];
    this.length = 0;
    this.waiter = null;
    this.closedReason = null;
  }

  /** Append bytes received from the socket. */
  push(bytes) {
    if (bytes.length === 0) return;
    this.chunks.push(bytes);
    this.length += bytes.length;
    this.wake();
  }

  /** End the stream: pending and later reads throw StreamClosed. */
  close(reason) {
    this.closedReason = reason;
    this.wake();
  }

  wake() {
    const waiter = this.waiter;
    this.waiter = null;
    if (waiter) waiter();
  }

  /** Exactly `count` bytes, once they have arrived. */
  async read(count) {
    while (this.length < count) {
      if (this.closedReason !== null) throw new StreamClosed(this.closedReason);
      await new Promise((resolve) => { this.waiter = resolve; });
    }
    const out = new Uint8Array(count);
    let offset = 0;
    while (offset < count) {
      const chunk = this.chunks[0];
      const taken = Math.min(chunk.length, count - offset);
      out.set(chunk.subarray(0, taken), offset);
      offset += taken;
      if (taken === chunk.length) {
        this.chunks.shift();
      } else {
        this.chunks[0] = chunk.subarray(taken);
      }
    }
    this.length -= count;
    return out;
  }

  async u8() {
    return (await this.read(1))[0];
  }

  async u16() {
    const b = await this.read(2);
    return (b[0] << 8) | b[1];
  }

  async u32() {
    const b = await this.read(4);
    return ((b[0] << 24) | (b[1] << 16) | (b[2] << 8) | b[3]) >>> 0;
  }

  async s32() {
    const b = await this.read(4);
    return (b[0] << 24) | (b[1] << 16) | (b[2] << 8) | b[3];
  }

  /** A U32 length followed by that many bytes. */
  async lengthPrefixed() {
    return this.read(await this.u32());
  }
}

/** Text as Latin-1 bytes; a character outside Latin-1 becomes "?". */
export function encodeLatin1(text) {
  const out = new Uint8Array(text.length);
  let length = 0;
  for (const character of text) {
    const code = character.codePointAt(0);
    out[length] = code <= 0xff ? code : 0x3f;
    length += 1;
  }
  return out.subarray(0, length);
}

/** Latin-1 bytes as text. */
export function decodeLatin1(bytes) {
  let text = '';
  for (let start = 0; start < bytes.length; start += 4096) {
    text += String.fromCharCode(...bytes.subarray(start, start + 4096));
  }
  return text;
}

/** UTF-8 bytes as text. */
export function decodeUTF8(bytes) {
  return new TextDecoder().decode(bytes);
}

/** A message of `size` bytes, filled through a DataView. */
function message(size, fill) {
  const buffer = new ArrayBuffer(size);
  fill(new DataView(buffer));
  return new Uint8Array(buffer);
}

/**
 * SetPixelFormat (type 0): 32 bits per pixel, depth 24, little-endian true
 * colour with red, green, blue at shifts 0, 8, 16, so a Raw pixel's bytes are
 * R, G, B, padding: the order an ImageData wants.
 */
export function setPixelFormatRGBX() {
  return message(20, (view) => {
    view.setUint8(0, 0);
    view.setUint8(4, 32);
    view.setUint8(5, 24);
    view.setUint8(6, 0);
    view.setUint8(7, 1);
    view.setUint16(8, 255);
    view.setUint16(10, 255);
    view.setUint16(12, 255);
    view.setUint8(14, 0);
    view.setUint8(15, 8);
    view.setUint8(16, 16);
  });
}

/** SetEncodings (type 2), in order of preference. */
export function setEncodings(encodings) {
  return message(4 + 4 * encodings.length, (view) => {
    view.setUint8(0, 2);
    view.setUint16(2, encodings.length);
    encodings.forEach((encoding, index) => view.setInt32(4 + 4 * index, encoding));
  });
}

/** FramebufferUpdateRequest (type 3) for the whole framebuffer. */
export function updateRequest(incremental, width, height) {
  return message(10, (view) => {
    view.setUint8(0, 3);
    view.setUint8(1, incremental ? 1 : 0);
    view.setUint16(6, width);
    view.setUint16(8, height);
  });
}

/** KeyEvent (type 4). */
export function keyEvent(down, keysym) {
  return message(8, (view) => {
    view.setUint8(0, 4);
    view.setUint8(1, down ? 1 : 0);
    view.setUint32(4, keysym);
  });
}

/** PointerEvent (type 5): the button mask at a framebuffer pixel. */
export function pointerEvent(mask, x, y) {
  return message(6, (view) => {
    view.setUint8(0, 5);
    view.setUint8(1, mask);
    view.setUint16(2, x);
    view.setUint16(4, y);
  });
}

/** ClientCutText (type 6): text for the Mac's pasteboard. */
export function clientCutText(text) {
  const latin1 = encodeLatin1(text);
  const out = new Uint8Array(8 + latin1.length);
  const view = new DataView(out.buffer);
  view.setUint8(0, 6);
  view.setUint32(4, latin1.length);
  out.set(latin1, 8);
  return out;
}
