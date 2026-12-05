/**
 * Encode a single tile to binary (v2).
 * Format: [28-byte header + N-byte JPEG]
 *   tileIndex(4) x(4) y(4) width(4) height(4) imageSize(4) hash(4)
 */
function encodeTileBinary(tile) {
  const header = Buffer.alloc(28);
  header.writeUInt32LE(tile.tileIndex, 0);
  header.writeUInt32LE(tile.x, 4);
  header.writeUInt32LE(tile.y, 8);
  header.writeUInt32LE(tile.width, 12);
  header.writeUInt32LE(tile.height, 16);
  header.writeUInt32LE(tile.imageBuffer.length, 20);
  header.writeUInt32LE(tile.hash >>> 0, 24);
  return Buffer.concat([header, tile.imageBuffer]);
}

/**
 * Encode batch of tiles to binary (v2 — embeds hash per tile).
 * Format: [4B tileCount] + [8B timestamp Float64BE] + tile binaries
 */
export function encodeTilesBatch(tiles, timestamp) {
  const batchHeader = Buffer.alloc(12);
  batchHeader.writeUInt32LE(tiles.length, 0);
  batchHeader.writeDoubleBE(timestamp, 4);
  return Buffer.concat([batchHeader, ...tiles.map(encodeTileBinary)]);
}

import { remoteLog } from "../utils/remoteLog.js";
import { REMOTE_CONFIG } from "../REMOTE_CONFIG.js";
import { pushUiLog, getPermissions, refreshPermissionsAsync, triggerFastPermissionPoll } from "../../../api/ui.js";
import { requestAccessibilityPrompt } from "../../../cli/utils/permissions.js";
import { boundsOf, findCaptureProgram, readVideoRegion, startVideo } from "../video/startVideo.js";
import { captureProgram } from "../video/CaptureProgram.js";
import { DesktopAssist } from "../assist/DesktopAssist.js";
import { inputPipeline, isPlainObject } from "./InputPipeline.js";

// Video that stopped for one of these is not tried again before the viewer asks: it would stop the same way, or a person decided it.
const NO_VIDEO_RETRY = /^(permission|user-stopped|spawn|protocol|connection|exit 2$)/;

export class ScreenHandler {
  constructor(resourceManager, robot, options = {}) {
    this.resourceManager = resourceManager;
    this.robot = robot;
    this.onMonitorSelected = typeof options.onMonitorSelected === "function" ? options.onMonitorSelected : null;
    this.pipeline = options.pipeline ?? inputPipeline;
  }

  _enrichDimensions(clientData, dims) {
    const perms = getPermissions();
    const inputControlAllowed = process.platform !== "darwin" || Boolean(perms?.accessibility);
    // Video never has the pointer in it, whatever the last tile capture had.
    return {
      ...dims, cursorCaptured: Boolean(dims.cursorCaptured) && !this._viewerHasVideo(clientData), inputControlAllowed,
      // macOS counts the clicks of a double click by what they say, so the first one need not wait for the second.
      clickAtOnce: process.platform === "darwin",
      assist: inputControlAllowed && this._viewerHasVideo(clientData) ? clientData.assist?.describe() : undefined
    };
  }

  // A stream that is tried again after a fallback is not what the viewer has until its first picture went out: it has tiles.
  _viewerHasVideo(clientData) {
    return Boolean(clientData.video) && (!clientData.videoTrial || clientData.video.isShowing);
  }

  // The capture program, which knows what is where, runs only while a viewer gets video.
  _followVideo(clientData, protocol) {
    if (!clientData.video) {
      clientData.assist?.stop();
      clientData.assist = null;
      return;
    }
    clientData.assist ??= new DesktopAssist({
      program: captureProgram(findCaptureProgram()), monitors: clientData.monitorManager, config: REMOTE_CONFIG.assist,
      emit: (event, data) => protocol.emit(event, data)
    });
  }

  _applyRequestedMonitor(socket, clientData, requestedIndex) {
    if (!clientData?.monitorManager || !Number.isInteger(requestedIndex)) return false;
    if (requestedIndex === clientData.monitorManager.getActiveIndex()) {
      this.onMonitorSelected?.(socket, requestedIndex);
      return false;
    }
    if (!clientData.monitorManager.setActive(requestedIndex)) return false;
    const entry = clientData.monitorManager.getActive();
    if (!entry) return false;
    clientData.tileManager.setMonitor(entry.mon);
    this.onMonitorSelected?.(socket, entry.index);
    return true;
  }

