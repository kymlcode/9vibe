// What the macOS capture program (host/native/desktop-stream) writes, and the packet a viewer receives (shared/protocol.md 11a-2).

export const VIDEO_HEADER_SIZE = 24;
export const VIDEO_CODECS = { 1: "h264", 2: "hevc" };
export const HELPER_EVENT = 1;
export const HELPER_VIDEO = 2;
const HELPER_HEADER_SIZE = 9;
// A key frame of a 5K display is a few MB; anything above this is not a message.
const MAX_MESSAGE_BYTES = 64 * 1024 * 1024;
const SEQUENCE_OFFSET = 4;

/** Header of a `video-bin-v1` packet, or null when the bytes are not one. */
export function parseVideoHeader(packet) {
  if (!Buffer.isBuffer(packet) || packet.length <= VIDEO_HEADER_SIZE || packet[0] !== 1) return null;
  const codec = VIDEO_CODECS[packet[1]];
  if (!codec) return null;
  return {
    codec,
    isKey: (packet[2] & 1) !== 0,
    isRefinement: (packet[2] & 2) !== 0,
    // Only a part of the display (flag 4): x, y, w, h in 1/65535 of it follow the header.
    region: (packet[2] & 4) !== 0 && packet.length >= VIDEO_HEADER_SIZE + 8
      ? [0, 2, 4, 6].map((at) => packet.readUInt16LE(VIDEO_HEADER_SIZE + at) / 65535)
      : null,
    seq: packet.readUInt32LE(SEQUENCE_OFFSET),
    timestamp: packet.readDoubleLE(8),
    width: packet.readUInt16LE(16),
    height: packet.readUInt16LE(18),
    hostDelayMs: packet.readUInt16LE(20) / 10
  };
}

export function writeVideoSequence(packet, seq) {
  packet.writeUInt32LE(seq, SEQUENCE_OFFSET);
}

/** Splits the program's stdout into messages: `[u32 LE size of the rest][u8 kind][u32 LE viewer][body]`. */
export class HelperReader {
  constructor() {
    this.rest = Buffer.alloc(0);
  }

  /** @returns {{kind: number, viewer: number, body: Buffer}[]} every message completed by this chunk; throws when the stream is not ours */
  push(chunk) {
    this.rest = this.rest.length ? Buffer.concat([this.rest, chunk]) : chunk;
    const messages = [];
    while (this.rest.length >= HELPER_HEADER_SIZE) {
      const size = this.rest.readUInt32LE(0);
      if (size < HELPER_HEADER_SIZE - 4 || size > MAX_MESSAGE_BYTES) throw new Error(`bad message size ${size}`);
      if (this.rest.length < 4 + size) break;
      messages.push({ kind: this.rest[4], viewer: this.rest.readUInt32LE(5), body: this.rest.subarray(HELPER_HEADER_SIZE, 4 + size) });
      this.rest = this.rest.subarray(4 + size);
    }
    return messages;
  }
}
