import { WORKER_URL } from "../../cli/config.js";

// Platform defaults based on screen capture benchmarks.
const PLATFORM_DEFAULTS = {
  darwin: { capture: "nodeScreenshots", tileSize: 128, inputFormat: "rgba", tileFormat: "webp" },
  win32: { capture: "nodeScreenshots", tileSize: 256, inputFormat: "rgba", tileFormat: "jpeg" },
  linux: { capture: "nodeScreenshots", tileSize: 256, inputFormat: "rgba", tileFormat: "webp" }
};

const platformCfg = PLATFORM_DEFAULTS[process.platform] || PLATFORM_DEFAULTS.linux;

// Mac capture backend: node-screenshots takes ~30 s per frame on macOS 26 (see docs/host-real.md).
// VIBE9_MAC_CAPTURE=nodescreenshots forces the old path for debugging; VIBE9_MAC_RAMDISK=0 keeps screencapture but
// writes frames to the real disk (PNG) instead of a RAM disk. An unknown value keeps the default (logged once).
const MAC_CAPTURE_VALUES = { screencapture: "screencapture", nodescreenshots: "nodeScreenshots" };
const macCaptureEnv = process.env.VIBE9_MAC_CAPTURE?.toLowerCase();
const macCaptureKnown = macCaptureEnv !== undefined && Object.hasOwn(MAC_CAPTURE_VALUES, macCaptureEnv);
const MAC_CAPTURE_BACKEND = macCaptureKnown ? MAC_CAPTURE_VALUES[macCaptureEnv] : "screencapture";
const MAC_CAPTURE_ENV_INVALID = macCaptureEnv !== undefined && macCaptureEnv !== "" && !macCaptureKnown;
const MAC_RAMDISK_ENABLED = process.env.VIBE9_MAC_RAMDISK !== "0";

