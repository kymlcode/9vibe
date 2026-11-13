# Legal and compliance notes

Working document. Not legal advice; have counsel review before launch.

## 1. Upstream code (Apache-2.0)
- Baseline: `decolua/9remote` @ `29ff890d6c96b60996fd2e4a9331c00198556ed6`, kept read-only at `../upstream/9remote-baseline`.
- Imported: `host/ web/ desktop/ gitbook/ scripts/`, root `package.json`, `eslint.config.mjs`, `.gitignore`, `LICENSE`.
- **Not imported, on purpose**:
  - `web/.env.production` (holds the upstream owner's Google Analytics ID; copying it would send our users' analytics to their account). Analytics is off by default: `web/shared/constants/analytics.js` reads `NEXT_PUBLIC_GA_ID` and falls back to empty.
  - `app.json`, `eas.json`, `.easignore` (Expo config for their mobile app, which is closed-source and which we are not copying).
  - `README.md`, `CLAUDE.md`, `.cursor/` (upstream docs and dev rules carrying their branding; we write our own).
- Obligations when redistributing (Apache-2.0 section 4):
  1. Ship `LICENSE` with every distribution. Done at the repo root.
  2. Keep upstream copyright/attribution notices in the source we retain.
  3. **Every modified file must carry a prominent notice that it was changed** (4b). TODO: add via script after the de-branding pass; CI to enforce.
  4. `NOTICE` is ours to create (upstream has none); it carries the attribution. Done.
- "9remote" name and branding are excluded from the license by the upstream README. See section 3.

## 2. Use of REA (morluto/rea, MIT)
REA is a reverse-engineering assistant. Allowed uses here:
- Observe traffic and behaviour of software **we own or are authorized to examine** (our own hosts, our own builds, our own devices) to confirm the protocol spec matches reality.
- Read bundled web output when the readable source leaves a behaviour unclear.

Out of bounds:
- Copying code, assets, UI or text from closed-source apps (including the upstream mobile apps) into this product.
- Bypassing licensing or protection of any third-party tool; any commercial analysis tool we use (IDA, Hopper, ...) must be legally obtained.
- Inspecting a store-distributed app is a last resort, only to confirm an interface the open sources do not document, only after checking its EULA and local law. Record each such use in `docs/rea-log.md`.

Rule of thumb: open parts are read directly; nothing is "reverse engineered" that we can simply read.

## 3. Name and branding
- Product name: **9Vibe** (chosen 2026-11-13).
- Risk: the upstream author's projects use a `9` prefix (`9remote`, `9router`). `9Vibe` could be read as part of that family. Mitigations:
  - State "not affiliated" in the site, App Store description and `NOTICE`.
  - No upstream logos, colors, screenshots or copy.
  - **Gate before spending money**: trademark search (China CNIPA classes 9/42, USPTO), App Store name check, domain and handle availability. Fallback name: Farpath.
- Indicative only (DNS and registry lookups, not legal searches): npm `9vibe` free; GitHub `9vibe` free; `9vibe.com` appears registered; `.app/.cc/.dev/.cn` showed no NS records.

## 4. Open items
- [ ] Trademark search and App Store name check.
- [ ] Domain decision, then bundle id and npm scope.
- [x] Modified-file notice (4b): `MODIFICATIONS.md` manifest generated against the baseline (279 files). [ ] Counsel to confirm a manifest suffices (JSON files cannot hold comments); [ ] add a CI step that regenerates it and fails on drift.
- [ ] Claim the npm name `9vibe` (reserve package prepared; needs the owner's npm login).
- [x] Tauri updater signing key generated (own key; see `docs/release-signing.md`). [ ] Owner to back up the private key and password.
- [x] Domain `9vibe.cc` registered by the owner (2026-11-13). [ ] Trademark search and App Store name check still not done; Apple Developer Program paid.
- [ ] Privacy policy and data map (what the relay sees: key HEAD, session rows, signaling metadata; never the TAIL or terminal data).
- [ ] Mainland China: ICP filing requirement before a China-storefront launch; review data and encryption rules with counsel.
- [ ] App Store review notes for remote-control and terminal apps.
