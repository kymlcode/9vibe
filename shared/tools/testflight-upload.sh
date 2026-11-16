#!/bin/sh
# Archive the app and upload it to TestFlight (internal testing only), signing with an App Store Connect API key.
# usage:  ASC_KEY_PATH=/path/AuthKey_XXXX.p8 ASC_KEY_ID=XXXX ASC_ISSUER_ID=<uuid> shared/tools/testflight-upload.sh
# The key file must live OUTSIDE this repo. Nothing here prints the key. Not run yet: see docs/testflight.md.
set -eu
: "${ASC_KEY_PATH:?path to the AuthKey_*.p8 file}" "${ASC_KEY_ID:?key id}" "${ASC_ISSUER_ID:?issuer id}"
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
KEY_DIR="$(cd "$(dirname "$ASC_KEY_PATH")" && pwd)"
case "$KEY_DIR/" in "$ROOT"/*) echo "refusing: the API key file is inside the repository ($KEY_DIR)" >&2; exit 2;; esac
[ -r "$ASC_KEY_PATH" ] || { echo "cannot read $ASC_KEY_PATH" >&2; exit 2; }
OUT="$(mktemp -d /tmp/9vibe-testflight.XXXXXX)"
AUTH="-allowProvisioningUpdates -authenticationKeyPath $ASC_KEY_PATH -authenticationKeyID $ASC_KEY_ID -authenticationKeyIssuerID $ASC_ISSUER_ID"
echo "archiving (unsigned) into $OUT ..."
# Archived UNSIGNED on purpose: automatic signing would first want a development profile, which needs a registered device, and
# TestFlight does not. The distribution signing happens in the export step below, through the API key.
xcodebuild archive -project "$ROOT/ios/App/9Vibe.xcodeproj" -scheme VibeApp -configuration Release \
  -destination 'generic/platform=iOS' -archivePath "$OUT/9Vibe.xcarchive" -skipPackagePluginValidation CODE_SIGNING_ALLOWED=NO
echo "uploading ..."
# shellcheck disable=SC2086
xcodebuild -exportArchive -archivePath "$OUT/9Vibe.xcarchive" -exportPath "$OUT/export" \
  -exportOptionsPlist "$ROOT/ios/App/ExportOptions-TestFlight.plist" $AUTH
# The build number is managed by Xcode on upload; the workspace pins must not move.
git -C "$ROOT" checkout -q -- ios/VibeTransport/Package.resolved 2>/dev/null || true
echo "done: the build appears under TestFlight in App Store Connect after Apple finishes processing it."
