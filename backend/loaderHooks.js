// Resolve hook (module.registerHooks): "@/x" -> web/x, "@opennextjs/cloudflare" -> ./cloudflareContext.js, extensionless relative -> .js.
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const HERE = path.dirname(fileURLToPath(import.meta.url));
const WEB_ROOT = path.join(HERE, "..", "web");
const SHIM_URL = pathToFileURL(path.join(HERE, "cloudflareContext.js")).href;
const OWN_ROOT_URL = `${pathToFileURL(path.join(HERE, "..")).href}/`;
const hasExt = (s) => /\.(js|mjs|json)$/.test(s);

export function resolve(specifier, context, nextResolve) {
  if (specifier === "@opennextjs/cloudflare") return nextResolve(SHIM_URL, context);
  if (specifier.startsWith("@/")) {
    let abs = path.join(WEB_ROOT, specifier.slice(2));
    if (!hasExt(abs)) abs = fs.existsSync(`${abs}.js`) ? `${abs}.js` : path.join(abs, "index.js");
    return nextResolve(pathToFileURL(abs).href, context);
  }
  // Only for our own ESM sources: CommonJS packages (crypto-js) resolve through require() and must be left alone.
  const own = context.parentURL?.startsWith(OWN_ROOT_URL) && !context.parentURL.includes("/node_modules/");
  if (own && specifier.startsWith(".") && !hasExt(specifier)) {
    const withJs = new URL(`${specifier}.js`, context.parentURL);
    if (fs.existsSync(fileURLToPath(withJs))) return nextResolve(withJs.href, context);
  }
  return nextResolve(specifier, context);
}
