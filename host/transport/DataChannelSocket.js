// One WebRTC DataChannel as the byte stream Node's HTTP server expects of a TCP connection.
import { BlockList, isIP } from "net";
import { Duplex } from "stream";
import { DIRECT_LINK } from "../lib/transportConstants.js";

const UNKNOWN_ADDRESS = "0.0.0.0";
const loopback = new BlockList();
loopback.addSubnet("127.0.0.0", 8);              // also matches the ::ffff:127.x form
loopback.addAddress("::1", "ipv6");

/** Never a loopback address: the host trusts those as the person at this computer. */
export function peerAddress(address) {
  const text = String(address || "").split("%")[0].toLowerCase();
  const family = isIP(text);
  if (!family || loopback.check(text, family === 6 ? "ipv6" : "ipv4")) return UNKNOWN_ADDRESS;
  return text;
}

export class DataChannelSocket extends Duplex {
  constructor(channel, address) {
    super({ allowHalfOpen: false });
    this.isDirect = true;
    this.remoteAddress = peerAddress(address);
    this.remoteFamily = isIP(this.remoteAddress) === 6 ? "IPv6" : "IPv4";
    this.remotePort = 0;
    this._channel = channel;
    this._resume = null;
    channel.setBufferedAmountLowThreshold(DIRECT_LINK.bufferLowBytes);
    channel.onBufferedAmountLow(() => this._continue());
    channel.onMessage((data) => {
      if (this.destroyed || this.readableEnded) return;
      this.push(Buffer.from(data));
      // A channel cannot be told to wait, so a reader that stopped reading ends the connection.
      if (this.readableLength > DIRECT_LINK.maxUnreadBytes) this.destroy(new Error("reader too slow"));
    });
    channel.onError((message) => this.destroy(new Error(String(message))));
    channel.onClosed(() => {
      this._channel = null;
      this.destroy();
    });
  }

  // What http, ws and engine.io call on a TCP socket.
  setTimeout() { return this; }
  setNoDelay() { return this; }
  setKeepAlive() { return this; }
  ref() { return this; }
  unref() { return this; }

  _read() {}

  _write(chunk, encoding, callback) {
    this._send(chunk, 0, callback);
  }

  _send(chunk, start, callback) {
    let offset = start;
    while (offset < chunk.length) {
      if (!this._channel) return callback(new Error("channel closed"));
      if (this._channel.bufferedAmount() > DIRECT_LINK.bufferHighBytes) {
        this._resume = () => this._send(chunk, offset, callback);
        return;
      }
      const end = Math.min(offset + DIRECT_LINK.messageBytes, chunk.length);
      try {
        this._channel.sendMessageBinary(chunk.subarray(offset, end));
      } catch (err) {
        return callback(err);
      }
      offset = end;
    }
    callback();
  }

  _continue() {
    const resume = this._resume;
    this._resume = null;
    resume?.();
  }

  _final(callback) {
    this._closeChannel();
    callback();
  }

  _destroy(err, callback) {
    this._resume = null;
    this._closeChannel();
    callback(err);
  }

  _closeChannel() {
    const channel = this._channel;
    this._channel = null;
    try { channel?.close(); } catch { /* already gone with its peer */ }
  }
}