export const REMOTE_CONFIG = {
  pipeline: {
    captureLib: platformCfg.capture,
    // darwin only: "screencapture" (/usr/sbin/screencapture, ~0.1 s) | "nodeScreenshots".
    macCaptureBackend: MAC_CAPTURE_BACKEND,
    macCaptureEnvInvalid: MAC_CAPTURE_ENV_INVALID,
    macCapture: {
      binary: "/usr/sbin/screencapture",
      // Uncompressed TIFF decodes fastest in sharp and is lossless (PNG ~4x slower, sharp has no BMP).
      // It is 31 MB per frame, so it only goes through the RAM disk; frames written to the real disk use diskImageFormat.
      imageFormat: "tiff",
      diskImageFormat: "png",
      frameFileMode: 0o600,
      timeoutMs: 5000,
      killGraceMs: 1000,
      // Consecutive failures of one display after which it is not tried for a while (the call falls back instead).
      failureLimit: 3,
      // Cool-down before the next try of a failing display: starts at retryInitialMs, doubles up to retryMaxMs.
      retryInitialMs: 30000,
      retryMaxMs: 300000,
      // A display whose captured size did not match its monitor is left on node-screenshots for this long.
      unmappableTtlMs: 60000,
      tempDirPrefix: "vibe9-cap-",
      staleTempMs: 60000,
      // Private directories (owner only) and the umask the child runs under.
      dirMode: 0o700,
      childUmask: 0o077,
      execMaxBuffer: 65536,
      frameNameBytes: 6,
      shutdownSignals: ["SIGTERM", "SIGINT", "SIGHUP"],
      ramDisk: {
        enabled: MAC_RAMDISK_ENABLED,
        dirMode: 0o700,
        // 256 MB plus up to sectorJitter random sectors: the exact `ram://<sectors>` path of an image is then (almost) unique to
        // one host run, and is what the sweep matches on instead of a device number (those are reused by macOS).
        sizeMb: 256,
        sectorBytes: 512,
        sectorJitter: 65536,
        imagePathPattern: "^ram://\\d+$",
        volumeName: "vibe9cap",
        mountPrefix: "vibe9-ram-",
        stateSuffix: ".dev",
        stateVersion: 1,
        // vibe9-ram-<pid>-<random>.dev: written BEFORE the attach; names the image, mount point, boot session and owner of one RAM disk.
        stateNamePattern: "^vibe9-ram-(\\d+)-([A-Za-z0-9]+)\\.dev$",
        // vibe9-ram-<pid>-<random>: the mount directory itself.
        dirNamePattern: "^vibe9-ram-(\\d+)-([A-Za-z0-9]+)$",
        devicePattern: "^/dev/disk\\d+$",
        // The only file names a sweep deletes inside a leftover private directory (frame, screencapture's hidden temp file, marker).
        ownFilePattern: "^\\.{0,2}frame-\\d+-[0-9a-f]+\\.(tiff|png)(-[A-Za-z0-9]+)?$|^\\.metadata_never_index$",
        stateFileMaxBytes: 1024,
        mountOptions: "nobrowse,noatime",
        noIndexFileName: ".metadata_never_index",
        // The volume is detached this long after the last capture finished (stream stopped or client gone).
        idleDetachMs: 15000,
        // Whole first-capture setup (attach, format, mount) must finish in this time, else PNG on disk for the rest of the run.
        setupTimeoutMs: 10000,
        commandTimeoutMs: 3000,
        commandMaxBuffer: 8 * 1024 * 1024,
        // Total time the SYNCHRONOUS teardown (signal and exit handlers) may take; what is left undone is left for the next sweep.
        signalTeardownBudgetMs: 2000,
        // Total time of one asynchronous teardown or sweep entry.
        teardownBudgetMs: 10000,
        // Besides os.tmpdir(), these directories are searched for leftovers (a host started over ssh has another TMPDIR).
        extraSweepRoots: ["/private/tmp"],
        hdiutilBinary: "/usr/bin/hdiutil",
        newfsBinary: "/sbin/newfs_hfs",
        mountBinary: "/sbin/mount",
        umountBinary: "/sbin/umount",
        sysctlBinary: "/usr/sbin/sysctl",
        psBinary: "/bin/ps",
        bootSessionKey: "kern.bootsessionuuid"
      }
    },
    inputFormat: platformCfg.inputFormat,
    tileSize: platformCfg.tileSize,
    // Win: OpenCL per-tile resize when scale<1, fallback to sharp.
    gpuResize: process.platform === "win32",
    // Win: pack square full-size tiles into a single GPU dispatch.
    gpuBatchResize: process.platform === "win32",
    gpuBatchMaxTiles: 32,
    gpuBatchMinTiles: 2,
    // Mac: vImage per-tile resize for square tiles when scale<1, fallback to sharp.
    vImageResize: process.platform === "darwin",
    // Tile output codec: jpeg for win (libjpeg-turbo), webp for mac/linux.
    tileFormat: platformCfg.tileFormat,
    // Win: direct libjpeg-turbo compressSync fallback to sharp.
    useJpegTurbo: process.platform === "win32",
    webpEffort: 0,
    jpegQuality: 50,
    tileConcurrency: 6,
    // Downscale captured buffer before tiling/encoding to save bandwidth.
    outputScale: 1,
    // scaleMode: "smooth" tracks effective pixel density; "tier" uses stepped buckets.
    scaleMode: "smooth",
    minOutputScale: 0.25,
    maxOutputScale: 1.0,
    qualityFloor: 85,
    // Slow-link adaptation (host/features/remote/handlers/ScreenHandler.js): the time from a frame being cut to its acknowledgement
    // is the link's answer. Above slowAckMs the picture steps down one level (smaller and less sharp), below fastAckMs it steps
    // back up; a change resends the whole screen, so levels change at most every cooldownMs. On a fast link nothing happens.
    adaptive: {
      enabled: true,
      levels: [
        { scale: 1.0, quality: 85 },
        { scale: 0.85, quality: 65 },
        { scale: 0.7, quality: 50 },
        { scale: 0.55, quality: 40 }
      ],
      // Explicit quality-aware Auto tiers (starts at Ultra HD on good links, steps down smoothly on congestion).
      autoLevels: [
        { tier: "ultra", scale: 1.0, quality: 92 },
        { tier: "high", scale: 0.82, quality: 78 },
        { tier: "standard", scale: 0.62, quality: 60 },
        { tier: "smooth", scale: 0.45, quality: 45 }
      ],
      slowAckMs: 700,
      fastAckMs: 250,
      emaAlpha: 0.35,
      cooldownMs: 4000,
      // Frames acknowledged this quickly after a change before it counts as proof that the link coped (needs this many in a row).
      fastFramesToStepUp: 12
    },
    // Named manual clarity presets requested by clients via set-focus { quality }.
    qualityPresets: {
      ultra:    { outputScale: 1.0,  jpegQuality: 92 },
      high:     { outputScale: 0.80, jpegQuality: 78 },
      standard: { outputScale: 0.60, jpegQuality: 60 },
      smooth:   { outputScale: 0.42, jpegQuality: 45 }
    },
    tierHysteresis: 0.05,
    adaptiveTiers: [
      { minEffective: 1.0, outputScale: 1.00, jpegQuality: 85 },
      { minEffective: 0.7, outputScale: 0.95, jpegQuality: 85 },
      { minEffective: 0.4, outputScale: 0.80, jpegQuality: 85 },
      { minEffective: 0,   outputScale: 0.65, jpegQuality: 85 }
    ],
    // Tile change-detection sampling — denser grid catches thin caret (1-2px).
    checksumSampling: { rowStep: 3, colStep: 8 }
  },

  webrtc: {
    enableWebRTC: true,
    enableTurn: true,
    turnApiUrl: `${WORKER_URL}/api/webrtc/turn-credentials`,
    // Fallback DO signaling relay when tunnel WS is down.
    signalingDoUrl: process.env.VIBE9_SIGNALING_DO_URL
      || WORKER_URL.replace(/^http/, "ws") + "/signaling",
    turnRefreshInterval: (24 - 1) * 60 * 60 * 1000,
    dcMaxMessageSize: 65536,
    dcBufferThreshold: 262144,
    iceDisconnectGraceMs: 6000,
    dcChunkSize: 8,
    dcMaxTilesPerFrame: 32,
    dcReliable: true,
    dcOrdered: false,
    answerTimeout: 10000,
    maxControlBuffer: 500,
    // Flow control window capping frames in flight until acknowledged.
    ackWindow: 2,
    // A new frame also waits while the frames still unacknowledged hold this many bytes (one frame is always allowed). Frame
    // counts alone do not bound the queue: a full-screen change is hundreds of KB, and on a slow link that is seconds in front
    // of every ack and ping on the connection.
    ackWindowBytes: 384 * 1024,
    ackPollMs: 20,
    // A frame the client never acknowledges stops counting as in flight after this long. It must be longer than a frame takes
    // to cross a slow link, or the window opens again while the data is still on the way.
    ackTimeoutMs: 8000
  },
  // What the capture program knows about the desktop (macOS only; shared/protocol.md 11a-3).
  assist: {
    // A click waits at most this long for the answer what it would hit.
    hitTimeoutMs: 150,
    windowsTimeoutMs: 3000,
    showTimeoutMs: 3000,
    // Points: how small a control may be in an app that does not say what is in its window.
    unknownControlSize: 30
  },
  // Hardware-encoded video for viewers that can decode it (macOS only; shared/protocol.md 11a-2). Everything else gets tiles.
  video: {
    // The capture program: this environment variable, else the build output in the checkout. "off" turns video off.
    binaryEnv: "VIBE9_DESKTOP_STREAM",
    defaultBinary: "../../../native/desktop-stream/.build/release/desktop-stream",
    codecs: ["hevc", "h264"],
    maxFps: 60,
    firstCredits: 3,
    // No picture this long after a stream started, or after a key frame it could make was asked for: something is wrong.
    // macOS takes up to 5 s when it is just ending another capture.
    firstPictureMs: 7000,
    // A stream that ended is started again after these pauses before the viewer gets tiles. They leave time for a display that
    // is being unplugged or woken. One that never showed anything gets at most the first one, unless macOS refused the capture.
    restartPausesMs: [300, 1500, 3000],
    restartWindowMs: 60000,
    // A capture that went on showing pictures for this long does not count as one of those restarts.
    goodRunMs: 2000,
    // After the viewer got tiles instead, video is tried again after these pauses (the last one repeats). Tiles go on until
    // a picture comes, so a try that fails costs the viewer nothing.
    retryAfterTilesMs: [15000, 30000, 60000, 120000, 300000],
    // Video that ran this long before it stopped starts that list from the beginning again.
    retryResetMs: 60000,
    // Choosing displays quickly starts one stream per this time, not one per choice.
    minStartIntervalMs: 400,
    // At most one key frame per this time, however often the viewer asks.
    keyEveryMs: 250,
    // After a picture could not be handed to the connection.
    resendMs: 250,
    // Display plugged in, unplugged or resized while streaming.
    monitorCheckMs: 3000,
    qualityEveryMs: 1000,
    // One line in the log about what the viewer really gets.
    statsEveryMs: 10000,
    // A capture program that does not answer this long hangs.
    pingMs: 2000,
    // The capture program ends this long after the last viewer left.
    programIdleMs: 60000,
    // It takes macOS seconds to end a capture.
    killAfterMs: 10000,
    rate: {
      startBitrate: 8_000_000,
      // Size and bitrate of the pictures until the first ack, and how fast that ack must be for the full start bitrate.
      probeScale: 0.5,
      probeBitrate: 2_000_000,
      probeFastMs: 300,
      minBitrate: 400_000,
      maxBitrate: 20_000_000,
      smoothing: 0.25,
      assumedRoundTripMs: 50,
      roundTripWindowMs: 30000,
      // Time every picture of the last `standingMs`, and at least the last `standingPictures`, waited on the way: above high the
      // link is too slow for the bitrate, below low it has room.
      standingMs: 400,
      standingPictures: 8,
      // No link varies this much: the pictures before it say nothing any more.
      surelyQueueMs: 500,
      highQueueMs: 90,
      lowQueueMs: 30,
      lowQueueShare: 0.2,       // of the round trip, when that is more
      keyQueueMs: 400,
      decreaseEveryMs: 300,
      increaseEveryMs: 1000,
      recoverAfterMs: 5000,
      headroom: 0.85,
      maxDecrease: 0.5,
      minDecrease: 0.9,
      increase: 1.15,
      usedShare: 0.5,
      // What a picture that changes little may always have: full pictures per second in every mode.
      lightBitrate: 2_000_000,
      lightIncrease: 1.5,
      // Pictures on the way at once: enough to fill one round trip, never so many that they pile up.
      windowMarginMs: 50,
      minWindow: 3,
      maxWindow: 32,
      shrinkQueueMs: 150,
      minWindowBytes: 64 * 1024,
      maxWindowBytes: 700 * 1024,
      byteWindowMarginMs: 200,
      fullFpsBitrate: 1_500_000,
      lowFps: 30,
      scaleEveryMs: 4000,
      scaleUpMargin: 1.3,
      scales: [
        { scale: 1.0, minBitrate: 5_000_000 },
        { scale: 0.75, minBitrate: 2_500_000 },
        { scale: 0.55, minBitrate: 1_200_000 },
        { scale: 0.4, minBitrate: 0 }
      ],
      // The names a viewer can ask for in set-focus { quality }: the size is fixed, the bitrate still follows the link.
      presets: {
        ultra: { scale: 1.0, bitrate: 30_000_000 },
        high: { scale: 0.8, bitrate: 12_000_000 },
        standard: { scale: 0.6, bitrate: 6_000_000 },
        smooth: { scale: 0.42, bitrate: 2_000_000 }
      }
    }
  },

  robotSettings: {
    mouseDelay: 2,
    keyboardDelay: 2
  },

  throttling: {
    mouseThrottle: 8,
    // Longer throttle for Windows dragMouse to avoid starving the stream loop.
    dragMouseThrottleWin: 40,
    keyThrottle: 25,
    maxTextLength: 1000
  },

  // OS cursor shape sync for Windows resize handles.
  cursorShape: {
    throttleMs: 80
  },

  resourceManagement: {
    inactiveTimeout: 2 * 60 * 1000,
    memoryCheckInterval: 60000,
    memoryWarningThreshold: 1000,
    maxTimersPerClient: 100,
    maxChunkTimersPerClient: 50,
    disconnectGraceMs: 30000
  },

  streaming: {
    activeInterval: 60,
    idleInterval: 400,
    idleThreshold: 3,
    actionCaptureDelay: 50,
    chunkSize: 32,
    chunkDelay: 5
  },

  focus: {
    paddingTiles: 4
  },

  clipboard: {
    enabled: true,
    pollInterval: 1000,
    maxTextLength: 20000
  },

  displayWake: {
    enabled: true,
    throttleMs: 30000,
    macDurationSec: 5
  },

  // Windows desktop unlock bridge: detects secure desktop lock on capture failures.
  desktopUnlock: {
    pollIntervalMs: 2000,
    retryWaitMs: 3000,
    captureErrorThreshold: 5
  },

  // Sleep inhibitor configuration for system and display sleep.
  sleepInhibit: {
    defaultMode: "never",
    // Order is the dropdown order — the off state leads, then increasing block time.
    presets: {
      "none":  null,   // do not block sleep at all
      "30m": 30 * 60 * 1000,
      "1h":  60 * 60 * 1000,
      "2h":  2 * 60 * 60 * 1000,
      "4h":  4 * 60 * 60 * 1000,
      "24h": 24 * 60 * 60 * 1000,
      "never": null    // never auto-stop — block sleep the whole time
    }
  },

  // Virtual desktop switcher keys per platform.
  desktopSwitch: {
    darwin: {
      prev: { keyCode: 123, mods: "control down" },
      next: { keyCode: 124, mods: "control down" },
      new: { type: "missionControl" }
    },
    win32: {
      prev: ["left", ["control", "command"]],
      next: ["right", ["control", "command"]],
      new: ["d", ["control", "command"]]
    },
    linux: {
      prev: null,
      next: null,
      new: null
    }
  },

  logging: {
    lifecycle: false,
    errors: true,
    video: true,
    dpiDetection: false,
    focus: false,
    focusEveryFrames: 60,
    metrics: false,
    metricsEveryFrames: 30,
    webrtc: false,
    resizeStats: false,
    resizeStatsEveryFrames: 60
  }
};
