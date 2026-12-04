// The direct connection between a device and this computer (shared/protocol.md section 1b, docs/transport-decision.md).
// An admitted device exchanges a WebRTC offer and answer over the connection it already has. Each DataChannel it then opens is one
// more connection from outside to the Socket.IO server (and, like through the relay, to nothing else): the handshake, the proof of
// the key and the admission run over it unchanged.
import { createServer } from "http";
import { createRequire } from "module";
import { isFakeAddress } from "../lib/publicDns.js";
import { DIRECT_LINK } from "../lib/transportConstants.js";
import { signDirectAnswer } from "../lib/hostKey.js";
import { createLogger } from "../lib/logger.js";
import { DataChannelSocket } from "./DataChannelSocket.js";
import { HolePunch, isPublicAddress } from "./holePunch.js";
import { chooseNetwork } from "./stunProbe.js";

const logger = createLogger("direct");
const require = createRequire(import.meta.url);
const SOCKET_PATH = "/socket.io/";
const ID_RE = /^[A-Za-z0-9-]{8,64}$/;
const CANDIDATE_MAX_CHARS = 512;
const CANDIDATE_TYPES = ["host", "srflx", "prflx", "relay"];

/** The address inside an ICE candidate line. */
const candidateAddress = (candidate) => candidate.replace(/^a=/, "").split(" ")[4] || "";
const usableCandidate = (candidate) => {
  const address = candidateAddress(candidate);
  return !!address && !address.endsWith(".local") && !isFakeAddress(address);
};

/**
 * What kinds of addresses a side offered, without the addresses: "host4, srflx4 x3 (3 ports)". Several public ports for one device
 * mean that its network gives every destination another one, and then it takes a hole punch (holePunch.js).
 */
export function describeCandidates(candidates) {
  const kinds = new Map();
  for (const line of new Set(candidates)) {
    const parts = line.split(" ");
    const type = CANDIDATE_TYPES.includes(parts[7]) ? parts[7] : "other";
    const kind = `${type}${parts[4]?.includes(":") ? 6 : 4}`;
    kinds.set(kind, [...kinds.get(kind) || [], parts[5]]);
  }
  return [...kinds].map(([kind, ports]) => {
    if (ports.length < 2) return kind;
    return kind.startsWith("srflx") ? `${kind} x${ports.length} (${new Set(ports).size} ports)` : `${kind} x${ports.length}`;
  }).join(", ") || "none";
}

const punchedCandidate = ({ address, port }) => `candidate:1 1 UDP 1694498815 ${address} ${port} typ srflx raddr 0.0.0.0 rport 0`;

let native;

/** The WebRTC library, or null where it was not installed. Never repaired here: that would stop the whole host for a while. */
function webrtc() {
  if (native === undefined) {
    try {
      native = require("node-datachannel");
    } catch (err) {
      native = null;
      logger.warn(`no direct connections: ${err.message}`);
    }
  }
  return native;
}

export const isDirectAvailable = () => !!webrtc();

/** Where the streams go: WebSocket connections to Socket.IO, as through the relay. No route of the host's HTTP server. */
export function createStreamServer(engine) {
  const server = createServer((req, res) => {
    res.writeHead(403);
    res.end();
  });
  server.on("upgrade", (req, stream, head) => {
    if (!req.url.startsWith(SOCKET_PATH)) return stream.destroy();
    engine.handleUpgrade(req, stream, head);
  });
  return server;
}