  setupScreenHandlers(socket, requireAuth, protocol) {
    socket.on("select_monitor", requireAuth(async (data) => {
      const clientData = this.resourceManager.getClient(socket.id);
      if (!clientData?.monitorManager) return;
      const index = typeof data?.index === "number" && Number.isInteger(data.index) ? data.index : null;
      if (index === null || !clientData.monitorManager.setActive(index)) return;
      const entry = clientData.monitorManager.getActive();
      if (!entry) return;
      this.onMonitorSelected?.(socket, entry.index);

      try {
        // Switch the TileManager to the new monitor: this recomputes the tile
        // grid and clears all cached state so the next frame is a full refresh.
        clientData.tileManager.setMonitor(entry.mon);

        // Tell the client the new canvas size + tag the upcoming frame so it can
        // swap its canvas before the first tiles of this monitor arrive. Dimensions
        // come straight from metadata (no capture) so this can't fail mid-switch.
        const tm = clientData.tileManager;
        protocol.emit("screen-dimensions", this._enrichDimensions(clientData, {
          width: tm.scaledWidth,
          height: tm.scaledHeight,
          tileWidth: tm.tileSize,
          tileHeight: tm.tileSize,
          tileCount: tm.totalTiles,
          scaleFactor: tm.scaleFactor,
          originalWidth: tm.screenWidth,
          originalHeight: tm.screenHeight,
          cursorCaptured: Boolean(tm.cursorCaptured)
        }));
        protocol.emit("frame_meta", {
          monitorIndex: entry.index,
          captureW: entry.w,
          captureH: entry.h
        });
        // The viewer threw its picture away; a still screen makes no new one by itself.
        if (clientData.video && !clientData.video.setBounds(boundsOf(entry))) clientData.video.requestKey();

        clientData.idleFrameCount = 0;
        this.resourceManager.updateClientActivity(socket.id);
        remoteLog.lifecycle(`🖥️ Monitor switched → #${entry.index} (${entry.name} ${entry.w}x${entry.h})`);
      } catch (error) {
        remoteLog.error("Monitor switch error:", error);
        protocol.emit("screen-error", { error: error.message });
      }
    }));

    socket.on("request-screen", requireAuth(async () => {
      const clientData = this.resourceManager.getClient(socket.id);
      if (!clientData) return;
      if (this._viewerHasVideo(clientData)) return clientData.video.requestKey();
      try {
        const changedTiles = await clientData.tileManager.detectChangedTiles();
        if (changedTiles.length > 0) {
          protocol.sendTiles({ tiles: changedTiles, timestamp: Date.now() }, encodeTilesBatch);
        }
        this.resourceManager.updateClientActivity(socket.id);
      } catch (error) {
        remoteLog.error("Tile capture error:", error);
        protocol.emit("screen-error", { error: error.message });
      }
    }));

    socket.on("request-screen-with-hashes", requireAuth(async (data) => {
      const clientData = this.resourceManager.getClient(socket.id);
      if (!clientData) return;
      // A viewer that still waits for its first picture asks this way; tiles would only be in its way.
      if (this._viewerHasVideo(clientData)) return clientData.video.requestKey();
      try {
        const clientTileHashes = Array.isArray(data?.tileHashes) ? data.tileHashes : [];
        const result = await clientData.tileManager.compareClientTileHashes(clientTileHashes);

        if (result?.tiles?.length > 0) {
          protocol.sendTiles({
            tiles: result.tiles,
            timestamp: Date.now()
          }, encodeTilesBatch);
        }
        this.resourceManager.updateClientActivity(socket.id);
      } catch (error) {
        // "The handle is invalid" is expected when the host is on the Winlogon
        // (secure) desktop — capture is blocked there. Skip the spam; other
        // errors still log.
        if (!/handle is invalid/i.test(error.message)) remoteLog.error("Tile capture with hashes error:", error);
        protocol.emit("screen-error", { error: error.message });
      }
    }));

    socket.on("start-streaming", requireAuth(async (data) => {
      const clientData = this.resourceManager.getClient(socket.id);
      if (!clientData) return;

      if (clientData.streamingTimeout) {
        clearTimeout(clientData.streamingTimeout);
        clientData.streamingTimeout = null;
      }
      const previousVideo = clientData.video;
      clientData.video = null;
      clearTimeout(clientData.videoRetryTimer);
      clientData.videoRetryTimer = null;
      clientData.videoRetries = 0;
      clientData.videoTrial = false;
      // A client that enlarges a region says so again after each start.
      clientData.videoRegion = null;

      remoteLog.lifecycle("🚀 Remote streaming started");
      // Surface active tile codec in /logs to verify WebP is live (once per stream start)
      const { tileFormat, webpEffort, jpegQuality } = REMOTE_CONFIG.pipeline;
      pushUiLog(`🖼️ Remote stream codec: ${tileFormat.toUpperCase()}${tileFormat === "webp" ? ` (effort=${webpEffort})` : ""} q=${jpegQuality}`);
      clientData.idleFrameCount = 0;
      clientData.isStreaming = true;
      clientData._protocol = protocol;
      // Bump generation so any leftover loop self-exits (prevents 2 loops sharing isProcessing)
      clientData.streamGen = (clientData.streamGen || 0) + 1;
      const myGen = clientData.streamGen;

      // Fast-start first frame: encode Frame 1 at lightweight smooth preview so the user sees
      // the live desktop immediately, then promote on Frame 1 tile-ack with zero cooldown.
      if (data?.fastStart === true) {
        const presets = REMOTE_CONFIG.pipeline.qualityPresets || {};
        if (!clientData.baseProfile && !clientData.manualQuality) {
          clientData.qualityMode = "auto";
          const ultra = presets.ultra || { outputScale: 1.0, jpegQuality: 92 };
          clientData.baseProfile = { outputScale: ultra.outputScale, jpegQuality: ultra.jpegQuality };
        }
        clientData.fastStartActive = true;
        clientData.fastStartDelivered = false;
        clientData.fastStartFrameTs = null;
        this._applyLinkLevel(clientData);
      } else {
        clientData.fastStartActive = false;
        clientData.fastStartDelivered = false;
        clientData.fastStartFrameTs = null;
      }

      // At most one tile loop. It also runs while video is tried again after a fallback, until that shows a picture.
      let tilesRunning = false;
      const runTiles = () => {
        if (tilesRunning) return;
        tilesRunning = true;
        streamLoop();
      };
      const streamLoop = async () => {
        if (!socket.connected || !clientData.isStreaming || clientData.streamGen !== myGen || clientData.video?.isShowing) {
          clientData.streamingTimeout = null;
          tilesRunning = false;
          return;
        }
        // App-level flow control (window=N): if N frames are already in flight,
        // wait — caps the hidden SCTP queue so it can't grow into multi-second
        // delay (bufferedAmount doesn't reflect the SCTP buffer).
        clientData.inFlight ??= new Set();
        clientData.inFlightBytes ??= new Map();
        let bytesInFlight = 0;
        for (const n of clientData.inFlightBytes.values()) bytesInFlight += n;
        if (clientData.inFlight.size >= REMOTE_CONFIG.webrtc.ackWindow
          || (clientData.inFlight.size > 0 && bytesInFlight >= REMOTE_CONFIG.webrtc.ackWindowBytes)) {
          clientData.streamingTimeout = setTimeout(streamLoop, REMOTE_CONFIG.webrtc.ackPollMs);
          return;
        }
        try {
          const frameStart = performance.now();
          const frameTs = Date.now();
          const result = await clientData.tileManager.detectChangedTilesWithHashes();
          // Video came back meanwhile: these would only send the viewer back to its tile canvas.
          if (clientData.video?.isShowing) return streamLoop();

            if (result.dimensionsChanged && socket.connected) {
              const tm = clientData.tileManager;
              protocol.emit("screen-dimensions", this._enrichDimensions(clientData, {
                width: tm.scaledWidth,
                height: tm.scaledHeight,
                tileWidth: tm.tileSize,
                tileHeight: tm.tileSize,
                tileCount: tm.totalTiles,
                scaleFactor: tm.scaleFactor,
                originalWidth: tm.screenWidth,
                originalHeight: tm.screenHeight,
                cursorCaptured: Boolean(tm.cursorCaptured)
              }));
            }

            if (result.tiles.length > 0 && socket.connected) {
              const sent = protocol.sendTiles({ tiles: result.tiles, timestamp: frameTs, currentHashes: result.currentHashes }, encodeTilesBatch);
              clientData.tileManager.commitHashes(sent || []);
              clientData.idleFrameCount = 0;
              // Capture succeeded → clear the secure-desktop error counter.
              clientData.captureErrorCount = 0;
              // Mark frame in-flight; cleared by "tile-ack" (browser) or per-frame timeout.
              if (sent?.length) {
                if (clientData.fastStartActive && clientData.fastStartFrameTs == null) {
                  clientData.fastStartFrameTs = frameTs;
                }
                clientData.inFlight.add(frameTs);
                clientData.inFlightBytes.set(frameTs, sent.reduce((n, t) => n + (t.imageBuffer?.length || 0), 0));
                clientData.ackTimers ??= new Map();
                const timer = setTimeout(() => {
                  clientData.inFlight.delete(frameTs);
                  clientData.inFlightBytes?.delete(frameTs);
                  clientData.ackTimers.delete(frameTs);
                }, REMOTE_CONFIG.webrtc.ackTimeoutMs);
                clientData.ackTimers.set(frameTs, timer);
              }
            } else {
            clientData.idleFrameCount++;
          }

          const { activeInterval, idleInterval, idleThreshold } = this.resourceManager.getStreamingConfig();
          const baseInterval = clientData.idleFrameCount >= idleThreshold ? idleInterval : activeInterval;
          const nextInterval = Math.max(0, baseInterval - (performance.now() - frameStart));
          clientData.streamingTimeout = setTimeout(streamLoop, nextInterval);
        } catch (error) {
          // Throttle log — screen locked / display off throws "handle is invalid" every frame.
          const now = Date.now();
          if (!clientData.lastStreamErrorAt || now - clientData.lastStreamErrorAt > 10000) {
            remoteLog.error("Auto streaming error:", error);
            clientData.lastStreamErrorAt = now;
          }
          // Count consecutive capture failures — used by remoteSocket as a fallback
          // "host locked" signal when the unlock worker isn't running yet.
          clientData.captureErrorCount = (clientData.captureErrorCount || 0) + 1;
          clientData.streamingTimeout = setTimeout(streamLoop, 200);
        }
      };

      // The video stream can give up at any time, also before the viewer has its dimensions; tiles come after those.
      let hasDimensions = false;
      const onMonitorCheck = () => { if (this._followMonitors(clientData)) this._sendDimensions(clientData, protocol); };
      // What made video stop may pass (the capture service fell silent for a while), so it is tried again now and then.
      const retryVideoLater = () => {
        const pauses = REMOTE_CONFIG.video.retryAfterTilesMs;
        const ms = pauses[Math.min(clientData.videoRetries, pauses.length - 1)];
        clientData.videoRetries++;
        clientData.videoRetryTimer = setTimeout(retryVideo, ms);
        return ms;
      };
      const retryVideo = () => {
        clientData.videoRetryTimer = null;
        if (!socket.connected || !clientData.isStreaming || clientData.streamGen !== myGen || clientData.video) return;
        remoteLog.lifecycle("video: trying again after tiles");
        clientData.videoTrial = true;
        clientData.video = startVideo({
          clientData, protocol, offer: data?.video, previous: null, onMonitorCheck, onFail: onVideoFail,
          // The viewer learns that it has the desktop help again.
          onShowing: () => this._sendDimensions(clientData, protocol)
        });
        if (!clientData.video) return retryVideoLater();
        this._followVideo(clientData, protocol);
      };
      const onVideoFail = (failure) => {
        const reason = failure.split(":")[0];
        const showed = Boolean(clientData.video?.isShowing);
        // One that ran for a good while counts as working: the next fallback starts with the short pause again.
        if ((clientData.video?.shownForMs() ?? 0) >= REMOTE_CONFIG.video.retryResetMs) clientData.videoRetries = 0;
        clientData.video = null;
        this._followVideo(clientData, protocol);
        // These are the same again later, or a person decided them.
        const retryInMs = NO_VIDEO_RETRY.test(failure) ? null : retryVideoLater();
        protocol.emit("video-stopped", retryInMs === null ? { reason } : { reason, retryInMs });
        // Somebody at the computer ended the sharing: showing the screen another way is not for us to decide.
        if (reason === "user-stopped") { clientData.isStreaming = false; return; }
        // The tiles' quality is news again: the viewer was told the video's.
        clientData._lastQualityKey = null;
        this._applyLinkLevel(clientData);
        this._followMonitors(clientData);
        // A retry that never showed anything: the tiles went on all the time and the viewer has them.
        if (!hasDimensions || (tilesRunning && !showed)) return;
        clientData.tileManager.lastTileChecksums.clear();
        this._sendDimensions(clientData, protocol);
        runTiles();
      };

      try {
        if (typeof data?.monitorIndex === "number" && Number.isInteger(data.monitorIndex)) {
          this._applyRequestedMonitor(socket, clientData, data.monitorIndex);
        }
        clientData.video = startVideo({ clientData, protocol, offer: data?.video, previous: previousVideo, onMonitorCheck, onFail: onVideoFail });
        this._followVideo(clientData, protocol);
        // Reset tile hashes so server sends a full frame on restart
        clientData.tileManager.lastTileChecksums.clear();
        refreshPermissionsAsync().catch(() => {});
        const dimensions = await clientData.tileManager.getScreenDimensions();
        protocol.emit("screen-dimensions", this._enrichDimensions(clientData, dimensions));
      } catch (err) {
        remoteLog.error("Get dimensions error:", err);
        if (clientData.video !== previousVideo) previousVideo?.stop();
      }

      hasDimensions = true;
      if (!clientData.video) runTiles();
    }));

    socket.on("stop-streaming", () => {
      const clientData = this.resourceManager.getClient(socket.id);
      if (!clientData) return;
      clientData.isStreaming = false;
      clearTimeout(clientData.videoRetryTimer);
      clientData.videoRetryTimer = null;
      clientData.video?.stop();
      clientData.video = null;
      this._followVideo(clientData, protocol);
      clientData.fastStartActive = false;
      clientData.fastStartDelivered = false;
      clientData.fastStartFrameTs = null;
      if (clientData.streamingTimeout) {
        clearTimeout(clientData.streamingTimeout);
        clientData.streamingTimeout = null;
      }
      clientData.inFlight?.clear?.();
      clientData.inFlightBytes?.clear?.();
      if (clientData.ackTimers) {
        for (const t of clientData.ackTimers.values()) clearTimeout(t);
        clientData.ackTimers.clear();
      }
    // Release screen buffers while idle — first frame after restart is full refresh
    clientData.tileManager?.clearMemory?.();
    remoteLog.lifecycle("⏹️ Remote streaming stopped");
  });

    // Browser acks a rendered frame → release all in-flight frames with ts <= ack
    // (those have been painted) so the window frees up for the next frame.
    socket.on("tile-ack", requireAuth((data) => {
      const clientData = this.resourceManager.getClient(socket.id);
      if (!clientData) return;
      const ts = data?.ts;
      if (typeof ts !== "number") return;
      this._observeAck(clientData, ts);
      clientData.inFlight ??= new Set();
      clientData.ackTimers ??= new Map();
      for (const fts of [...clientData.inFlight]) {
        if (fts <= ts) {
          clientData.inFlight.delete(fts);
          clientData.inFlightBytes?.delete(fts);
          const timer = clientData.ackTimers.get(fts);
          if (timer) { clearTimeout(timer); clientData.ackTimers.delete(fts); }
        }
      }
    }));

    socket.on("video-ack", requireAuth((data) => {
      this.resourceManager.getClient(socket.id)?.video?.ack(data?.seq);
    }));

    socket.on("video-region", requireAuth((data) => {
      const clientData = this.resourceManager.getClient(socket.id);
      if (!clientData) return;
      clientData.videoRegion = readVideoRegion(data);
      clientData.video?.setRegion(clientData.videoRegion);
    }));

    socket.on("video-key", requireAuth(() => {
      this.resourceManager.getClient(socket.id)?.video?.requestKey();
    }));

    socket.on("typing-watch", requireAuth((data) => {
      this.resourceManager.getClient(socket.id)?.assist?.watchTyping(data?.on === true);
    }));

    socket.on("desktop-windows", requireAuth(async (data, callback) => {
      if (typeof callback !== "function") return;
      callback({ windows: (await this.resourceManager.getClient(socket.id)?.assist?.windows()) ?? null });
    }));

    socket.on("desktop-show", requireAuth((data, callback) => {
      if (typeof callback !== "function") return;
      if (!isPlainObject(data) || !Number.isSafeInteger(data.id)) return callback({ shown: null });
      const id = data.id;
      // A window brought to the front decides where the next keys go: it waits behind the input sent before it.
      const accepted = this.pipeline.submit(socket, {
        run: async () => callback({ shown: (await this.resourceManager.getClient(socket.id)?.assist?.show(id)) ?? null }),
        onRefuse: (epoch) => { try { socket.emit("input:rejected", { reason: "queue-full", epoch }); } catch { /* the link is gone */ } }
      });
      if (!accepted) callback({ shown: null });
    }));

    socket.on("get-screen-dimensions", requireAuth(async (data) => {
      const clientData = this.resourceManager.getClient(socket.id);
      if (!clientData) return;
      try {
        // Refresh robotjs's cached virtual-screen metrics so mouse coords stay
        // correct after the monitor layout changed since agent start (robotjs
        // caches them on first moveMouse and never re-reads — robotjs#678).
        // Cheap; called on every remote-desktop open.
        this.robot?.updateScreenMetrics?.();
        refreshPermissionsAsync().catch(() => {});
        // Refresh monitors BEFORE reading dimensions so plug/unplug + requested monitorIndex
        // both take effect before Frame 1 / dimensions are emitted.
        if (clientData.monitorManager) {
          const changed = clientData.monitorManager.refresh();
          const switched = typeof data?.monitorIndex === "number" && Number.isInteger(data.monitorIndex)
            ? this._applyRequestedMonitor(socket, clientData, data.monitorIndex)
            : false;
          // Monitor set changed since last open → the TileManager's pinned
          // node-screenshots handle is stale (corrupt/throwing → black canvas).
          // Re-pin to the active monitor so the next frame is fresh.
          if (changed && !switched) {
            const entry = clientData.monitorManager.getActive();
            if (entry) clientData.tileManager.setMonitor(entry.mon);
          }
          const active = clientData.monitorManager.getActive();
          if (active) clientData.video?.setBounds(boundsOf(active));
        }
        const dimensions = await clientData.tileManager.getScreenDimensions();
        protocol.emit("screen-dimensions", this._enrichDimensions(clientData, dimensions));
        // Re-send monitor list: the initial "monitors" emit on socket setup
        // races the client's listener registration (client opens the remote UI
        // after connect), so the first event is lost and the switcher never
        // renders. get-screen-dimensions is emitted on every mount, so
        // piggyback here to guarantee the list reaches an active listener.
        if (clientData.monitorManager) {
          protocol.emit("monitors", {
            list: clientData.monitorManager.list(),
            activeIndex: clientData.monitorManager.getActiveIndex()
          });
        }
      } catch (error) {
        remoteLog.error("Get dimensions error:", error);
        protocol.emit("screen-error", { error: error.message });
      }
    }));

    socket.on("boost-stream", requireAuth(() => {
      const clientData = this.resourceManager.getClient(socket.id);
      if (!clientData) return;
      clientData.idleFrameCount = 0;
    }));

    socket.on("request-accessibility", requireAuth(() => {
      requestAccessibilityPrompt();
      triggerFastPermissionPoll();
    }));

    socket.on("set-focus", requireAuth((data) => {
      const clientData = this.resourceManager.getClient(socket.id);
      if (!clientData) return;
      // Only a plain {x, y, w, h} of finite numbers is a focus rectangle; anything else clears it.
      const r = data?.rect;
      const rect = r && typeof r === "object" && !Array.isArray(r) && ["x", "y", "w", "h"].every((k) => Number.isFinite(r[k])) ? r : null;
      // Adaptive quality — pick tier from effective pixel density (viewer/agent ratio)
      const zoom = typeof data?.zoom === "number" ? data.zoom : 1;
      const viewerWidth = typeof data?.viewerWidth === "number" ? data.viewerWidth : 0;
      const dpr = typeof data?.dpr === "number" ? data.dpr : 1;
      const requestedQuality = typeof data?.quality === "string" ? data.quality : null;
      const presets = REMOTE_CONFIG.pipeline.qualityPresets || {};
      const minScale = REMOTE_CONFIG.pipeline.minOutputScale ?? 0.25;
      const maxScale = REMOTE_CONFIG.pipeline.maxOutputScale ?? 1.0;

      if (requestedQuality && Object.hasOwn(presets, requestedQuality)) {
        const preset = presets[requestedQuality];
        const s = typeof data?.targetScale === "number" && Number.isFinite(data.targetScale)
          ? Math.max(minScale, Math.min(maxScale, data.targetScale))
          : preset.outputScale;
        const q = typeof data?.targetQuality === "number" && Number.isFinite(data.targetQuality)
          ? Math.max(30, Math.min(95, Math.round(data.targetQuality)))
          : preset.jpegQuality;
        clientData.qualityMode = requestedQuality;
        clientData.manualQuality = { outputScale: s, jpegQuality: q };
        clientData.baseProfile = clientData.manualQuality;
      } else if (requestedQuality === "auto") {
        const wasManual = Boolean(clientData.manualQuality);
        clientData.qualityMode = "auto";
        clientData.manualQuality = null;
        if (wasManual) { clientData.linkLevel = 0; clientData.fastRun = 0; }
        // In explicit Auto mode, start at Ultra HD (100% scale, q=92) on good links; _observeAck steps down if slow.
        const ultra = presets.ultra || { outputScale: 1.0, jpegQuality: 92 };
        clientData.baseProfile = { outputScale: ultra.outputScale, jpegQuality: ultra.jpegQuality };
      } else {
        // Legacy client without `quality` field: keep original pickProfile + adaptive levels behaviour.
        clientData.qualityMode = null;
        clientData.manualQuality = null;
        clientData.baseProfile = clientData.tileManager.pickProfile({ zoom, viewerWidth, dpr });
      }
      if (data?.fastStart === true && !clientData.fastStartDelivered) {
        clientData.fastStartActive = true;
      }
      clientData._protocol = protocol;
      this._applyLinkLevel(clientData);
      clientData.video?.setMode(clientData.qualityMode ?? "auto");
      clientData.tileManager.setFocusRect(rect);
      if (rect) {
        const active = clientData.tileManager.activeTileSet?.size || 0;
        const total = clientData.tileManager.totalTiles;
        const pct = total ? ((active / total) * 100).toFixed(0) : 0;
        remoteLog.focus(`🎯 [Focus] rect=${rect.x},${rect.y} ${rect.w}x${rect.h} | tiles ${active}/${total} (${pct}%)`);
      } else {
        remoteLog.focus("🎯 [Focus] cleared → full screen");
      }
    }));
  }
  // The tile loop notices a changed display when it captures; video does not go through it, so it looks here.
  _followMonitors(clientData) {
    if (!clientData.monitorManager.refresh()) return false;
    const entry = clientData.monitorManager.getActive();
    if (!entry) return false;
    clientData.tileManager.setMonitor(entry.mon);
    clientData.video?.setBounds(boundsOf(entry));
    return true;
  }

