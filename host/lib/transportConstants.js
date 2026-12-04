// Transport channel + profile config (server side, mirror of web).

export const CHANNELS = {
  control: "control",
  binary: "binary",
  file: "file",
  mobile: "mobile",
  browser: "browser"
};

// Control payload ceiling, used only when the DC cannot report the SCTP limit
// itself (libdatachannel exposes maxMessageSize()). Oversize envelopes are sliced
// by the adapter, not re-routed: the carrier is chosen from adapter state, never
// from the payload.
export const CONTROL_RTC_MAX_BYTES = 65536;

// Control-DC liveness (ttyd pattern: periodic ping, hang up after interval+grace
// of silence). SCTP can stay "open" while an app-level stall blackholes every
// message — with RTC carrying the whole terminal stream, this is the only
// detector for that. Mirrored in web/shared/constants/transport.js.
export const RTC_HEARTBEAT_INTERVAL_MS = 3_000;
export const RTC_HEARTBEAT_TIMEOUT_MS = 9_000;

// Route control away from an RTC peer whose inbound (pongs/events) has been
// silent this long — a zombie DC stays "open" until the heartbeat closes it,
// silently blackholing broadcasts meanwhile. 2× interval = no false positive
// on a live link, and it fires before RTC_HEARTBEAT_TIMEOUT_MS closes the peer.
export const RTC_LIVENESS_GATE_MS = 6_000;

// Device-approval answers sent over signaling. Mirrored in
// web/shared/constants/transport.js — the client maps these to its approval UI
// instead of treating them as a transport failure.
export const SIGNALING_ERRORS = {
  pending: "pending-approval",
  rejected: "device-rejected"
};

// What a connecting device is allowed to do — the only three answers
// decideAdmission gives, for every carrier.
export const ADMISSION = {
  admit: "admit",   // let it in
  hold: "hold",     // ask the host (modal / Clients list)
  reject: "reject"  // no, and no modal to override it
};

// The host's standing decision about a device (deviceApproval.gateDevice) —
// about WHO it is, independent of whether it can prove the key TAIL.
export const DEVICE_GATE = {
  approved: "approved",
  rejected: "rejected",
  auto: "auto",       // auto-approve is on
  unknown: "unknown"
};

// Where a device stands on the key-TAIL proof. Held per device, not per socket:
// WS and RTC are two carriers of one connection.
export const TAIL_VERDICT = {
  proving: "proving",   // inside the grace window, no proof yet
  proven: "proven",     // presented the right TAIL
  rejected: "rejected"  // presented a wrong one — see TAIL_REJECT_REASON
};

// Why a device was refused. Travels to the client in device:tailRejected, so
// these strings are wire format — mirrored in web/shared/constants/transport.js.
export const TAIL_REJECT_REASON = {
  mismatch: "mismatch",              // wrong TAIL — final, the user re-enters the key
  sealUnreadable: "seal-unreadable", // sealed to a key we don't hold (stale pin) — client drops the pin and retries plain
  timeout: "proof-timeout"           // never proved inside the grace window
};

// How long an RTC-only session survives a dead peer before it's torn down.
// The client renegotiates over DO after a resume/handover (backoff up to 4s),
// so tearing down sooner would unregister the handler its re-offer needs.
export const RTC_DEAD_GRACE_MS = 15000;

export const ADAPTER_STATE = {
  idle: "idle",
  connecting: "connecting",
  open: "open",
  degraded: "degraded",
  closed: "closed"
};

// File-transfer tunables (DC "file", separate from tiles' dcBinary).
// chunkSize + 8-byte frame header must fit dcMaxMessageSize (SCTP hard limit).
// dcBufferThreshold is generous (8MB) — file transfer is throughput, not real-time.
const FILE_FRAME_HEADER_SIZE = 8; // [uploadId u32][offset u32] — see fileFrame.js
export const FILE_TRANSFER = {
  chunkSize: 64 * 1024 - FILE_FRAME_HEADER_SIZE,
  windowSize: 64,                 // pipelining: in-flight unacked chunks
  dcBufferThreshold: 8 * 1024 * 1024,
  maxUploadSize: 50 * 1024 * 1024, // per-file cap (feature-side also enforces)
  maxDownloadSize: 200 * 1024 * 1024, // folder-zip cap (sum of file sizes)
  maxStreamMediaSize: 500 * 1024 * 1024, // progressive MSE streaming cap (audio/video)
  // Download with flow control (client sends `flow: true` and then `download:ack`): at most this many bytes are on the way.
  // Socket buffers cannot do this job: the loopback and the relay hide megabytes the sender never sees, and everything in
  // them sits in front of answers and pings. About a second of a slow link keeps those on time.
  downloadWindowBytes: 384 * 1024,
  // A flow-controlled download whose client sent no acknowledgement for this long is dropped.
  downloadAckStallMs: 30_000
};

