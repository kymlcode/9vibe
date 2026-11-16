# TestFlight (internal testing)

## State (2026-11-16)
- **Uploaded.** `shared/tools/testflight-upload.sh` archived the app and uploaded it to App Store Connect with the user's API key; xcodebuild reported `Uploaded VibeApp`, `Upload succeeded`, `EXPORT SUCCEEDED` (version 0.1.0, build number managed by Xcode, internal testing only). Apple then processes the build: until it shows up under TestFlight and its status is no longer "Processing", it cannot be installed. **Whether Apple accepted it after processing is NOT known**: a refusal arrives by email or in App Store Connect, not in the upload log.
- **How it got through signing:** the first attempt (signed archive) failed with "Your team has no devices from which to generate a provisioning profile": automatic signing wants a DEVELOPMENT profile first, and the team has no registered device. The script now archives UNSIGNED (`CODE_SIGNING_ALLOWED=NO`) and signs for distribution in the export step through the API key (cloud signing, `-allowProvisioningUpdates`), which needs no device.
- **Built and checked earlier:** a Release build for a real device (arm64, iOS 17+) compiles; the app contains the icon (a PLACEHOLDER, `ios/App/Sources/Resources/Assets.xcassets`), the privacy manifest, the camera and local-network strings, bundle id `cc.9vibe.ios`.
- **The key file** lives outside the repo (the user's Documents folder, mode 644: should be 600). Its path, Key ID and Issuer ID were given in the chat and are not written anywhere in the repo.

## Privacy manifest (`ios/App/Sources/Resources/PrivacyInfo.xcprivacy`)
No tracking, no collected data. One required-reason API declared: file timestamps, reason `C617.1` (files inside the app's own container). Why: SwiftTerm (a dependency) calls `stat`/`fstat` when a terminal escape sequence asks it to load an image from a file (Kitty graphics); the library only accepts regular files, refuses special paths, and deletes only temp files whose path contains `tty-graphics-protocol`, and an iOS app can only see its own container. Our own code uses none of the listed APIs. **This reason is my judgement, not Apple's answer:** if the upload is refused or Apple emails about it (ITMS-91053), change it. Starscream ships its own manifest; SwiftTerm and socket.io-client-swift do not.

## Next steps (you)
1. App Store Connect, the app, **TestFlight**: wait until the build is processed. Answer the **export compliance** question for the build: it is yours to answer (TLS, plus X25519 sealing of the key; `ITSAppUsesNonExemptEncryption` is deliberately not set, `docs/release-signing.md`).
2. Add yourself as an **internal tester**: App Store Connect, Users and Access, your user needs a role that can use TestFlight; TestFlight, Internal Testing, create a group, add yourself, enable builds. Internal testing needs no Apple review.
3. On the phone install **TestFlight** from the App Store, sign in with the same Apple ID, open 9Vibe, Install.
4. To upload a newer build later: `ASC_KEY_PATH=... ASC_KEY_ID=... ASC_ISSUER_ID=... shared/tools/testflight-upload.sh` (the script refuses a key file inside the repo; `*.p8` is git-ignored).

## Things that can still go wrong (unverified)
- Cloud signing created (or reused) the distribution certificate and an App Store profile in the team's account; they can be seen in the developer portal. Not inspected here.
- The app record in App Store Connect was created with a lowercase name `9vibe` (memory note from 2026-11-13); change it to `9Vibe` under App Information. It does not block TestFlight.
- A second upload needs a higher build number; `manageAppVersionAndBuildNumber` lets Xcode handle that, but only one upload has been done.
- The app has only ever run in the simulator. First launch on a real phone may show problems no test could (camera permission, local-network prompt, Keychain on device).
