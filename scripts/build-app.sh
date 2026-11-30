#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
BUILD_ROOT="/tmp/tunevpn-app-build"
APP_PATH="${1:-/tmp/TuneVPN.app}"
# TUNEVPN_EDITION=public builds the version for download: signed ad hoc, so it
# carries no personal certificate, and without the root helper, which must only
# trust a team-signed app. That build asks for the administrator password.
EDITION="${TUNEVPN_EDITION:-private}"
case "$EDITION" in
    private) SIGN_IDENTITY="${TUNEVPN_SIGN_IDENTITY:-Apple Development}" ;;
    public) SIGN_IDENTITY="-" ;;
    *) printf 'TUNEVPN_EDITION must be private or public, not "%s".\n' "$EDITION" >&2; exit 1 ;;
esac

if [[ -e "$APP_PATH" ]]; then
    printf 'Refusing to overwrite existing path: %s\n' "$APP_PATH" >&2
    exit 1
fi
if [[ "$EDITION" == private ]] && ! /usr/bin/security find-identity -v -p codesigning | grep -q "\"$SIGN_IDENTITY"; then
    printf 'No valid code-signing identity matching "%s". Set TUNEVPN_SIGN_IDENTITY.\n' "$SIGN_IDENTITY" >&2
    exit 1
fi

CHECK="$(mktemp -d)/updater-check"
swiftc -parse-as-library "$REPO_ROOT/Sources/TuneVPN/Updater.swift" "$SCRIPT_DIR/UpdaterCheck.swift" -o "$CHECK" && "$CHECK"
swift build --configuration release --scratch-path "$BUILD_ROOT" --package-path "$REPO_ROOT"
BIN_PATH="$(swift build --configuration release --scratch-path "$BUILD_ROOT" --package-path "$REPO_ROOT" --show-bin-path)"

mkdir -p "$APP_PATH/Contents/MacOS" "$APP_PATH/Contents/Resources"
cp "$BIN_PATH/TuneVPN" "$APP_PATH/Contents/MacOS/TuneVPN"
# Strip debug info: it holds the build machine's source paths.
strip -S -x "$APP_PATH/Contents/MacOS/TuneVPN"
cp "$REPO_ROOT/Resources/Info.plist" "$APP_PATH/Contents/Info.plist"
# The build number is the commit count, and the commit is shown in About, so
# every build names the exact source it came from.
COMMIT="$(git -C "$REPO_ROOT" rev-parse --short HEAD)"
/usr/bin/plutil -replace CFBundleVersion -string "$(git -C "$REPO_ROOT" rev-list --count HEAD)" "$APP_PATH/Contents/Info.plist"
/usr/bin/plutil -replace TuneVPNCommit -string "$COMMIT" "$APP_PATH/Contents/Info.plist"
# The download build updates itself from the GitHub releases.
if [[ "$EDITION" == public ]]; then /usr/bin/plutil -insert UpdateRepo -string MaurizioJJ/TuneVPN "$APP_PATH/Contents/Info.plist"; fi
cp "$REPO_ROOT/Resources/nohup-compat.sh" "$APP_PATH/Contents/Resources/nohup-compat.sh"
install -m 755 "$REPO_ROOT/Resources/tunevpn-askpass" "$APP_PATH/Contents/Resources/tunevpn-askpass"
if [[ "$EDITION" == private ]]; then
    cp "$BIN_PATH/tunevpn-helper" "$APP_PATH/Contents/MacOS/tunevpn-helper"
    strip -S -x "$APP_PATH/Contents/MacOS/tunevpn-helper"
    install -m 755 "$REPO_ROOT/scripts/install-helper.sh" "$APP_PATH/Contents/Resources/install-helper.sh"
fi
make_icns() { # $1 master PNG, $2 output .icns
  set_dir=$(mktemp -d)/AppIcon.iconset; mkdir -p "$set_dir"
  for s in 16 32 128 256 512; do
    sips -z $s $s "$1" --out "$set_dir/icon_${s}x${s}.png" >/dev/null
    sips -z $((s*2)) $((s*2)) "$1" --out "$set_dir/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$set_dir" -o "$2"
}
ICON_PNG=$(mktemp -d)/AppIcon.png
swift "$SCRIPT_DIR/generate-app-icon.swift" "$ICON_PNG"
make_icns "$ICON_PNG" "$APP_PATH/Contents/Resources/AppIcon.icns"
cc -O2 -Wall -Wextra -Werror "$REPO_ROOT/Resources/tunevpn-detach.c" \
    -o "$APP_PATH/Contents/Resources/tunevpn-detach"

# The tunnel engine: scripts, vpnrun and the patched wireguard-go. Go builds
# wireguard-go once per patch version; the copy is reused after that.
TUNNEL="$APP_PATH/Contents/Resources/tunnel"
mkdir -p "$TUNNEL"
for f in up.sh down.sh run.sh status.sh fetch-creds.sh import-conf.sh parse-wg.py; do
    install -m 755 "$REPO_ROOT/Tunnel/$f" "$TUNNEL/$f"
done
cc -O2 -o "$TUNNEL/vpnrun" "$REPO_ROOT/Tunnel/vpnrun.c"
WG_CACHE="/tmp/tunevpn-wireguard-go/$(shasum -a 256 "$REPO_ROOT/Tunnel/wireguard-go-nat.patch" "$REPO_ROOT/Tunnel/build-wireguard-go.sh" | shasum -a 256 | cut -c1-16)"
[[ -x "$WG_CACHE/wireguard-go" ]] || "$REPO_ROOT/Tunnel/build-wireguard-go.sh" "$WG_CACHE/wireguard-go"
install -m 755 "$WG_CACHE/wireguard-go" "$TUNNEL/wireguard-go"
cp "$REPO_ROOT/THIRD-PARTY-NOTICES.txt" "$APP_PATH/Contents/Resources/THIRD-PARTY-NOTICES.txt"

# Inside out: nested code first, then the app. The hardened runtime stops
# other programs from injecting code into TuneVPN and riding its identity.
sign() { /usr/bin/codesign --force --timestamp=none --options runtime --sign "$SIGN_IDENTITY" "$@"; }
sign --identifier io.github.mauriziojj.tunevpn.detach "$APP_PATH/Contents/Resources/tunevpn-detach"
sign --identifier io.github.mauriziojj.tunevpn.vpnrun "$TUNNEL/vpnrun"
sign --identifier io.github.mauriziojj.tunevpn.wireguard-go "$TUNNEL/wireguard-go"
[[ "$EDITION" == private ]] && sign --identifier io.github.mauriziojj.tunevpn.helper "$APP_PATH/Contents/MacOS/tunevpn-helper"
sign "$APP_PATH"
/usr/bin/codesign --verify --deep --strict "$APP_PATH"
/usr/bin/plutil -lint "$APP_PATH/Contents/Info.plist"
printf 'Built %s app bundle: %s\n' "$EDITION" "$APP_PATH"