// WS lane backpressure cap (bytes buffered by the ws library). engine.io's
// transport.writable stays false FOREVER once a flush callback is lost on a
// half-open link — gate on real buffered bytes instead, like RTC's threshold.
// Kept small on purpose: everything buffered here sits in front of acks and pings on the same connection, and over a slow link
// (a relay with a home uplink of a few hundred KB/s) a megabyte is several seconds of delay.
export const WS_BINARY_BACKPRESSURE_BYTES = 256 * 1024;
// Screen video is limited by the viewer's acknowledgements; more than this waiting means the link stopped.
export const WS_VIDEO_BACKPRESSURE_BYTES = 2 * 1024 * 1024;
// Wait before a file chunk that hit the backpressure cap is offered again.
export const FILE_BACKPRESSURE_RETRY_MS = 10;

// Direct connection between a device and this computer (transport/directLink.js, shared/protocol.md section 1b).
export const DIRECT_LINK = {
  // Asked all at once; the first answer decides. The first three answer quickly from mainland China.
  stunServers: [
    { host: "stun.miwifi.com", port: 3478 },
    { host: "stun.chat.bilibili.com", port: 3478 },
    { host: "stun.hitv.com", port: 3478 },
    { host: "stun.cloudflare.com", port: 3478 },
    { host: "stun.l.google.com", port: 19302 }
  ],
  // For a device whose network gives every destination another port (holePunch.js). By the numbers 128 ports of the device and 2048
  // tries meet with 98 %. On a real phone network (2026-12-04) four attempts needed 317, 1742, 1792 and more than 2048, as if only a
  // quarter of its ports were open. 4096 are meant to be few enough for what a
  // home router can keep track of, also when a second round follows at once; only one router was tried.
  punch: {
    probes: 4096,
    nearProbes: 512,
    probesPerTick: 10,
    tickMs: 10,
    stunTimeoutMs: 1500,
    timeoutMs: 20_000,       // given up when no offer came by then
    maxPunches: 2,
    maxAddresses: 2,
    maxPorts: 8
  },
  stunTimeoutMs: 1500,
  stunCacheMs: 300_000,
  statsEveryMs: 5_000,       // a device that reports more often is not logged
  maxPeers: 8,
  maxPeersPerDevice: 2,      // the old one lives until the device has moved to the new one
  maxStreamsPerPeer: 4,
  maxSdpBytes: 64 * 1024,
  maxCandidates: 100,
  connectTimeoutMs: 25_000,  // no link by then: given up
  lostGraceMs: 6_000,        // "disconnected" that does not heal
  idleMs: 30_000,            // a link nothing runs over
  messageBytes: 16 * 1024,
  // What waits in the channel stands in front of everything newer, so it is kept short; the rest waits in the stream.
  bufferHighBytes: 256 * 1024,
  bufferLowBytes: 64 * 1024,
  maxUnreadBytes: 32 * 1024 * 1024
};

export const TRANSPORT_PROFILES = {
  clientApp: {
    enabled: ["ws", "rtc"],
    channels: {
      control: { strategy: "priority", prefer: "rtc" },
      binary: { strategy: "priority", prefer: "rtc" },
      file: { strategy: "priority", prefer: "rtc" },
      mobile: { strategy: "priority", prefer: "rtc" },
      browser: { strategy: "priority", prefer: "rtc" }
    }
  },
  remoteDesktop: {
    enabled: ["ws", "rtc"],
    channels: {
      control: { strategy: "priority", prefer: "rtc" },
      binary: { strategy: "priority", prefer: "rtc" },
      file: { strategy: "priority", prefer: "rtc" },
      mobile: { strategy: "priority", prefer: "rtc" },
      browser: { strategy: "priority", prefer: "rtc" }
    }
  }
};
