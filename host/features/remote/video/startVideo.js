// Decides whether a viewer gets hardware-encoded video and starts it (shared/protocol.md 11a-2).
import fs from "node:fs";
import { fileURLToPath } from "node:url";
import { REMOTE_CONFIG } from "../REMOTE_CONFIG.js";
import { VideoStreamer } from "./VideoStreamer.js";

/** The capture program, or null when this computer has none. */
export function findCaptureProgram(env = process.env, platform = process.platform) {
  const { binaryEnv, defaultBinary } = REMOTE_CONFIG.video;
  if (platform !== "darwin" || env[binaryEnv] === "off") return null;
  const file = env[binaryEnv] || fileURLToPath(new URL(defaultBinary, import.meta.url));
  try {
    fs.accessSync(file, fs.constants.X_OK);
    return file;
  } catch {
    return null;
  }
}

/** What the viewer said it can play in `start-streaming { video: { codecs, maxFps } }`, or null. */
export function readVideoOffer(offer) {
  if (!offer || typeof offer !== "object" || !Array.isArray(offer.codecs)) return null;
  const { codecs, maxFps } = REMOTE_CONFIG.video;
  const codec = codecs.find((name) => offer.codecs.includes(name));
  if (!codec) return null;
  const fps = Number.isFinite(offer.maxFps) ? Math.min(Math.max(Math.round(offer.maxFps), 10), maxFps) : maxFps;
  return { codec, maxFps: fps };
}

export const boundsOf = (entry) => `${entry.x},${entry.y},${entry.w},${entry.h}`;

/**
 * Starts the stream for this viewer. `onFail(reason)` is called at most once, when the viewer has to get tiles after all: during
 * this call when the program cannot even be started, else later. `onMonitorCheck()` is called every few seconds while the stream runs.
 * @returns {VideoStreamer|null} null when this viewer, connection or computer cannot do it
 */
export function startVideo({ clientData, protocol, offer, onFail, onMonitorCheck, binary = findCaptureProgram(), spawnProcess }) {
  const wanted = readVideoOffer(offer);
  const monitors = clientData.monitorManager;
  const entry = monitors?.getActive();
  if (!wanted || !binary || !entry || !protocol.canSendVideo?.()) return null;
  const config = REMOTE_CONFIG.video;
  const streamer = new VideoStreamer({
    binary, config, bounds: boundsOf(entry), codec: wanted.codec, maxFps: wanted.maxFps, mode: clientData.qualityMode ?? "auto",
    send: (packet) => protocol.sendVideo(packet),
    isOpen: () => protocol.canSendVideo(),
    learned: clientData.videoLearned,
    onLearned: (learned) => { clientData.videoLearned = learned ?? clientData.videoLearned; },
    onQuality: (quality) => protocol.emit("stream-quality", quality),
    onFail, onMonitorCheck,
    ...(spawnProcess ? { spawnProcess } : {})
  });
  streamer.start();
  return streamer.ended ? null : streamer;
}
