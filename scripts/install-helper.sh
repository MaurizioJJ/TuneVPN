#!/bin/bash
# Install (or refresh) TuneVPN's root helper. Run once with sudo, and again
# after rebuilding the app or upgrading wireguard-tools:
#
#   sudo ./scripts/install-helper.sh [/Applications/TuneVPN.app]
#   sudo ./scripts/install-helper.sh --uninstall
#
# The helper runs root-owned copies of the bundled tunnel scripts, wg and
# wireguard-go, and accepts XPC requests only from TuneVPN signed by the same
# Apple team as the installed app.
set -euo pipefail

LABEL="io.github.mauriziojj.tunevpn.helper"
APP_ID="io.github.mauriziojj.tunevpn"
HELPER="/Library/PrivilegedHelperTools/$LABEL"
PLIST="/Library/LaunchDaemons/$LABEL.plist"
PROTECTED="/Library/Application Support/TuneVPN/libexec"

[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }

if [ "${1:-}" = "--uninstall" ]; then
    launchctl bootout "system/$LABEL" 2>/dev/null || true
    rm -f "$PLIST" "$HELPER"
    rm -rf "/Library/Application Support/TuneVPN"
    echo "TuneVPN helper removed. The app falls back to sudo prompts."
    exit 0
fi

APP="${1:-/Applications/TuneVPN.app}"
[ -d "$APP" ] || { echo "no app at $APP"; exit 1; }
codesign --verify --strict "$APP"
TEAM=$(codesign -dv "$APP" 2>&1 | awk -F= '/^TeamIdentifier=/{print $2}')
case "$TEAM" in
    ""|"not set") echo "$APP is not signed with a team identity; build it with scripts/build-app.sh"; exit 1 ;;
esac
IDENT=$(codesign -dv "$APP" 2>&1 | awk -F= '/^Identifier=/{print $2}')
[ "$IDENT" = "$APP_ID" ] || { echo "unexpected app identifier: $IDENT"; exit 1; }
REQUIREMENT="identifier \"$APP_ID\" and anchor apple generic and certificate leaf[subject.OU] = \"$TEAM\""

TUNNEL="$APP/Contents/Resources/tunnel"
TUNNEL_FILES="up.sh run.sh down.sh status.sh vpnrun parse-wg.py wireguard-go"
for f in $TUNNEL_FILES; do
    [ -f "$TUNNEL/$f" ] || { echo "missing $TUNNEL/$f"; exit 1; }
done
WG=$(readlink -f /opt/homebrew/bin/wg || true)
[ -x "$WG" ] || { echo "wg not found: brew install wireguard-tools"; exit 1; }

# Build the protected folder beside the old one and swap it in, so a failed
# copy never leaves the helper with half a set of scripts.
STAGE=$(mktemp -d "/Library/Application Support/.tunevpn-stage.XXXXXX")
trap 'rm -rf "$STAGE"' EXIT
for f in $TUNNEL_FILES; do
    install -o root -g wheel -m 755 "$TUNNEL/$f" "$STAGE/$f"
done
install -o root -g wheel -m 755 "$WG" "$STAGE/wg"
install -o root -g wheel -m 644 "$APP/Contents/Resources/nohup-compat.sh" "$STAGE/nohup-compat.sh"
install -o root -g wheel -m 755 "$APP/Contents/Resources/tunevpn-detach" "$STAGE/tunevpn-detach"

mkdir -p "/Library/Application Support/TuneVPN"
chown root:wheel "/Library/Application Support/TuneVPN"
chown root:wheel "$STAGE"
chmod 755 "/Library/Application Support/TuneVPN" "$STAGE"
# Every check passed: only now stop the running helper and swap the files.
launchctl bootout "system/$LABEL" 2>/dev/null || true
rm -rf "$PROTECTED"
mv "$STAGE" "$PROTECTED"
trap - EXIT

mkdir -p /Library/PrivilegedHelperTools
install -o root -g wheel -m 755 "$APP/Contents/MacOS/tunevpn-helper" "$HELPER"

cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$LABEL</string>
    <key>ProgramArguments</key>
    <array>
        <string>$HELPER</string>
        <string>$(printf '%s' "$REQUIREMENT" | sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g; s/"/\&quot;/g')</string>
    </array>
    <key>MachServices</key>
    <dict>
        <key>$LABEL</key>
        <true/>
    </dict>
</dict>
</plist>
EOF
chown root:wheel "$PLIST"
chmod 644 "$PLIST"
plutil -lint "$PLIST" >/dev/null
launchctl bootstrap system "$PLIST"

echo "TuneVPN helper installed."
echo "  accepts: $REQUIREMENT"
echo "  scripts: $PROTECTED"
