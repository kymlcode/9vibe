// Module-resolution hooks for remoteSocketCleanup.test.mjs: the REAL remoteSocket.js runs, but the four things that would
// touch the real machine are replaced by stubs: robotjs (it would move the real mouse), node-screenshots (it would enumerate
// and capture the real displays), the clipboard reader (it would read the real clipboard) and the display waker (it would
// spawn caffeinate). The stub robot records into globalThis.__robotLog.
const dataUrl = (source) => `data:text/javascript,${encodeURIComponent(source)}`;

const STUBS = {
  robot: dataUrl(`export default globalThis.__robot;`),
  screenshots: dataUrl(`
    const mon = { id: () => 1, name: () => "stub", width: () => 1000, height: () => 500, x: () => 0, y: () => 0,
                  scaleFactor: () => 1, isPrimary: () => true };
    export const Monitor = { all: () => [mon] };
    export default { Monitor };`),
  clipboard: dataUrl(`export async function readClipboardText() { return null; } export async function setClipboardText() {}`),
  waker: dataUrl(`export function wakeDisplay() {}`),
};

export async function resolve(specifier, context, nextResolve) {
  const parent = context.parentURL || "";
  if (specifier === "@hurdlegroup/robotjs") return { url: STUBS.robot, shortCircuit: true };
  if (specifier === "node-screenshots") return { url: STUBS.screenshots, shortCircuit: true };
  if (parent.endsWith("/features/remote/remoteSocket.js")) {
    if (specifier === "./utils/clipboard.js") return { url: STUBS.clipboard, shortCircuit: true };
    if (specifier === "../../lib/displayWaker.js") return { url: STUBS.waker, shortCircuit: true };
  }
  return nextResolve(specifier, context);
}
