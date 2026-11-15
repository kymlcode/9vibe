// Fixed-window counter per client address for requests that succeed without proof (the routes only count failures).
import { WRITE_LIMIT, WRITE_LIMIT_MAX_ADDRESSES } from "./constants.js";

export function createWriteLimiter({ limit, windowMs } = WRITE_LIMIT, now = Date.now) {
  const windows = new Map();
  return {
    // True when this request is within the limit (and is counted).
    allow(address) {
      const t = now();
      let w = windows.get(address);
      if (!w || w.resetAt <= t) {
        if (windows.size >= WRITE_LIMIT_MAX_ADDRESSES) {
          for (const [k, v] of windows) if (v.resetAt <= t) windows.delete(k);
          if (windows.size >= WRITE_LIMIT_MAX_ADDRESSES) windows.delete(windows.keys().next().value);
        }
        w = { count: 0, resetAt: t + windowMs };
        windows.set(address, w);
      }
      w.count++;
      return w.count <= limit;
    },
    size: () => windows.size,
  };
}
