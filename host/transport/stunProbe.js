// Which STUN server, and which network card, a direct connection should use.
// libjuice asks exactly one STUN server, so it has to be one that answers. On a computer with a proxy program that takes over the
// routes (a 198.18.x.x interface), packets would leave through the proxy and the device would be told the wrong address: binding
// to the real network card goes around it.
import crypto from "crypto";
import dgram from "dgram";
import dns from "dns/promises";
import { networkInterfaces } from "os";
import { DIRECT_LINK } from "../lib/transportConstants.js";

const MAGIC = 0x2112a442;
const HEADER_BYTES = 20;

/** Addresses proxy programs make up (198.18.0.0/15): nobody outside can reach them. */
export const isFakeAddress = (address) => /^198\.1[89]\./.test(address);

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
    const request = Buffer.alloc(HEADER_BYTES);
    request.writeUInt16BE(0x0001, 0);
    request.writeUInt32BE(MAGIC, 4);
    transactionId.copy(request, 8);
    socket.bind({ address: bindAddress, port: 0 }, () => socket.send(request, port, host));
  });
}

async function probe({ servers, timeoutMs, network }) {
  // With an IPv6 address the cards are not narrowed down: binding to an IPv4 address would lose the better way.
  const from = network.proxied && !network.hasGlobalV6 && network.addresses.length ? network.addresses : [undefined];
  const asked = servers.map(async (server) => {
    const { address } = await dns.lookup(server.host, 4);
    return Promise.any(from.map((bindAddress) => ask({ host: address, port: server.port }, bindAddress, timeoutMs)));
  });
  // None answered: the local network still works without one.
  return Promise.any(asked).catch(() => ({ stun: null, bindAddress: undefined }));
}

let cached = null;

/** `{ stun: "stun:ip:port" | null, bindAddress }`, remembered for a while on an unchanged network. */
export function chooseNetwork({ servers = DIRECT_LINK.stunServers, timeoutMs = DIRECT_LINK.stunTimeoutMs, network = describeNetwork() } = {}) {
  const key = JSON.stringify([servers, network]);
  if (cached?.key === key && Date.now() - cached.at < DIRECT_LINK.stunCacheMs) return cached.result;
  const result = probe({ servers, timeoutMs, network });
  const entry = { key, at: Date.now(), result };
  cached = entry;
  result.then(({ stun }) => { if (!stun && cached === entry) cached = null; });
  return result;
}