  async _sendDimensions(clientData, protocol) {
    try {
      protocol.emit("screen-dimensions", this._enrichDimensions(clientData, await clientData.tileManager.getScreenDimensions()));
      protocol.emit("monitors", { list: clientData.monitorManager.list(), activeIndex: clientData.monitorManager.getActiveIndex() });
    } catch (err) {
      remoteLog.error("Get dimensions error:", err);
    }
  }

  // The picture the viewer asked for, stepped down by the link level. Nothing changes while the level is 0 (a fast link).
  _applyLinkLevel(clientData) {
    if (clientData.fastStartActive) {
      const preview = { outputScale: 0.45, jpegQuality: 45 };
      clientData.tileManager.setProfile?.(preview);
      this._emitStreamQuality(clientData, "smooth", preview);
      return;
    }
    if (clientData.manualQuality) {
      clientData.tileManager.setProfile?.(clientData.manualQuality);
      this._emitStreamQuality(clientData, clientData.qualityMode || "ultra", clientData.manualQuality);
      return;
    }
    const base = clientData.baseProfile;
    const cfg = REMOTE_CONFIG.pipeline.adaptive;
    if (!base || !cfg?.enabled) { clientData.tileManager.setProfile?.(base); return; }
    const levels = clientData.qualityMode === "auto" && cfg.autoLevels?.length ? cfg.autoLevels : cfg.levels;
    const level = levels[Math.min(clientData.linkLevel || 0, levels.length - 1)];
    const minScale = REMOTE_CONFIG.pipeline.minOutputScale ?? 0.25;
    const nextProfile = {
      ...base,
      outputScale: Math.max(minScale, (base.outputScale ?? 1) * level.scale),
      jpegQuality: Math.min(base.jpegQuality ?? level.quality, level.quality)
    };
    clientData.tileManager.setProfile?.(nextProfile);
    if (clientData.qualityMode === "auto") {
      this._emitStreamQuality(clientData, level.tier || "ultra", nextProfile);
    }
  }