class DirectPeer {
  constructor({ id, deviceId, connection, onStream, onClosed }) {
    this.id = id;
    this.deviceId = deviceId;
    this.streams = new Set();
    this._own = [];
    this._theirs = [];
    this.closed = false;
    this.wasConnected = false;
    this._pc = connection;
    this._onClosed = onClosed;
    this._timer = null;
    this._lossAt = -Infinity;
    this._expire(DIRECT_LINK.connectTimeoutMs, "no link");

    connection.onStateChange((state) => this._stateChanged(state));
    connection.onDataChannel((channel) => {
      if (this.closed || this.streams.size >= DIRECT_LINK.maxStreamsPerPeer) return channel.close();
      const stream = new DataChannelSocket(channel, connection.getSelectedCandidatePair()?.remote?.address);
      this.streams.add(stream);
      this._expire(0);
      stream.on("error", (err) => logger.debug(`stream of ${this._label()}: ${err.message}`));
      stream.once("close", () => {
        this.streams.delete(stream);
        if (!this.streams.size) this._expire(DIRECT_LINK.idleMs, "unused");
      });
      onStream(stream);
    });
  }

  _label() { return `device=${this.deviceId.slice(0, 8)} link=${this.id.slice(0, 8)}`; }

  _expire(ms, reason) {
    clearTimeout(this._timer);
    this._timer = ms && !this.closed ? setTimeout(() => this.close(reason), ms) : null;
  }

  _stateChanged(state) {
    if (this.closed) return;
    if (state === "failed" || state === "closed") return this.close(state);
    if (state === "disconnected") return this._expire(DIRECT_LINK.lostGraceMs, "lost");
    if (state !== "connected") return;
    this.wasConnected = true;
    const pair = this._pc.getSelectedCandidatePair();
    logger.info(`up: ${this._label()} here=${pair?.local?.type} there=${pair?.remote?.type}`);
    this._expire(this.streams.size ? 0 : DIRECT_LINK.idleMs, "unused");
  }

  /** The signed answer. `sendCandidate(candidate, mid)` gets this computer's addresses as they are found. */
  answer(offer, sendCandidate) {
    return new Promise((resolve, reject) => {
      this._rejectAnswer = reject;
      this._pc.onLocalDescription((sdp, type) => {
        if (type === "answer") resolve({ sdp, sig: signDirectAnswer(offer, sdp) });
      });
      this._pc.onLocalCandidate((candidate, mid) => {
        if (!candidate || !usableCandidate(candidate)) return;
        this._own.push(candidate);
        sendCandidate(candidate, mid);
      });
      this._pc.setRemoteDescription(offer, "offer");      // answers by itself
    });
  }

  addCandidate(candidate, mid) {
    if (this.closed || this._theirs.length >= DIRECT_LINK.maxCandidates || !usableCandidate(candidate)) return;
    this._theirs.push(candidate);
    this._pc.addRemoteCandidate(candidate, mid);
  }

  logLoss({ received, lost }) {
    if (!Number.isSafeInteger(received) || !Number.isSafeInteger(lost) || received < 1 || lost < 0) return;
    if (Date.now() - this._lossAt < DIRECT_LINK.statsEveryMs) return;
    this._lossAt = Date.now();
    logger.info(`on the way: ${this._label()} ${received} packets arrived, ${((lost * 100) / (received + lost)).toFixed(1)}% lost, round trip ${Math.round(this._pc.rtt())} ms`);
  }

  close(reason) {
    if (this.closed) return;
    this.closed = true;
    this._expire(0);
    const tried = this.wasConnected ? "" : `, never connected; here: ${describeCandidates(this._own)}; there: ${describeCandidates(this._theirs)}`;
    logger.info(`closed: ${this._label()} (${reason}${tried})`);
    this._rejectAnswer?.(new Error(reason));
    for (const stream of [...this.streams]) stream.destroy();
    this._pc.close();
    this._onClosed(this);
  }
}

export class DirectLinks {
  /** `onStream(duplex)` gets every stream a device opens; `isEnabled()` is the remote access switch. */
  constructor({ onStream, isEnabled, network = chooseNetwork, openPunch = HolePunch.openOnRealCard, mayProbe = isPublicAddress }) {
    this._onStream = onStream;
    this._isEnabled = isEnabled;
    this._network = network;
    this._peers = new Map();
    this._openPunch = openPunch;
    this._mayProbe = mayProbe;
    this._punches = new Map();    // owner/id -> { punch, timer }
    this._early = new Map();      // what arrives for an offer that is not answered yet
  }

