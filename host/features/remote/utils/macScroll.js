// Native macOS CoreGraphics continuous trackpad scroll events (pixel-unit + scrollPhase + momentumPhase).
// robotjs's scrollMouse omits kCGScrollWheelEventIsContinuous, ScrollPhase, and MomentumPhase, causing
// macOS apps (Safari, Xcode, VS Code, Finder) to treat scrolls as coarse discrete mouse wheels with no
// smooth sub-pixel tracking or rubber-band/momentum physics.
import { createRequire } from "node:module";

const require = createRequire(import.meta.url);

// CoreGraphics CGScrollEventUnit & CGEventField constants (from CoreGraphics/CGEventTypes.h).
const kCGHIDEventTap = 0;
const kCGScrollEventUnitPixel = 0;
const kCGScrollWheelEventIsContinuous = 88;
const kCGScrollWheelEventFixedPtDeltaAxis1 = 93;
const kCGScrollWheelEventFixedPtDeltaAxis2 = 94;
const kCGScrollWheelEventPointDeltaAxis1 = 96;
const kCGScrollWheelEventPointDeltaAxis2 = 97;
const kCGScrollWheelEventScrollPhase = 99;
const kCGScrollWheelEventMomentumPhase = 123;

export const SCROLL_PHASE_MAP = Object.freeze({
  none: 0,
  began: 1,
  changed: 2,
  ended: 4,
  cancelled: 8,
  mayBegin: 128,
});

export const MOMENTUM_PHASE_MAP = Object.freeze({
  none: 0,
  begin: 1,
  continue: 2,
  end: 3,
});

let cgBinding = null;
let cgBindingTried = false;

function loadCoreGraphics() {
  if (cgBindingTried) return cgBinding;
  cgBindingTried = true;
  if (process.platform !== "darwin") return null;
  try {
    const koffi = require("koffi");
    const cg = koffi.load("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics");
    const cf = koffi.load("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation");
    cgBinding = {
      createScrollEvent: cg.func(
        "void *CGEventCreateScrollWheelEvent(void *source, uint32_t units, uint32_t wheelCount, int32_t wheel1, int32_t wheel2)"
      ),
      setIntField: cg.func("void CGEventSetIntegerValueField(void *event, uint32_t field, int64_t value)"),
      setDoubleField: cg.func("void CGEventSetDoubleValueField(void *event, uint32_t field, double value)"),
      post: cg.func("void CGEventPost(uint32_t tap, void *event)"),
      release: cf.func("void CFRelease(void *cf)"),
    };
  } catch {
    cgBinding = null;
  }
  return cgBinding;
}

/**
 * Posts a native macOS continuous trackpad scroll event with phase & momentum metadata.
 * Returns true if posted via CoreGraphics, false if unavailable (caller should fall back to robot.scrollMouse).
 */
export function postMacTrackpadScroll({ deltaX = 0, deltaY = 0, phase = "none", momentumPhase = "none" } = {}) {
  const cg = loadCoreGraphics();
  if (!cg) return false;
  const px = Math.round(Number(deltaX) || 0);
  const py = Math.round(Number(deltaY) || 0);
  const scrollPhase = SCROLL_PHASE_MAP[phase] ?? 0;
  const momPhase = MOMENTUM_PHASE_MAP[momentumPhase] ?? 0;

  let event = null;
  try {
    event = cg.createScrollEvent(null, kCGScrollEventUnitPixel, 2, py, px);
    if (!event) return false;
    cg.setIntField(event, kCGScrollWheelEventIsContinuous, 1);
    cg.setIntField(event, kCGScrollWheelEventPointDeltaAxis1, py);
    cg.setIntField(event, kCGScrollWheelEventPointDeltaAxis2, px);
    cg.setDoubleField(event, kCGScrollWheelEventFixedPtDeltaAxis1, Number(deltaY) || 0);
    cg.setDoubleField(event, kCGScrollWheelEventFixedPtDeltaAxis2, Number(deltaX) || 0);
    cg.setIntField(event, kCGScrollWheelEventScrollPhase, scrollPhase);
    cg.setIntField(event, kCGScrollWheelEventMomentumPhase, momPhase);
    cg.post(kCGHIDEventTap, event);
    return true;
  } catch {
    return false;
  } finally {
    if (event) {
      try { cg.release(event); } catch {}
    }
  }
}
