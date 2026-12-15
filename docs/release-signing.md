# Release signing (desktop updater, Apple, Android)

## The updater key pair (created 2026-11-13)
- Algorithm: minisign via `tauri signer generate`, Tauri CLI 2.12.4.
- **Private key**: `~/.9vibe-secrets/updater.key` (dir mode 700, file mode 600). Outside every repo. Never commit, never paste into chat, never put it in CI logs.
- **Password**: macOS Keychain, service `9vibe-tauri-updater-key-password`, account = your login user. Not stored in any file.
- **Public key**: `~/.9vibe-secrets/updater.key.pub`, already written into `desktop/src-tauri/tauri.conf.json` (`plugins.updater.pubkey`, key id `1AE27F89066266F4`). The upstream public key is gone from the tree.
- The old upstream key can no longer validate anything we ship, and ours cannot validate anything of theirs.

## You must back this up
The public key is compiled into every app we ship. **If the private key or its password is lost, installed apps can never be updated again**: users would have to reinstall by hand. Back up both now, in two places:
1. `~/.9vibe-secrets/updater.key` (an encrypted file: it is useless without the password, so a cloud password manager's file attachment or an encrypted disk image is fine).
2. The password: Keychain Access, item "9Vibe Tauri updater key password", copy into your password manager.
Rotating the key later is possible only by shipping one more update signed with the OLD key that contains the NEW public key. Keep the old key until that update is out.

## Signing a build
Build scripts (`desktop/scripts/build-*.sh`) read `desktop/.sign.key` if present, else the env vars below. Prefer the env vars so the key never sits in the repo directory:

```sh
export TAURI_SIGNING_PRIVATE_KEY_PATH="$HOME/.9vibe-secrets/updater.key"
export TAURI_SIGNING_PRIVATE_KEY_PASSWORD="$(security find-generic-password -a "$USER" -s 9vibe-tauri-updater-key-password -w)"
```
(macOS may show a Keychain prompt the first time.) A build without these produces unsigned updater artifacts and `update-latest-json.mjs` skips them.

## Apple signing and notarization (separate from the updater key)
Fill `desktop/.sign.env` (gitignored; template `desktop/.sign.env.example`): Developer ID Application identity, Apple ID, an **app-specific password** (not the Apple ID password), Team ID. Requires the paid Apple Developer Program membership and a "Developer ID Application" certificate created in the developer portal.
The bundle identifiers were decided on 2026-11-13: iOS `cc.9vibe.ios`, Tauri desktop `cc.9vibe.desktop` (`desktop/src-tauri/tauri.conf.json`); the native Mac app uses `cc.9vibe.mac`. Do not change them once an App ID exists.

## Apple identifiers (recorded 2026-11-13)
- Team ID: `AQ63PRVMQC` (paid Apple Developer Program; not a secret, it appears in every signature).
- iOS App ID created in the developer portal: **`cc.9vibe.ios`**, explicit, description "remote work app". Platforms ticked: iOS, iPadOS, macOS, tvOS, watchOS, visionOS (an App ID is only an identifier; we only ship iOS/iPadOS from it).
- Desktop uses `cc.9vibe.desktop` with Developer ID signing outside the Mac App Store: no App ID is required for that.
- **An App ID is not an App Store Connect app record.** The name "9Vibe" is only reserved once an app record is created in App Store Connect with this bundle id. Do that before the name can be taken by someone else.
- Capabilities (push notifications, associated domains for Universal Links on `9vibe.cc`, keychain sharing) must be enabled on the App ID when the iOS app needs them; changing them later regenerates provisioning profiles.
- Apple ID login email and app-specific password are NOT stored in this repo.

### App Store Connect record (created 2026-11-13)
- App created for iOS only, bundle id `cc.9vibe.ios`, SKU `9vibe-ios`, numeric Apple ID (App Store id) `6834424557`, primary language Simplified Chinese.
- Name was saved as `9vibe` (lowercase); intended display is `9Vibe`. Fix it in App Store Connect under App Information before the first submission.
- Subtitle (max 30 chars) is still empty; optional, set it with the first version's metadata.
- Not done yet: privacy policy URL, age rating, App Privacy answers, export-compliance answers (the app uses X25519/AES-GCM end-to-end encryption, so expect the encryption questions), screenshots, build upload.

## Android (upload key, stage A13)

The Android release build is signed with an **upload key** that the owner creates once. The repo holds no key and no password: `android/app/build.gradle.kts` reads four settings, from the environment or from `~/.gradle/gradle.properties` (the user-level Gradle file, outside every repo), and builds the release **unsigned** (with a message at the start of the build) when they are absent. Nothing else is read: `-P` options and `android/gradle.properties` (a file in the repo) are ignored for signing, and the build stops with an error if a `VIBE_ANDROID_*` signing entry is found in that repo file.

| Setting | Meaning |
|---|---|
| `VIBE_ANDROID_KEYSTORE` | absolute path of the keystore file |
| `VIBE_ANDROID_KEYSTORE_PASSWORD` | the keystore password |
| `VIBE_ANDROID_KEY_ALIAS` | the key alias inside it (`9vibe-upload` below) |
| `VIBE_ANDROID_KEY_PASSWORD` | the key password; optional, the keystore password is used when it is missing |

### Create the upload keystore (owner, once)
```sh
mkdir -p ~/.9vibe-secrets && chmod 700 ~/.9vibe-secrets
keytool -genkeypair -v -keystore ~/.9vibe-secrets/android-upload.jks -alias 9vibe-upload \
  -keyalg RSA -keysize 4096 -validity 9125 -storetype PKCS12
# asks for a password (use a long one), then name and organisation (any honest values; they are shown in the certificate)
chmod 600 ~/.9vibe-secrets/android-upload.jks
keytool -list -v -keystore ~/.9vibe-secrets/android-upload.jks -alias 9vibe-upload   # note the SHA-256 fingerprint
```
`-validity 9125` is 25 years; Play requires the certificate to be valid past 2033. Then add to `~/.gradle/gradle.properties`:
```properties
VIBE_ANDROID_KEYSTORE=/Users/<you>/.9vibe-secrets/android-upload.jks
VIBE_ANDROID_KEYSTORE_PASSWORD=<the password>
VIBE_ANDROID_KEY_ALIAS=9vibe-upload
```
(or `export` the same names in the shell that runs Gradle; macOS Keychain also works: `export VIBE_ANDROID_KEYSTORE_PASSWORD="$(security find-generic-password -a "$USER" -s 9vibe-android-upload-password -w)"`). Keep the password in the macOS Keychain or a password manager too.

### Where to keep it, and what losing it means
- The keystore sits in `~/.9vibe-secrets/` next to the Tauri updater key: outside every repo, mode 600, never committed (`android/.gitignore` also ignores `*.jks`, `*.keystore`), never pasted into chat or CI logs.
- Back it up in two places, with its password (same advice as the updater key above).
- With **Play App Signing** (recommended; enrol on the first upload), Google holds the key that signs what users install and the keystore above is only the *upload* key: if it is lost, Play support can reset it. Without Play App Signing (APK handed out directly), this key IS the app's identity: if it is lost, no installed copy can ever be updated, people must uninstall and reinstall.
- An APK signed with this key cannot be installed over a debug build (different signature): uninstall the debug app first (its paired computers are on that install only).

### Build
```sh
cd android
./gradlew :app:assembleRelease    # app/build/outputs/apk/release/app-release.apk (signed) or app-release-unsigned.apk (no key)
./gradlew :app:bundleRelease      # app/build/outputs/bundle/release/app-release.aab  (what Play takes)
```
Keep `app/build/outputs/mapping/release/mapping.txt` of every build you upload (Play Console: upload it with the bundle for readable crash traces).

### Testing a release build before the keystore exists
`VIBE_ANDROID_SIGN_WITH_DEBUG_KEY=1 ./gradlew :app:assembleRelease` signs the release APK with the machine's `~/.android/debug.keystore`. The result is `app-release-debugsigned.apk` with version name `0.1.59-debugsigned` (shown in About). It installs over a debug build (same key), runs the shrunk code, and is **only** for the owner's own phone or an emulator: Play rejects it, and it must never be given to anyone else. `bundleRelease` (the AAB) refuses to run in this mode. Set it in the environment or the user file; the upload key wins if both exist.

### Not done yet (Android)
- No Play Console developer account or app record has been made by us (the owner's decision: Play, direct APK, or both). Application id `cc.ninevibe.android` cannot change after the first upload.
- Play needs a privacy policy URL, the Data safety form, content rating and screenshots, like the App Store.

## CI
When CI exists: store the key as an encrypted secret (`TAURI_SIGNING_PRIVATE_KEY`, `TAURI_SIGNING_PRIVATE_KEY_PASSWORD`), never in the repo, and restrict who can trigger release workflows.
