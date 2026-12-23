#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
# Keep build hosts and SDKs aligned with the supported runtime baseline.
version_at_least() {
    awk -v actual="$1" -v minimum="$2" 'BEGIN {
        split(actual, a, "."); split(minimum, m, ".");
        for (i = 1; i <= 3; i++) {
            if (a[i]+0 > m[i]+0) exit 0;
            if (a[i]+0 < m[i]+0) exit 1;
        }
        exit 0;
    }'
}
version_at_least "$(sw_vers -productVersion)" 27.2 || { echo "macOS 27.2 or later is required." >&2; exit 1; }
version_at_least "$(xcrun --sdk macosx --show-sdk-version)" 27.0 || { echo "macOS SDK 27.0 or later is required." >&2; exit 1; }
swift build -c release --product VirtualConductor
swift build -c release --product FollowingReplay
BIN="$(swift build -c release --show-bin-path)"
APP="$PWD/.build/virtual-conductor/Virtual Conductor.app"
# Start from an empty bundle so deleted helpers cannot survive an update.
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/VirtualConductor" "$APP/Contents/MacOS/VirtualConductor"
cp "$BIN/FollowingReplay" "$APP/Contents/MacOS/FollowingReplay"
for bundle in VirtualConductor_VirtualConductor ZIPFoundation_ZIPFoundation; do
    cp -R "$BIN/$bundle.bundle" "$APP/Contents/Resources/"
done
cp .build/checkouts/ZIPFoundation/LICENSE "$APP/Contents/Resources/ZIPFoundation-LICENSE.txt"
cp AppResources/VirtualConductor/Conductor.icns "$APP/Contents/Resources/"
cp AppResources/VirtualConductor/Info.plist "$APP/Contents/Info.plist"
# Use a consistent identity so local updates retain microphone permission.
# An explicit override also resolves machines with multiple developers.
identity="${VC_SIGNING_IDENTITY:-}"
if [[ -z "$identity" ]]; then
    identity="$(security find-identity -v -p codesigning | awk '/"Apple Development:/ { hash=$2; count++ } END { if (count==1) print hash }')"
fi
codesign --force --sign "${identity:--}" "$APP/Contents/MacOS/FollowingReplay"
codesign --force --sign "${identity:--}" "$APP"
codesign --verify --deep --strict "$APP"
if find "$APP" \( -name '*.py' -o -name '*Tests.bundle' \) | grep -q . ||
   strings "$APP/Contents/MacOS/VirtualConductor" | grep -F '/usr/bin/python3' >/dev/null; then
    echo "Unexpected Python dependency or test resources in release." >&2
    exit 1
fi
version="$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")"
archive="$PWD/.build/virtual-conductor/Virtual Conductor $version.zip"
ditto -c -k --keepParent --norsrc "$APP" "$archive"
printf '%s\n' "$APP" "$archive"
