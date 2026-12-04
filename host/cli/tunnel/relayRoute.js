// Which way this computer should go to the relay. A proxy program that owns the routes (Clash and others in TUN mode) also carries
// the relay's connections, often over a far and slow server: measured on one computer 0.9 Mbit/s and 185 ms through the proxy, 46
// Mbit/s and 95 ms past it. So both ways are timed and the quicker one is taken. Past the proxy means bound to a real network card.
import http from "node:http";
import https from "node:https";
import net from "node:net";
import { createLogger } from "../../lib/logger.js";
import { resolveReal } from "../../lib/publicDns.js";
import { describeNetwork } from "../../transport/stunProbe.js";
import { RELAY_ROUTE } from "./constants.js";

const logger = createLogger("relay");

/** Options for `ws` and `http` that send a connection out of one network card to one address. TLS still checks the name. */
export const dialOptions = (way) => (!way ? {} : {
  localAddress: way.localAddress,
  lookup: (_name, options, callback) => (options?.all ? callback(null, [{ address: way.address, family: 4 }]) : callback(null, way.address, 4)),
});

/** The shortest of a few round trips on one connection, in ms. */
export async function measureRoundTrip(origin, way) {
  const library = origin.protocol === "https:" ? https : http;
  const agent = new library.Agent({ keepAlive: true, maxSockets: 1 });
  const signal = AbortSignal.timeout(RELAY_ROUTE.measureTimeoutMs);
  const once = () => new Promise((resolve, reject) => {
    const began = performance.now();
    const request = library.get(new URL(RELAY_ROUTE.probePath, origin), { agent, signal, ...dialOptions(way) }, (response) => {
      if (response.statusCode !== 200) reject(new Error(`HTTP ${response.statusCode}`));
      response.resume();
      response.once("end", () => resolve(performance.now() - began));
      response.once("error", reject);
    });
    request.on("error", reject);
  });
  try {
    await once();      // opens the connection
    let best = Infinity;
    for (let i = 0; i < RELAY_ROUTE.probes; i++) best = Math.min(best, await once());
    return best;
  } finally {
    agent.destroy();
  }
}

export function createRelayRoute({ relayUrl, network = describeNetwork, resolve = resolveReal, measure = measureRoundTrip, now = Date.now }) {
  const origin = new URL(relayUrl.replace(/^ws/, "http"));
  let way = null;            // null: whatever the system does
  let forNetwork = null;
  let measuredAt = 0;
  let running = null;

  async function decide(state) {
    if (!state.proxied || !state.addresses.length || net.isIP(origin.hostname)) return null;
    const address = await resolve(origin.hostname);
    const cards = state.addresses.map((localAddress) => ({ localAddress, address }));
    const [system, ...times] = await Promise.all([null, ...cards].map((each) => measure(origin, each).catch(() => Infinity)));
    const best = times.indexOf(Math.min(...times));
    const past = times[best] < system;
    const ms = (time) => (time === Infinity ? "no answer" : `${Math.round(time)} ms`);
    logger.info(`way to the relay: ${past ? "past" : "through"} the proxy program (through it ${ms(system)}, past it ${ms(times[best])})`);
    return past ? cards[best] : null;
  }

  function refresh(state = network()) {
    if (running) return running;
    const key = JSON.stringify(state);
    running = decide(state).catch((err) => {
      logger.warn(`way to the relay: the system's, could not compare (${err.message})`);
      return null;
    }).then((decided) => {
      way = decided;
      forNetwork = key;
      measuredAt = now();
      running = null;
    });
    return running;
  }

  return {
    /** Settles when the first comparison is done, at once where there is nothing to compare. */
    ready: refresh(),
    /**
     * For one new connection: `options` for `ws`, and `failed()` to call when it did not open; later ones then take the system's way
     * until the next comparison. A network that changed is compared again while the system's way is used.
     */
    dial() {
      const state = network();
      const changed = forNetwork !== JSON.stringify(state);
      if (changed) way = null;
      if (changed || now() - measuredAt > RELAY_ROUTE.refreshMs) refresh(state);
      const taken = way;
      return {
        options: dialOptions(taken),
        failed() {
          if (!taken || way !== taken) return;
          logger.warn("the way past the proxy program did not open a connection; using the system's");
          way = null;
        }
      };
    },
  };
}
