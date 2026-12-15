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

## 4. Android app: third-party libraries (2026-12-14)

What the APK bundles (`./gradlew :app:dependencies --configuration releaseRuntimeClasspath`) and under which licence. Licences were read from each artifact's POM in the Gradle cache unless noted.

| Library | Version | Licence | Note |
|---|---|---|---|
| `org.connectbot:termlib` (terminal view) | 0.3.15 | Apache-2.0 | Ships native `libjni_cb_term.so` built from libvterm (MIT, per the termlib project; not read from a file in the AAR). |
| `com.journeyapps:zxing-android-embedded` (QR scanner) | 4.3.0 | Apache-2.0 | |
| `com.google.zxing:core` | 3.4.1 | Apache-2.0 | No licence in its own POM (inherited from the parent); from the ZXing project. |
| `io.socket:socket.io-client`, `engine.io-client` | 2.1.1, 2.1.0 | MIT | |
| `com.squareup.okhttp3:okhttp`, `com.squareup.okio:okio` | 4.12.0, 3.6.0 | Apache-2.0 | |
| `org.bouncycastle:bcprov-jdk18on` | 1.79 | Bouncy Castle Licence (MIT-style) | |
| `io.getstream:stream-webrtc-android` (WebRTC for the direct connection) | 1.3.10 | Apache-2.0 (the wrapper, by its POM) | Ships Google's libwebrtc as `libjingle_peerconnection_so.so` in four ABIs. libwebrtc is BSD-3-Clause with the WebRTC patent grant, and bundles abseil (Apache-2.0), BoringSSL, libsrtp, usrsctp, libyuv, opus and others under permissive licences; none of this was read from a file (the AAR holds no licence text), it is what the WebRTC project states. |
| `androidx.compose.material:material-icons-extended` (icons of the hub and canvas) | 1.7.8 | Apache-2.0 | Read from its POM in the Gradle cache. Large (thousands of vector classes); release shrinking keeps only the icons used. |
| `androidx.browser:browser` (Custom Tabs for the Google and GitHub sign-in page, A11) | 1.9.0 | Apache-2.0 | Read from its POM in the Gradle cache. |
| `androidx.appcompat:appcompat` (per-app language, A12) | 1.8.0 | Apache-2.0 | AndroidX; pulls in `androidx.customview:customview` 1.0.0 (Apache-2.0). Read from the POMs in the Gradle cache. |
| `androidx.window:window` (foldable posture and hinge, A12) | 1.5.0 | Apache-2.0 | Read from its POM in the Gradle cache. |
| `org.slf4j:slf4j-api` | (via termlib) | MIT | No licence in the POM read; from the SLF4J project. |
| `org.jspecify:jspecify` | 1.0.0 | Apache-2.0 | |
| `com.google.android.material:material`, AndroidX, Jetpack Compose, Kotlin stdlib, kotlinx.coroutines | | Apache-2.0 | |
| `com.google.errorprone:error_prone_annotations`, `com.google.guava:listenablefuture` | 2.15.0, 1.0 | Apache-2.0 | pulled in by AndroidX |
| LLVM libc++ (inside termlib's native library) | | Apache-2.0 with LLVM exception | statically linked by the NDK |
| Inter typeface (`res/font/inter_variable.ttf`, the UI font of the Android app, 2026-12-15) | 4.1 | SIL Open Font License 1.1 | From the project's release zip (github.com/rsms/inter, `InterVariable.ttf`, unmodified, with its LICENSE.txt). The OFL allows bundling and use in an app; the font may not be sold on its own and the copyright line and licence travel with it (both are in `NOTICE.txt`). It stands in for Apple's SF Pro, which is Apple-licensed and is not bundled. |

Rejected: the Termux terminal libraries (`terminal-emulator`, `terminal-view`). The Termux app is GPLv3 and the libraries carry no licence file of their own (its LICENSE.md only says parts come from Apache-2.0 code by jackpal), which is too unclear for a closed-source app.

Obligations: Apache-2.0 and MIT require the licence texts (and any NOTICE files) to go with the binary. None of these libraries ships its licence as a Java resource, so the app carries them itself: `android/app/src/main/assets/licenses/NOTICE.txt` (library list, then the Apache-2.0, MIT, Bouncy Castle and BSD-3-Clause texts including the WebRTC patent grant), shown in the app under Settings, About, Legal, "Open-source licenses" (A13). The iPhone app has no such screen (the iOS apps are a separate question, below). The NOTICE asset also holds the one NOTICE file the libraries ship (OkHttp's, for the Public Suffix List) and slf4j's licence with its copyright line; the other artifacts were searched and ship none (`android-app.md`, A13). Update the NOTICE asset together with this table whenever a library is added or changes licence. The generic MIT text in it names "the authors of each library" because the copyright lines were not read from every artifact; have counsel confirm that is enough, or fill them in.

## 5. Open items
- [ ] Trademark search and App Store name check.
- [ ] Domain decision, then bundle id and npm scope.
- [x] Modified-file notice (4b): `MODIFICATIONS.md` manifest generated against the baseline (279 files). [ ] Counsel to confirm a manifest suffices (JSON files cannot hold comments); [ ] add a CI step that regenerates it and fails on drift.
- [ ] Claim the npm name `9vibe` (reserve package prepared; needs the owner's npm login).
- [x] Tauri updater signing key generated (own key; see `docs/release-signing.md`). [ ] Owner to back up the private key and password.
- [x] Domain `9vibe.cc` registered by the owner (2026-11-13). [ ] Trademark search and App Store name check still not done; Apple Developer Program paid.
- [ ] Privacy policy and data map (what the relay sees: key HEAD, session rows, signaling metadata; never the TAIL or terminal data).
- [ ] Mainland China: ICP filing requirement before a China-storefront launch; review data and encryption rules with counsel.
- [ ] App Store review notes for remote-control and terminal apps.
- [x] Android: licence notices in the app (section 4), done in A13. [ ] iPhone app: no open-source notices screen exists (it bundles SwiftTerm, WebRTC, socket.io-client-swift, ...); needed before the App Store release too.
