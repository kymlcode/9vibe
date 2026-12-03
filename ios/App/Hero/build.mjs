// Builds the login hero into ONE self-contained HTML file that the iOS app bundles (no network at run time).
//
//   node ios/App/Hero/build.mjs                      -> ios/App/Sources/Resources/LoginHero.html
//   node ios/App/Hero/build.mjs --preview out.html   -> also a phone-sized preview page for a desktop browser
//
// Needs the repo's node_modules (esbuild). three.js is vendored in vendor/three (0.180.0, MIT).
import { build } from "esbuild";
import { readFile, writeFile } from "node:fs/promises";
import path from "node:path";
import { fileURLToPath } from "node:url";

const here = path.dirname(fileURLToPath(import.meta.url));
const output = path.resolve(here, "../Sources/Resources/LoginHero.html");
const previewIndex = process.argv.indexOf("--preview");
const previewOut = previewIndex > 0 ? path.resolve(process.argv[previewIndex + 1]) : null;

const result = await build({
  entryPoints: [path.join(here, "src/main.js")],
  bundle: true,
  format: "iife",
  minify: true,
  write: false,
  target: ["safari16"],
  legalComments: "eof",
  loader: { ".svg": "text" },
  alias: { three: path.join(here, "vendor/three/three.module.min.js") },
  logLevel: "warning",
});

// An inline script ends at the first "</script", wherever it appears.
const script = result.outputFiles[0].text.replace(/<\/script/gi, "<\\/script");
const template = await readFile(path.join(here, "src/index.html"), "utf8");
const html = template.replace("/*__HERO_SCRIPT__*/", () => script);
await writeFile(output, html);
console.log(`wrote ${path.relative(process.cwd(), output)} (${(html.length / 1024).toFixed(0)} KB)`);

if (previewOut) {
  const preview = await readFile(path.join(here, "src/preview.html"), "utf8");
  const json = JSON.stringify(html).replace(/<\//g, "<\\/");
  await writeFile(previewOut, preview.replace('/*__HERO_JSON__*/""', () => json));
  console.log(`wrote ${previewOut}`);
}
