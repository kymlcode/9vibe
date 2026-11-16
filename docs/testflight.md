# TestFlight (internal testing)

## State (2026-11-16)
- **Built and checked:** a Release build for a real device (arm64, iOS 17+) compiles; the built app contains the app icon (a PLACEHOLDER, `ios/App/Sources/Resources/Assets.xcassets`), the privacy manifest, the camera and local-network usage strings, bundle id `cc.9vibe.ios`, version 0.1.0 (1). The 72 unit tests still pass in the simulator (1 skipped, device only).
- **Not done: signing and upload.** This Mac has no Apple account in Xcode and no signing identity (`security find-identity` found 0). A signed archive was tried and failed with "No Accounts" and "No profiles for cc.9vibe.ios". Nothing below the line "Steps" has been run.

## Privacy manifest (`ios/App/Sources/Resources/PrivacyInfo.xcprivacy`)
No tracking, no collected data. One required-reason API declared: file timestamps, reason `C617.1` (files inside the app's own container). Why: SwiftTerm (a dependency) calls `stat`/`fstat` when a terminal escape sequence asks it to load an image from a file (Kitty graphics); the library only accepts regular files, refuses special paths, and deletes only temp files whose path contains `tty-graphics-protocol`, and an iOS app can only see its own container. Our own code uses none of the listed APIs. **This reason is my judgement, not Apple's answer:** if the upload is refused or Apple emails about it (ITMS-91053), change it. Starscream ships its own manifest; SwiftTerm and socket.io-client-swift do not.

## Steps (you, once)
1. In App Store Connect: **Users and Access, Integrations, App Store Connect API, Team Keys**, generate a key with the role **App Manager** (or Admin). Download the `.p8` ONCE (Apple shows it only once) and keep it outside the repo (for example `~/.9vibe-secrets/`). Write down the **Key ID** and the **Issuer ID** (a UUID shown above the key list). Tell me the three paths and ids; do not paste the key's contents anywhere.
2. Run (or ask me to run):
   ```sh
   ASC_KEY_PATH=~/.9vibe-secrets/AuthKey_XXXX.p8 ASC_KEY_ID=XXXX ASC_ISSUER_ID=<uuid> shared/tools/testflight-upload.sh
   ```
   It archives for iOS, lets Xcode create the distribution certificate and profile through the API key (`-allowProvisioningUpdates`), and uploads with `ios/App/ExportOptions-TestFlight.plist` (method `app-store-connect`, destination `upload`, internal testing only; Xcode manages the build number). The script refuses a key file inside the repo, and `*.p8` is git-ignored.
3. In App Store Connect, open the app, **TestFlight**. After Apple finishes processing (minutes to an hour) the build appears. Answer the **export compliance** question for the build: it is yours to answer (the app uses TLS and seals the key with X25519; `ITSAppUsesNonExemptEncryption` is deliberately not set in `Info.plist`, `docs/release-signing.md`).
4. Add yourself as an **internal tester** (Users and Access, with the TestFlight role, same Apple ID) in an internal group, install **TestFlight** from the App Store on the phone, open the invitation, install 9Vibe. Internal testing needs no Apple review.

## Things that can still go wrong (unverified)
- The API key role may not be allowed to create a distribution certificate: use Admin, or sign in to Xcode with the Apple ID instead (Xcode, Settings, Accounts) and run the same script without the three variables (the script requires them; edit it).
- The app record in App Store Connect was created with a lowercase name `9vibe` (memory note from 2026-11-13); change it to `9Vibe` under App Information. It does not block TestFlight.
- A new upload needs a higher build number; `manageAppVersionAndBuildNumber` lets Xcode handle that, but this was not exercised.
- The app has only ever run in the simulator. First launch on a real phone may show problems no test could (camera permission, local-network prompt, Keychain on device).