  get size() { return this._peers.size; }

  /** Only for an admitted connection. */
  register(socket, deviceId) {
    const owner = deviceId || socket.id;
    // Takes up to 1.5 s and is remembered: an offer usually follows.
    if (webrtc() && this._isEnabled()) this._network().catch(() => {});
    socket.on("direct:offer", async (data, callback) => {
      if (typeof callback !== "function") return;
      try {
        callback({ success: true, ...await this._open(socket, owner, data) });
      } catch (err) {
        logger.warn(`offer refused: device=${owner.slice(0, 8)} ${err.message}`);
        callback({ success: false, error: err.message });
      }
    });
    socket.on("direct:punch", async (data, callback) => {
      if (typeof callback !== "function") return;
      try {
        callback({ success: true, ...await this._punch(socket, owner, data) });
      } catch (err) {
        logger.info(`punch refused: device=${owner.slice(0, 8)} ${err.message}`);
        callback({ success: false, error: err.message });
      }
    });
    socket.on("direct:ice", (data) => {
      const { id, candidate, mid } = data || {};
      if (typeof candidate !== "string" || !candidate || candidate.length > CANDIDATE_MAX_CHARS) return;
      const key = `${owner}/${id}`;
      const early = this._early.get(key);
      if (early) {
        if (early.candidates.length < DIRECT_LINK.maxCandidates) early.candidates.push([candidate, String(mid ?? "0")]);
        return;
      }
      this._peers.get(key)?.addCandidate(candidate, String(mid ?? "0"));
    });
    // What the device says got lost on the way to it, for the log.
    socket.on("direct:stats", (data) => this._peers.get(`${owner}/${data?.id}`)?.logLoss(data));
    // The device gave this one up: it must not take a place, nor push out the one that works.
    socket.on("direct:close", (data) => {
      const key = `${owner}/${data?.id}`;
      const early = this._early.get(key);
      if (early) early.givenUp = true;
      this._endPunch(key, "given up by the device");
      this._peers.get(key)?.close("closed by the device");
    });
  }

  /**
   * Looks for a pair of ports with a device whose own ports cannot be known (holePunch.js). Answers with this computer's port, and
   * sends to the device's public address from then on. An offer with the same id then uses the pair.
   */
  async _punch(socket, deviceId, data) {
    const { id, addresses, ports } = data || {};
    const { maxAddresses, maxPorts, maxPunches, timeoutMs } = DIRECT_LINK.punch;
    if (!this._isEnabled()) throw new Error("remote access is off");
    if (typeof id !== "string" || !ID_RE.test(id)) throw new Error("bad id");
    if (!Array.isArray(addresses) || !addresses.length || addresses.length > maxAddresses || !addresses.every((a) => this._mayProbe(a))) throw new Error("bad address");
    if (!Array.isArray(ports) || ports.length > maxPorts || !ports.every((p) => Number.isInteger(p) && p > 0 && p < 65536)) throw new Error("bad ports");
    if (!webrtc()) throw new Error("not available");
    const key = `${deviceId}/${id}`;
    if (this._peers.has(key) || this._early.has(key)) throw new Error("id in use");
    for (const [old, { owner }] of [...this._punches]) if (owner === deviceId) this._endPunch(old, "replaced");
    if (this._punches.size >= maxPunches) throw new Error("too many punches");
    const entry = { owner: deviceId, punch: null, timer: null, label: `device=${deviceId.slice(0, 8)} link=${id.slice(0, 8)}` };
    this._punches.set(key, entry);
    try {
      const punch = await this._openPunch();
      if (this._punches.get(key) !== entry || !socket.connected || !this._isEnabled()) {
        punch.close();
        throw new Error("connection gone");
      }
      Object.assign(entry, { punch, timer: setTimeout(() => this._endPunch(key, "no pair in time"), timeoutMs) });
      punch.start({ addresses: [...new Set(addresses)], ports });
      return { address: punch.address, port: punch.port, token: punch.token.toString("hex") };
    } catch (err) {
      if (this._punches.get(key) === entry) this._punches.delete(key);
      throw err;
    }
  }

