// The real address of a name on a computer whose proxy program answers DNS itself with made-up addresses (198.18.0.0/15).
// Such an address works only through the proxy; a connection bound to the real network card needs the real one.
import dns from "dns/promises";
import net from "net";

const RESOLVERS = ["https://dns.alidns.com/resolve", "https://cloudflare-dns.com/dns-query"];
const TIMEOUT_MS = 2500;
const TYPE_A = 1;

/** Addresses proxy programs make up: nobody outside can reach them. */
export const isFakeAddress = (address) => /^198\.1[89]\./.test(address);

async function askOverHttps(resolver, name, request) {
  const response = await request(`${resolver}?name=${encodeURIComponent(name)}&type=A`,
    { headers: { accept: "application/dns-json" }, signal: AbortSignal.timeout(TIMEOUT_MS) });
  if (!response.ok) throw new Error(`HTTP ${response.status}`);
  const { Answer = [] } = await response.json();
  const found = Answer.find((a) => a.type === TYPE_A && net.isIPv4(a.data) && !isFakeAddress(a.data));
  if (!found) throw new Error(`no address for ${name}`);
  return found.data;
}

/** An IPv4 address of `name` that is not made up. Nobody outside is asked unless the system's answer is. Rejects without one. */
export async function resolveReal(name, { lookup = dns.lookup, request = fetch } = {}) {
  const { address } = await lookup(name, 4);
  if (!isFakeAddress(address)) return address;
  return Promise.any(RESOLVERS.map((resolver) => askOverHttps(resolver, name, request)));
}
