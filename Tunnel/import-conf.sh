#!/bin/bash
# Save a WireGuard config from any provider (Mullvad, Proton VPN, IVPN,
# AirVPN, your own server...). TuneVPN connects with it from then on.
# Run as your normal user (NOT sudo):
#
#   import-conf.sh ~/Downloads/your-provider.conf
#
# To go back to NordVPN, run fetch-creds.sh.
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
CONF="$HOME/.config/tunevpn"
SRC="${1:-}"

[ "$(id -u)" != 0 ] || { echo "run import-conf.sh without sudo"; exit 1; }
[ -n "$SRC" ] || { echo "usage: import-conf.sh <provider.conf>"; exit 1; }
[ -f "$SRC" ] || { echo "no such file: $SRC"; exit 1; }
mkdir -p "$CONF" && chmod 700 "$CONF"

# Validate with the same parser up.sh uses, so a config that saves is one
# that connects. It also refuses files missing a key, address or endpoint.
TMP=$(mktemp "$CONF/.import.XXXXXX")
trap 'rm -f "$TMP"' EXIT
PARSED=$("$DIR/parse-wg.py" "$SRC" "$TMP")
# The file holds your private key: copy it with owner-only permissions,
# then swap it in whole so a failed copy never leaves half a config.
cp "$SRC" "$TMP" && chmod 600 "$TMP" && mv -f "$TMP" "$CONF/provider.conf"
trap - EXIT

read -r IP EP MTU <<< "$PARSED"
echo "Saved $(basename "$SRC") (server $EP, tunnel address $IP, MTU $MTU)."
echo "TuneVPN connects with it from now on. Leave VPN exit on Automatic."
if [ -s "$CONF/tunnel-if" ] && ifconfig "$(cat "$CONF/tunnel-if")" >/dev/null 2>&1; then
    echo "The tunnel is up now: press Stop in TuneVPN, then connect again."
fi
echo "To go back to NordVPN, run $DIR/fetch-creds.sh."
