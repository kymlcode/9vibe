// Resolve real human-readable display names for multi-monitor remote desktop.
// On macOS, node-screenshots (xcap) reads AppKit's NSScreen.screens which stays stale in a headless
// Node process after display wake/hot-plug and falls back to "Unknown Monitor <id>".
// CoreDisplay_DisplayCreateInfoDictionary queries WindowServer live with <1ms latency.
import { execFile } from "node:child_process";
import { createRequire } from "node:module";

const require = createRequire(import.meta.url);

const GENERIC_NAME_RE = /^(?:unknown monitor\b.*|\\\\\.\\display\d+|display\s*#?\d*)$/i;
const BUILTIN_GENERIC_RE = /^(?:color lcd|彩色\s*lcd|internal\s+display)$/i;

let darwinBinding = null;
let darwinBindingTried = false;
let profilerCache = null;
let profilerCacheAt = 0;
let profilerRefreshInFlight = false;
const PROFILER_TTL_MS = 15_000;

function loadDarwinCoreDisplay() {
  if (darwinBindingTried) return darwinBinding;
  darwinBindingTried = true;
  if (process.platform !== "darwin") return null;
  try {
    const koffi = require("koffi");
    const coreDisplay = koffi.load("/System/Library/Frameworks/CoreDisplay.framework/CoreDisplay");
    const coreFoundation = koffi.load("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation");
    const coreGraphics = koffi.load("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics");

    const createInfoDict = coreDisplay.func("void *CoreDisplay_DisplayCreateInfoDictionary(uint32_t display)");
    const cfDictGetValue = coreFoundation.func("void *CFDictionaryGetValue(void *theDict, void *key)");
    const cfDictGetCount = coreFoundation.func("long CFDictionaryGetCount(void *theDict)");
    const cfDictGetKeysAndValues = coreFoundation.func(
      "void CFDictionaryGetKeysAndValues(void *theDict, _Out_ void **keys, _Out_ void **values)"
    );
    const cfStringCreate = coreFoundation.func(
      "void *CFStringCreateWithCString(void *alloc, const char *cStr, uint32_t encoding)"
    );
    const cfStringGetCString = coreFoundation.func(
      "bool CFStringGetCString(void *theString, _Out_ char *buffer, long bufferSize, uint32_t encoding)"
    );
    const cfRelease = coreFoundation.func("void CFRelease(void *cf)");
    const cgDisplayIsBuiltin = coreGraphics.func("int CGDisplayIsBuiltin(uint32_t display)");

    const UTF8 = 0x08000100;
    const productNameKey = cfStringCreate(null, "DisplayProductName", UTF8);

    const readCfString = (ref) => {
      if (!ref) return null;
      const buf = Buffer.alloc(512);
      if (!cfStringGetCString(ref, buf, buf.length, UTF8)) return null;
      const end = buf.indexOf(0);
      return buf.toString("utf8", 0, end === -1 ? buf.length : end).trim() || null;
    };

    darwinBinding = {
      lookup(displayId) {
        if (!Number.isInteger(displayId) || displayId <= 0) return null;
        let isBuiltin = false;
        try { isBuiltin = cgDisplayIsBuiltin(displayId) !== 0; } catch {}
        let dict = null;
        try {
          dict = createInfoDict(displayId);
          if (!dict) return { name: null, isBuiltin };
          const namesDict = cfDictGetValue(dict, productNameKey);
          if (!namesDict) return { name: null, isBuiltin };
          const count = Number(cfDictGetCount(namesDict));
          if (!Number.isFinite(count) || count <= 0 || count > 64) return { name: null, isBuiltin };
          const keys = new Array(count).fill(null);
          const vals = new Array(count).fill(null);
          cfDictGetKeysAndValues(namesDict, keys, vals);
          let fallbackName = null;
          let englishName = null;
          for (let i = 0; i < count; i++) {
            const locale = readCfString(keys[i]) || "";
            const val = readCfString(vals[i]);
            if (!val) continue;
            if (!fallbackName) fallbackName = val;
            if (/^en(?:[_-]|$)/i.test(locale) && !englishName) englishName = val;
          }
          return { name: englishName || fallbackName, isBuiltin };
        } catch {
          return { name: null, isBuiltin };
        } finally {
          if (dict) {
            try { cfRelease(dict); } catch {}
          }
        }
      },
    };
  } catch {
    darwinBinding = null;
  }
  return darwinBinding;
}

// Secondary macOS fallback via non-blocking system_profiler (never stalls setupRemoteHandlers / terminal:ready).
function lookupDarwinProfilerNames() {
  if (process.platform !== "darwin") return new Map();
  const now = Date.now();
  const fresh = profilerCache && now - profilerCacheAt < PROFILER_TTL_MS;
  if (!fresh && !profilerRefreshInFlight) {
    profilerRefreshInFlight = true;
    execFile("/usr/sbin/system_profiler", ["SPDisplaysDataType", "-json"], {
      timeout: 2500,
      maxBuffer: 2 * 1024 * 1024,
      encoding: "utf8",
    }, (err, out) => {
      profilerRefreshInFlight = false;
      if (err || !out) {
        profilerCacheAt = Date.now();
        return;
      }
      const map = new Map();
      try {
        const parsed = JSON.parse(out);
        for (const gpu of parsed?.SPDisplaysDataType || []) {
          for (const ndrv of gpu?.spdisplays_ndrvs || []) {
            const rawId = ndrv?._spdisplays_displayID;
            const id = typeof rawId === "string"
              ? parseInt(rawId, rawId.startsWith("0x") ? 16 : 10)
              : Number(rawId);
            const name = typeof ndrv?._name === "string" ? ndrv._name.trim() : "";
            const displayType = String(ndrv?.spdisplays_display_type || "");
            const isBuiltin = /built-in/i.test(displayType) || ndrv?.spdisplays_connection_type === "spdisplays_internal";
            if (Number.isInteger(id) && id > 0) {
              map.set(id, { name: name || null, isBuiltin });
            }
          }
        }
      } catch {
        // Best effort only.
      }
      profilerCache = map;
      profilerCacheAt = Date.now();
    });
  }
  return profilerCache || new Map();
}

export function isGenericDisplayName(name) {
  if (typeof name !== "string") return true;
  const trimmed = name.trim();
  return !trimmed || GENERIC_NAME_RE.test(trimmed);
}

function friendlyBuiltinName(scale) {
  return scale >= 2 ? "Built-in Retina Display" : "Built-in Display";
}

function defaultDarwinLookup(displayId) {
  const core = loadDarwinCoreDisplay();
  const info = core?.lookup(displayId) || null;
  if (info?.name) return info;
  const prof = lookupDarwinProfilerNames().get(displayId);
  if (prof) {
    return {
      name: prof.name || info?.name || null,
      isBuiltin: prof.isBuiltin || Boolean(info?.isBuiltin),
    };
  }
  return info;
}

/**
 * Resolves clean, human-readable names for a list of node-screenshots Monitor objects.
 * Deduplicates identical monitor models with " (1)", " (2)" suffixes.
 */
export function resolveDisplayNames(monitors, options = {}) {
  const platform = options.platform ?? process.platform;
  const darwinLookup = options.darwinLookup ?? defaultDarwinLookup;

  const rawResolved = monitors.map((mon, index) => {
    const rawName = typeof mon?.name === "function" ? String(mon.name() || "").trim() : "";
    const displayId = typeof mon?.id === "function" ? Number(mon.id()) : NaN;
    const scale = typeof mon?.scaleFactor === "function" ? Number(mon.scaleFactor()) || 1 : 1;
    const primary = typeof mon?.isPrimary === "function" ? Boolean(mon.isPrimary()) : index === 0;

    if (platform === "darwin") {
      const info = Number.isInteger(displayId) && displayId > 0 ? darwinLookup(displayId) : null;
      const coreName = info?.name ? String(info.name).trim() : "";
      if (info?.isBuiltin) {
        if (!coreName || BUILTIN_GENERIC_RE.test(coreName)) {
          return friendlyBuiltinName(scale);
        }
        return coreName;
      }
      if (coreName && !isGenericDisplayName(coreName)) {
        return coreName;
      }
      if (!isGenericDisplayName(rawName)) {
        return BUILTIN_GENERIC_RE.test(rawName) ? friendlyBuiltinName(scale) : rawName;
      }
      return `Display ${index + 1}`;
    }

    if (!isGenericDisplayName(rawName)) {
      return rawName;
    }
    return primary ? `Display ${index + 1} (Primary)` : `Display ${index + 1}`;
  });

  // Disambiguate twin displays that share the exact same model string (e.g. dual identical monitors).
  const counts = new Map();
  for (const name of rawResolved) counts.set(name, (counts.get(name) || 0) + 1);
  const seen = new Map();
  return rawResolved.map((name) => {
    if ((counts.get(name) || 0) <= 1) return name;
    const n = (seen.get(name) || 0) + 1;
    seen.set(name, n);
    return `${name} (${n})`;
  });
}

// Reset caches (for tests).
export function _resetDisplayNameCache() {
  profilerCache = null;
  profilerCacheAt = 0;
  profilerRefreshInFlight = false;
}