  _endPunch(key, reason) {
    const entry = this._punches.get(key);
    if (!entry) return null;
    this._punches.delete(key);
    clearTimeout(entry.timer);
    if (entry.punch) logger.info(`punch ended: ${entry.label} (${reason}, ${entry.punch.describe()})`);
    return entry.punch?.close();
  }

  /** The pair found for this id, with the port free for the link to take; null for an ordinary link. */
  async _takePunch(key) {
    const entry = this._punches.get(key);
    if (!entry) return null;
    const peer = entry.punch?.peer;
    const localPort = await this._endPunch(key, "used");
    if (!peer) throw new Error("not met");
    return { peer, localPort, bindAddress: entry.punch.bindAddress };
  }

  async _open(socket, deviceId, data) {
    const { id, sdp } = data || {};
    if (!this._isEnabled()) throw new Error("remote access is off");
    if (typeof id !== "string" || !ID_RE.test(id)) throw new Error("bad id");
    if (typeof sdp !== "string" || !sdp || sdp.length > DIRECT_LINK.maxSdpBytes) throw new Error("bad offer");
    const key = `${deviceId}/${id}`;
    if (this._peers.has(key) || this._early.has(key)) throw new Error("id in use");
    if (!webrtc()) throw new Error("not available");
    const early = { candidates: [], givenUp: false };
    this._early.set(key, early);
    try {
      const punched = await this._takePunch(key);
      const { stun, bindAddress } = punched ?? await this._network();
      if (early.givenUp || !socket.connected || !this._isEnabled()) throw new Error("connection gone");
      this._makeRoom(deviceId);
      const { PeerConnection } = webrtc();
      const connection = new PeerConnection(`direct-${id}`, {
        iceServers: stun ? [stun] : [],
        ...(bindAddress ? { bindAddress } : {}),
        ...(punched ? { portRangeBegin: punched.localPort, portRangeEnd: punched.localPort } : {})
      });
      const peer = new DirectPeer({
        id, deviceId, connection,
        onStream: this._onStream,
        onClosed: (closed) => { if (this._peers.get(key) === closed) this._peers.delete(key); }
      });
      this._peers.set(key, peer);
      try {
        const answer = await peer.answer(sdp, (candidate, mid) => socket.emit("direct:ice", { id, candidate, mid }));
        if (punched) peer.addCandidate(punchedCandidate(punched.peer), "0");
        for (const [candidate, mid] of early.candidates) peer.addCandidate(candidate, mid);
        return answer;
      } catch (err) {
        peer.close(err.message);
        throw err;
      }
    } finally {
      this._early.delete(key);
    }
  }

  /** Of this device, those that never connected go first, then the oldest. Other devices are never pushed out. */
  _makeRoom(deviceId) {
    const own = [...this._peers.values()].filter((peer) => peer.deviceId === deviceId)
      .sort((a, b) => Number(a.wasConnected) - Number(b.wasConnected));
    while (own.length >= DIRECT_LINK.maxPeersPerDevice) own.shift().close("replaced");
    if (this._peers.size >= DIRECT_LINK.maxPeers) throw new Error("too many links");
  }

  /** One device, or everybody without an argument. */
  closeAll(reason, deviceId = null) {
    for (const [key, { owner }] of [...this._punches]) {
      if (!deviceId || owner === deviceId) this._endPunch(key, reason);
    }
    for (const peer of [...this._peers.values()]) {
      if (!deviceId || peer.deviceId === deviceId) peer.close(reason);
    }
  }
}
