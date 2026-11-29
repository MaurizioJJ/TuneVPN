# up.sh calls nohup to start wireguard-go. The system nohup tries to
# detach from a controlling terminal, but macOS administrator AppleScript has
# no controlling terminal. A background child already has redirected stdio;
# ignoring SIGHUP preserves nohup's useful behavior without that ioctl.
nohup() {
    trap '' HUP
    exec "$TUNEVPN_DETACH_HELPER" "$@"
}
