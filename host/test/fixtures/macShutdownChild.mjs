// Child process of host/test/macShutdownHub.test.mjs: the real shutdown hub with a subscriber that stands for the RAM disk store.
// usage: node macShutdownChild.mjs <mounted|idle|exit> <marker file> <host|none>
//   mounted: a subscriber is registered (a disk "exists"), its teardown writes the marker. prints READY, then waits for a signal.
//   idle:    nothing is subscribed (nothing mounted): handlers must not exist, a signal must end the process by default.
//   exit:    subscribed, then the process ends by itself: the teardown must run from the exit event.
//   host:    also registers a listener like host/index.js gracefulShutdown (exits 40 + signal number after our teardown).
import fs from "node:fs";
import { createShutdownHub } from "../../features/remote/adapters/macShutdown.js";

const [mode, marker, host] = process.argv.slice(2);
const NUMBER = { SIGHUP: 1, SIGINT: 2, SIGTERM: 15 };
const append = (text) => fs.writeFileSync(marker, fs.existsSync(marker) ? `${fs.readFileSync(marker, "utf8")}>${text}` : text);

if (host === "host") {
  for (const sig of ["SIGTERM", "SIGINT", "SIGHUP"]) {
    process.on(sig, () => { append("host-handler"); process.exit(40 + NUMBER[sig]); });
  }
}

const hub = createShutdownHub({ log: { warn() {} } });
if (mode === "mounted" || mode === "exit") hub.subscribe(() => append("teardown-ran"));

if (mode === "exit") {
  process.exit(0);
} else {
  console.log("READY");
  setInterval(() => {}, 1000);
}
