// A way to a device whose network gives every destination another port (most phone networks), where an ordinary link cannot start:
// nobody can tell the device's port in advance. The device opens many ports towards the one port of this computer, and this computer
// sends to many ports of the device's public address. A pair that meets is open in both directions (shared/protocol.md 1b).
// The packets carry a one-time token and nothing else; who the two are is checked later, by the link that runs over the pair.
import crypto from "crypto";
import dgram from "dgram";
import net from "net";
import { once } from "events";
import { DIRECT_LINK } from "../lib/transportConstants.js";
import { askMappings, chooseNetwork, describeNetwork } from "./stunProbe.js";

// The first byte belongs to neither STUN, DTLS nor RTP: a late packet is nothing to the link that takes over the port.
const MAGIC = Buffer.from([0xf9, 0x56, 0x48, 0x50]);
const TOKEN_BYTES = 16;
const PACKET_BYTES = MAGIC.length + 1 + TOKEN_BYTES;
export const HELLO = 1;
export const HEARD = 2;      // "your packet came through: this is the pair"

const LOWEST_PORT = 1024;
const HIGHEST_PORT = 65535;

const notPublic = new net.BlockList();
for (const [address, bits] of [["0.0.0.0", 8], ["10.0.0.0", 8], ["100.64.0.0", 10], ["127.0.0.0", 8], ["169.254.0.0", 16], ["172.16.0.0", 12],
  ["192.0.0.0", 24], ["192.0.2.0", 24], ["192.168.0.0", 16], ["198.18.0.0", 15], ["198.51.100.0", 24], ["203.0.113.0", 24], ["224.0.0.0", 3]]) {
  notPublic.addSubnet(address, bits);
}

/** An IPv4 address somebody on the internet can have. Nothing else is ever probed. */
export const isPublicAddress = (address) => net.isIPv4(address) && !notPublic.check(address);

export const punchPacket = (kind, token) => Buffer.concat([MAGIC, Buffer.from([kind]), token]);

/** HELLO, HEARD, or 0 for anything that does not carry the token. */
export function punchKind(message, token) {
  if (message.length !== PACKET_BYTES || !message.subarray(0, MAGIC.length).equals(MAGIC)) return 0;
  return crypto.timingSafeEqual(message.subarray(MAGIC.length + 1), token) ? message[MAGIC.length] : 0;
}

/** Which ports to try: any, and among the first those around the ones the device was seen with (some networks hand them out in blocks). */
export function probeOrder(seen, { probes, nearProbes }) {
  const near = new Set();
  for (let distance = 1; near.size < nearProbes && seen.length && distance <= HIGHEST_PORT; distance++) {
    for (const port of seen) {
      for (const one of [port + distance, port - distance]) if (one >= LOWEST_PORT && one <= HIGHEST_PORT) near.add(one);
    }
  }
  const order = new Set();
  const nearest = near.values();
  while (order.size < probes) {
    const { value } = nearest.next();
    if (value) order.add(value);
    order.add(crypto.randomInt(LOWEST_PORT, HIGHEST_PORT + 1));
  }
  return [...order].slice(0, probes);
}

/** For the log, without the port: how far the one that met is from those the device was seen with. */
export function portDistance(port, seen) {
  return seen.length ? Math.min(...seen.map((one) => Math.abs(one - port))) : null;
}

export class HolePunch {
  /** Opens this computer's port and learns its public address. Rejects when this network, too, gives every destination another port. */
  static async open({ bindAddress, servers = DIRECT_LINK.stunServers, config = DIRECT_LINK.punch }) {
    const socket = dgram.createSocket("udp4");
    socket.on("error", () => {});      // of a single packet; the port is there or `bind` fails below
    try {
      socket.bind({ address: bindAddress, port: 0 });
      await once(socket, "listening");
      const mappings = await askMappings(socket, servers, config.stunTimeoutMs);
      if (!mappings.length) throw new Error("no public address");
      if (new Set(mappings.map((m) => `${m.address}:${m.port}`)).size > 1) throw new Error("hard NAT");
      return new HolePunch(socket, mappings[0], config, bindAddress);
    } catch (err) {
      socket.close();
      throw err;
    }
  }

  /** On the real network card when a proxy program owns the routes. Only IPv4 counts here, so also on a computer with IPv6. */
  static async openOnRealCard() {
    const { bindAddress } = await chooseNetwork({ network: { ...describeNetwork(), hasGlobalV6: false } });
    return HolePunch.open({ bindAddress });
  }

  constructor(socket, { address, port }, config, bindAddress) {
    this.bindAddress = bindAddress;
    this.address = address;
    this.port = port;
    this.token = crypto.randomBytes(TOKEN_BYTES);
    this.peer = null;            // { address, port } of the device once the two have met
    this.sent = 0;
    this._socket = socket;
    this._config = config;
    this._timer = null;
    this._closed = null;
    socket.on("message", (message, from) => this._heard(message, from));
  }

  /** Sends until the two have met, every port was tried once, or it is closed. */
  start({ addresses, ports }) {
    this._addresses = addresses;
    this._seenPorts = ports;
    const hello = punchPacket(HELLO, this.token);
    const order = probeOrder(ports, this._config);
    let next = 0;
    this._timer = setInterval(() => {
      for (let i = 0; i < this._config.probesPerTick && next < order.length; i++, next++) {
        for (const address of addresses) this._send(hello, order[next], address);
      }
      if (next >= order.length) clearInterval(this._timer);
    }, this._config.tickMs);
  }

  /** How it went, for the log. */
  describe() {
    if (!this.peer) return `not met after ${this.sent} packets`;
    const away = portDistance(this.peer.port, this._seenPorts);
    return `met after ${this.sent} packets${away === null ? "" : `, ${away} ports from the nearest one seen`}`;
  }

  _send(packet, port, address) {
    this.sent++;
    this._socket.send(packet, port, address, () => {});
  }

  _heard(message, from) {
    if (punchKind(message, this.token) !== HELLO || !this._addresses?.includes(from.address)) return;
    if (!this.peer) {
      this.peer = { address: from.address, port: from.port };
      clearInterval(this._timer);
    }
    // Only the first one: the device must take the same pair.
    if (from.port === this.peer.port && from.address === this.peer.address) this._send(punchPacket(HEARD, this.token), from.port, from.address);
  }

  /** Lets go of the port, so that the link can take it. @returns {Promise<number>} the local port */
  close() {
    this._closed ??= new Promise((resolve) => {
      clearInterval(this._timer);
      const { port } = this._socket.address();
      this._socket.close(() => resolve(port));
    });
    return this._closed;
  }
}
