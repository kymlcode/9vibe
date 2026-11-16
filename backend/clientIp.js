import net from "node:net";
import { LOOPBACK_ADDRESSES, PROXY_IP_HEADER } from "./constants.js";

// The client IP the routes rate-limit on. A client-sent cf-connecting-ip is never believed. With trustProxy, x-real-ip is
// believed only from a loopback peer (the proxy on this machine) and only if it is an IP; a loopback peer without a valid
// one is a proxy misconfiguration (all clients would share one bucket), so it is refused.
export function clientIpOf(req, trustProxy) {
  const peer = req.socket.remoteAddress || "unknown";
  if (!trustProxy || !LOOPBACK_ADDRESSES.has(peer)) return peer;
  const proxied = req.headers[PROXY_IP_HEADER];
  if (typeof proxied !== "string" || !net.isIP(proxied)) throw Object.assign(new Error("proxy did not set a valid x-real-ip"), { status: 400 });
  return proxied;
}