  _emitStreamQuality(clientData, tier, profile) {
    if (clientData.video) return;
    const mode = clientData.qualityMode || "auto";
    const key = `${mode}:${tier}:${profile.outputScale.toFixed(2)}:${profile.jpegQuality}`;
    if (clientData._lastQualityKey === key) return;
    clientData._lastQualityKey = key;
    clientData._protocol?.emit?.("stream-quality", {
      mode,
      tier,
      outputScale: profile.outputScale,
      jpegQuality: profile.jpegQuality,
      rttMs: clientData.ackEma != null ? Math.round(clientData.ackEma) : null
    });
  }

  // `ts` is when the frame was cut; now is when the viewer says it drew it. Slow means the link cannot carry this picture.
  _observeAck(clientData, ts) {
    const cfg = REMOTE_CONFIG.pipeline.adaptive;
    // Fast-start promotion: as soon as Frame 1 is rendered & acknowledged, immediately upgrade
    // to full target clarity (Ultra HD on good links, or manual preset) with zero cooldown.
    if (clientData.fastStartActive && (clientData.fastStartFrameTs == null || ts >= clientData.fastStartFrameTs)) {
      clientData.fastStartActive = false;
      clientData.fastStartDelivered = true;
      clientData.fastStartFrameTs = null;
      clientData.linkLevel = 0;
      clientData.fastRun = 0;
      clientData.linkLevelAt = 0;
      const latency = Date.now() - ts;
      if (!clientData.manualQuality && cfg?.enabled && Number.isFinite(latency) && latency > cfg.slowAckMs) {
        clientData.linkLevel = 1;
      }
      this._applyLinkLevel(clientData);
      clientData.idleFrameCount = 0;
      return;
    }
    if (!cfg?.enabled || !clientData.baseProfile || clientData.manualQuality) return;
    const now = Date.now();
    const latency = now - ts;
    if (!Number.isFinite(latency) || latency < 0) return;
    clientData.ackEma = clientData.ackEma == null ? latency : clientData.ackEma + cfg.emaAlpha * (latency - clientData.ackEma);
    const levels = clientData.qualityMode === "auto" && cfg.autoLevels?.length ? cfg.autoLevels : cfg.levels;
    const level = clientData.linkLevel || 0;
    if (now - (clientData.linkLevelAt || 0) < cfg.cooldownMs) return;
    if (clientData.ackEma > cfg.slowAckMs && level < levels.length - 1) {
      clientData.linkLevel = level + 1;
      clientData.fastRun = 0;
    } else if (clientData.ackEma < cfg.fastAckMs && level > 0) {
      clientData.fastRun = (clientData.fastRun || 0) + 1;
      if (clientData.fastRun < cfg.fastFramesToStepUp) return;
      clientData.linkLevel = level - 1;
      clientData.fastRun = 0;
    } else {
      if (clientData.ackEma >= cfg.fastAckMs) clientData.fastRun = 0;
      return;
    }
    clientData.linkLevelAt = now;
    remoteLog.lifecycle(`📶 link level ${level} → ${clientData.linkLevel} (ack ${Math.round(clientData.ackEma)} ms)`);
    this._applyLinkLevel(clientData);
  }
}
