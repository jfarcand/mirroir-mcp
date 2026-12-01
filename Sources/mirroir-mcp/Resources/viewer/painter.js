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
// ABOUTME: Draws the phone's frames on the viewer canvas: Raw pixels, Tight JPEG through createImageBitmap, and H.264 video.
// ABOUTME: H.264 is Annex-B decoded by WebCodecs, its codec string read from the stream's own SPS.

/** Microseconds between the timestamps given to decoded chunks (30 fps). */
const CHUNK_INTERVAL_US = 33333;

/** The codec probed before H.264 is offered: Constrained Baseline, level 3.1. */
const PROBE_CODEC = 'avc1.42e01f';

/** H.264 NAL unit types this client looks for (ITU-T H.264 table 7-1). */
const NAL_IDR = 5;
const NAL_SPS = 7;

/** Open H.264 flag bits: reset this rectangle's context, reset every context. */
const RESET_FLAGS = 0b11;

/** Whether this browser decodes H.264 with WebCodecs. */
export async function h264Supported() {
  if (typeof VideoDecoder === 'undefined' || typeof EncodedVideoChunk === 'undefined') return false;
  try {
    const answer = await VideoDecoder.isConfigSupported({ codec: PROBE_CODEC, optimizeForLatency: true });
    return answer.supported === true;
  } catch {
    return false;
  }
}

/** The NAL unit types in an Annex-B buffer, and the first SPS's payload. */
function scanNalUnits(data) {
  const types = new Set();
  let sps = null;
  for (let i = 0; i + 3 < data.length; i += 1) {
    if (data[i] === 0 && data[i + 1] === 0 && data[i + 2] === 1) {
      const type = data[i + 3] & 0x1f;
      types.add(type);
      if (type === NAL_SPS && sps === null && i + 6 < data.length) sps = data.subarray(i + 4, i + 7);
      i += 3;
    }
  }
  return { types, sps };
}

/** "avc1.PPCCLL" from the SPS's profile, constraint flags and level bytes. */
function codecFromSps(sps) {
  return 'avc1.' + Array.from(sps, (byte) => byte.toString(16).padStart(2, '0')).join('');
}

/** One H.264 decoder context drawing into a 2D context. */
class H264Context {
  constructor(context, onFailed) {
    this.context = context;
    this.onFailed = onFailed;
    this.decoder = null;
    this.timestamp = 0;
    this.placements = [];
  }

  reset() {
    if (this.decoder && this.decoder.state !== 'closed') this.decoder.close();
    this.decoder = null;
    this.placements = [];
  }

  /** Decode whole Annex-B frames meant for rectangle (x, y, width, height). */
  decode(x, y, width, height, data) {
    const { types, sps } = scanNalUnits(data);
    const isKey = types.has(NAL_IDR);
    if (this.decoder === null) {
      // A context starts at a keyframe carrying its SPS; anything before is skipped.
      if (!isKey || sps === null) return;
      this.open(codecFromSps(sps));
    }
    this.placements.push({ x, y, width, height });
    this.timestamp += CHUNK_INTERVAL_US;
    try {
      this.decoder.decode(new EncodedVideoChunk({ type: isKey ? 'key' : 'delta', timestamp: this.timestamp, data }));
    } catch (error) {
      this.fail(error);
    }
  }

  open(codec) {
    this.decoder = new VideoDecoder({
      output: (frame) => {
        const place = this.placements.shift();
        if (place) this.context.drawImage(frame, place.x, place.y, place.width, place.height);
        frame.close();
      },
      error: (error) => this.fail(error),
    });
    // No description: the chunks are Annex-B, parameter sets in band.
    this.decoder.configure({ codec, optimizeForLatency: true });
  }

  fail(error) {
    this.reset();
    this.onFailed(error);
  }
}

/** Everything drawn on the canvas, in the order it arrives. */
export class Painter {
  /**
   * @param {HTMLCanvasElement} canvas
   * @param {(error: Error) => void} onVideoFailed called once the H.264 decoder fails
   */
  constructor(canvas, onVideoFailed) {
    this.canvas = canvas;
    this.context = canvas.getContext('2d', { alpha: false });
    this.video = new H264Context(this.context, onVideoFailed);
    this.framesDrawn = 0;
  }

  /** Give the canvas the framebuffer's size; a new size clears it. */
  resize(width, height) {
    if (this.canvas.width === width && this.canvas.height === height) return;
    this.canvas.width = width;
    this.canvas.height = height;
  }

  /** Raw pixels as SetPixelFormatRGBX asked for them: R, G, B, padding. */
  raw(x, y, width, height, bytes) {
    for (let i = 3; i < bytes.length; i += 4) bytes[i] = 255;
    const pixels = new ImageData(new Uint8ClampedArray(bytes.buffer, bytes.byteOffset, bytes.length), width, height);
    this.context.putImageData(pixels, x, y);
    this.framesDrawn += 1;
  }

  /** A Tight JPEG rectangle; resolves once it is on the canvas. */
  async jpeg(x, y, width, height, bytes) {
    const bitmap = await createImageBitmap(new Blob([bytes], { type: 'image/jpeg' }));
    this.context.drawImage(bitmap, x, y, width, height);
    bitmap.close();
    this.framesDrawn += 1;
  }

  /** An Open H.264 rectangle: flags first, then any frames it carries. */
  h264(x, y, width, height, flags, data) {
    if (flags & RESET_FLAGS) this.video.reset();
    if (data.length === 0) return;
    this.video.decode(x, y, width, height, data);
    this.framesDrawn += 1;
  }

  /** Drop the video context, for a new connection. */
  resetVideo() {
    this.video.reset();
  }
}
