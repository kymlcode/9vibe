// Decides whether a viewer gets hardware-encoded video and starts it (shared/protocol.md 11a-2).
import fs from "node:fs";
import { fileURLToPath } from "node:url";
import { REMOTE_CONFIG } from "../REMOTE_CONFIG.js";
import { captureProgram } from "./CaptureProgram.js";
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
 * Starts the stream for this viewer, or goes on with `previous`, the one it has. `onFail(reason)` is called at most once, when the viewer has to get
 * tiles after all, and never during this call. `onShowing()` once, when its first picture went out. `onMonitorCheck()` is called every few
 * seconds while the stream runs.
 * @returns {VideoStreamer|null} null when this viewer, connection or computer cannot do it
 */
export function startVideo({ clientData, protocol, offer, previous, onFail, onShowing, onMonitorCheck, binary = findCaptureProgram() }) {
  const wanted = readVideoOffer(offer);
  const monitors = clientData.monitorManager;
  const entry = monitors?.getActive();
  if (!wanted || !binary || !entry || !protocol.canSendVideo?.()) {
    previous?.stop();
    return null;
  }
  const request = {
    bounds: boundsOf(entry), codec: wanted.codec, maxFps: wanted.maxFps, mode: clientData.qualityMode ?? "auto",
    send: (packet) => protocol.sendVideo(packet),
    isOpen: () => protocol.canSendVideo(),
    onQuality: (quality) => protocol.emit("stream-quality", quality),
    onFail, onShowing, onMonitorCheck
  };
  if (previous?.resume(request)) return previous;
  previous?.stop();
  const streamer = new VideoStreamer({
    ...request, program: captureProgram(binary), config: REMOTE_CONFIG.video,
    learned: clientData.videoLearned,
    onLearned: (learned) => { clientData.videoLearned = learned ?? clientData.videoLearned; }
  });
  streamer.start();
  return streamer;
}
