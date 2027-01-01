#!/usr/bin/env bash
# Builds the app with our extensions: upstream's unmodified build_app.sh, then the Matter runtime and our metadata.
#
#   scripts/extensions/build.sh [release|debug]           -> build/extensions/MijiaLAN.app
#   scripts/extensions/build.sh [release|debug] --trial   -> build/extensions/MijiaLAN Trial.app
#
# The trial app has its own identifier and runs with MIJIALAN_EPHEMERAL=1: secrets and Matter storage are temporary,
# so it never touches the installed app's Keychain item, settings or pairings.
#
# Signs with this Mac's Apple Development certificate when there is one: macOS ties Keychain access to its team, so
# updates do not ask again. A self-signed certificate does not help. That signature carries the owner's Apple ID;
# build anything you give to others with MIJIALAN_SIGN_IDENTITY=- (ad hoc).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
CONFIG=release; TRIAL=0
for ARG in "$@"; do
    case "$ARG" in
        release|debug) CONFIG="$ARG" ;;
        --trial) TRIAL=1 ;;
        *) echo "Unknown argument: $ARG" >&2; exit 1 ;;
    esac
done
SIGN_IDENTITY="${MIJIALAN_SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk '/"Apple Development: / && !found++ { print $2 }')}"
if [[ -z "$SIGN_IDENTITY" ]]; then
    SIGN_IDENTITY=-
    echo "No valid Apple Development certificate: signing ad hoc, so macOS will ask for Keychain access after this update." >&2
fi
NAME=MijiaLAN; [[ "$TRIAL" == 1 ]] && NAME="MijiaLAN Trial"
APP="$ROOT/build/extensions/$NAME.app"
PLIST="$APP/Contents/Info.plist"
set_string() { /usr/bin/plutil -replace "$1" -string "$2" "$PLIST"; }

cd "$ROOT"
mkdir -p "$ROOT/build/extensions"
# Public packages need no credentials; without this SwiftPM asks for the Keychain's GitHub password.
swift package --disable-keychain resolve --force-resolved-versions
MIJIALAN_MINIMUM_MACOS=15.0 MIJIALAN_APP_OUTPUT="$APP" MIJIALAN_SIGN_IDENTITY="$SIGN_IDENTITY" "$ROOT/scripts/build_app.sh" "$CONFIG"

bash "$ROOT/scripts/extensions/package_matter.sh" "$APP"
mkdir -p "$APP/Contents/Resources/Licenses/MijiaExtensions"
cp "$ROOT/docs/extensions/THIRD_PARTY_NOTICES.md" "$APP/Contents/Resources/Licenses/MijiaExtensions/"

set_string MijiaLANExtensionsRevision "$(git describe --always --dirty --exclude '*')"
for SERVICE in _matter._tcp _matterc._udp _matterd._udp; do
    /usr/bin/plutil -insert NSBonjourServices -string "$SERVICE" -append "$PLIST"
done
# Upstream's feed would replace this app with one that has no extensions.
for KEY in SUFeedURL SUPublicEDKey; do /usr/bin/plutil -remove "$KEY" "$PLIST"; done
for KEY in SUEnableAutomaticChecks SUAllowsAutomaticUpdates; do /usr/bin/plutil -replace "$KEY" -bool NO "$PLIST"; done
# Reports from a modified app do not belong on upstream's server. Saving a report to a file still works.
set_string MijiaLANDiagnosticsEndpoint "https://diagnostics.invalid/"
if [[ "$TRIAL" == 1 ]]; then
    set_string CFBundleIdentifier com.mijialan.MijiaLAN.trial
    set_string CFBundleName "$NAME"
    set_string CFBundleDisplayName "$NAME"
    /usr/bin/plutil -insert LSEnvironment -json '{"MIJIALAN_EPHEMERAL":"1"}' "$PLIST"
    rm -rf "$APP/Contents/Library/LoginItems"
fi
/usr/bin/plutil -lint "$PLIST"

for NODE in "$APP"/Contents/Resources/MatterRuntime/*/bin/node; do
    if [[ "$SIGN_IDENTITY" == - ]]; then
        codesign --force --sign - --timestamp=none "$NODE"
    else
        codesign --force --sign "$SIGN_IDENTITY" --options runtime --entitlements "$ROOT/scripts/extensions/Node.entitlements" --timestamp "$NODE"
    fi
done
bash "$ROOT/scripts/sign_app.sh" "$APP" "$SIGN_IDENTITY"
echo "$APP"
