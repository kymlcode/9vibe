// Which STUN server, and which network card, a direct connection should use.
// libjuice asks exactly one STUN server, so it has to be one that answers. On a computer with a proxy program that takes over the
// routes (a 198.18.x.x interface), packets would leave through the proxy and the device would be told the wrong address: binding
// to the real network card goes around it.
import crypto from "crypto";
import dgram from "dgram";
import { networkInterfaces } from "os";
import { isFakeAddress, resolveReal } from "../lib/publicDns.js";
import { DIRECT_LINK } from "../lib/transportConstants.js";

const MAGIC = 0x2112a442;
const HEADER_BYTES = 20;
const XOR_MAPPED_ADDRESS = 0x0020;

/** IPv4 addresses of real network cards, and whether a proxy program owns the routes. */
export function describeNetwork(interfaces = networkInterfaces()) {
  const all = Object.values(interfaces).flat().filter((a) => a && !a.internal);
  const v4 = all.filter((a) => a.family === "IPv4").map((a) => a.address);
  return {
    proxied: v4.some(isFakeAddress),
    hasGlobalV6: all.some((a) => a.family === "IPv6" && /^[23]/.test(a.address)),
    addresses: v4.filter((a) => !isFakeAddress(a) && !a.startsWith("169.254."))
  };
}

export function isStunAnswer(message, transactionId) {
  return message.length >= HEADER_BYTES && message.readUInt16BE(0) === 0x0101 &&
    message.readUInt32BE(4) === MAGIC && message.subarray(8, HEADER_BYTES).equals(transactionId);
}

const bindingRequest = (transactionId) => {
  const request = Buffer.alloc(HEADER_BYTES);
  request.writeUInt16BE(0x0001, 0);
  request.writeUInt32BE(MAGIC, 4);
  transactionId.copy(request, 8);
  return request;
};

/** The public IPv4 address and port a STUN answer names, or null. */
export function mappedAddress(message) {
  for (let at = HEADER_BYTES; at + 4 <= message.length;) {
    const [type, length] = [message.readUInt16BE(at), message.readUInt16BE(at + 2)];
    if (type === XOR_MAPPED_ADDRESS && length >= 8 && at + 12 <= message.length && message[at + 5] === 1) {
      const address = (message.readUInt32BE(at + 8) ^ MAGIC) >>> 0;
      return { address: [24, 16, 8, 0].map((shift) => (address >>> shift) & 255).join("."), port: message.readUInt16BE(at + 6) ^ (MAGIC >>> 16) };
    }
    at += 4 + length + ((4 - (length % 4)) % 4);
  }
  return null;
}

/** How two STUN servers see this socket (one, when only one answers in time). Two different answers: every destination gets its own port. */
export function askMappings(socket, servers, timeoutMs) {
  return new Promise((resolve) => {
    const found = [];
    const ids = [];
    let timer = null;            // runs from the first question on: looking up the names may take longer than the answers
    const finish = () => {
      clearTimeout(timer);
      socket.off("message", onMessage);
      resolve(found);
    };
    const onMessage = (message) => {
      const index = ids.findIndex((id) => isStunAnswer(message, id));
      const mapping = index >= 0 && mappedAddress(message);
      if (!mapping) return;
      ids.splice(index, 1);
      if (found.push(mapping) === 2) finish();
    };
    socket.on("message", onMessage);
    Promise.any(servers.map(async (server) => {
      const address = await resolveReal(server.host);
      const id = crypto.randomBytes(12);
      ids.push(id);
      socket.send(bindingRequest(id), server.port, address, () => {});
      timer ??= setTimeout(finish, timeoutMs);
    })).catch(finish);      // not one name was found
  });
}

function ask({ host, port }, bindAddress, timeoutMs) {
  return new Promise((resolve, reject) => {
    const socket = dgram.createSocket("udp4");
    const transactionId = crypto.randomBytes(12);
    const finish = (fn, value) => {
      clearTimeout(timer);
      socket.removeAllListeners("message");
      socket.close();
      fn(value);
    };
    const timer = setTimeout(() => finish(reject, new Error("no answer")), timeoutMs);
    socket.once("error", (err) => finish(reject, err));
    socket.on("message", (message) => {
      if (isStunAnswer(message, transactionId)) finish(resolve, { stun: `stun:${host}:${port}`, bindAddress });
    });
    socket.bind({ address: bindAddress, port: 0 }, () => socket.send(bindingRequest(transactionId), port, host));
  });
}

async function probe({ servers, timeoutMs, network }) {
  // With an IPv6 address the cards are not narrowed down: binding to an IPv4 address would lose the better way.
  const from = network.proxied && !network.hasGlobalV6 && network.addresses.length ? network.addresses : [undefined];
  const asked = servers.map(async (server) => {
    const address = await resolveReal(server.host);
    return Promise.any(from.map((bindAddress) => ask({ host: address, port: server.port }, bindAddress, timeoutMs)));
  });
  // None answered: the local network still works without one.
  return Promise.any(asked).catch(() => ({ stun: null, bindAddress: undefined }));
}

// Asked for with and without IPv6 (a hole punch is IPv4 only).
const cached = new Map();
const MAX_CACHED = 4;

/** `{ stun: "stun:ip:port" | null, bindAddress }`, remembered for a while on an unchanged network. */
export function chooseNetwork({ servers = DIRECT_LINK.stunServers, timeoutMs = DIRECT_LINK.stunTimeoutMs, network = describeNetwork() } = {}) {
  const key = JSON.stringify([servers, network]);
  const known = cached.get(key);
  if (known && Date.now() - known.at < DIRECT_LINK.stunCacheMs) return known.result;
  const result = probe({ servers, timeoutMs, network });
  const entry = { at: Date.now(), result };
  if (cached.size >= MAX_CACHED) cached.clear();
  cached.set(key, entry);
  result.then(({ stun }) => { if (!stun && cached.get(key) === entry) cached.delete(key); });
  return result;
}
