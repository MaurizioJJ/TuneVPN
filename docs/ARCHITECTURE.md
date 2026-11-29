# Architecture

TuneVPN macOS is a signed UI over its own tunnel scripts in `Tunnel/`,
adapted from MIT-licensed scripts (see `THIRD-PARTY-NOTICES.txt`). Its
only privileged step is asking a root helper to run one of three fixed
actions.

## How routing works

The work is done by the bundled scripts, copied into
`TuneVPN.app/Contents/Resources/tunnel/` at build time:

- `up.sh` uses the config saved by `import-conf.sh`, or asks NordVPN for a
  server (a chosen country, or the one NordVPN recommends), starts `wireguard-go` on a free `utunN`
  interface, and loads two PF rules into the anchor `com.apple/tunevpn`.
  The first rule, *pass … route-to utunN … group tunevpn*, sends the group's
  traffic into the tunnel. The second, *block return … group tunevpn*, is the
  kill switch. The Mac's default route is never touched.
- `run.sh` starts an app through `vpnrun`, which gives the process the
  `tunevpn` group as its real group ID and then drops to your user. The group
  is fixed for the life of the process, so only newly launched apps can join.
- `down.sh` stops `wireguard-go` and removes the rules. If group processes are
  still running, it keeps the PF reference that holds the block rule, so
  those apps stay offline rather than leaking.
- `status.sh` reports the tunnel, the group's processes, and the normal and
  in-tunnel public IPs.

The tunnel state lives in `~/.config/tunevpn/` (`tunnel-if`, `tunnel-pid`,
`tunnel-ip` and `pf-token`), next to `wg.key`.

## Components

```text
 TuneVPN.app (your user, hardened runtime, Apple Development signature)
 ├─ SwiftUI menu     reads tunnel-if and ifconfig, and runs ps for the group, no privileges;
 │                   shows "Routed" only with a current root verification
 ├─ Touch ID gate    LAContext .deviceOwnerAuthentication, reused for 2 minutes
 ├─ helper check     compares its tunevpn-helper, tunevpn-detach, nohup-compat.sh and
 │                   tunnel files with the installed copies; offers Set up / Update, which runs the
 │                   bundled install-helper.sh through the macOS administrator prompt
 ├─ auto-disconnect  VPNAutoDisconnect polls every 5 s (2 s with the menu open);
 │                   armed by a routed app, fires after 3 empty checks
 ├─ kill switch      VPNDropKillSwitch: optional; tunnel up → down for 2 checks with no
 │                   Connect/Stop running and routed apps open → terminate() them
 └─ XPC client       sends a JSON TuneVPNPrivilegedRequest
          │  mach service io.github.mauriziojj.tunevpn.helper (.privileged)
          ▼
 tunevpn-helper (root LaunchDaemon, started on demand by launchd)
 ├─ refuses callers that fail the code-signing requirement
 ├─ decodes the request, validates it again, takes the user from the connection's UID
 ├─ builds the bash command with TuneVPNCommands, using the protected paths
 └─ runs it with PATH=/usr/bin:/bin:/usr/sbin:/sbin
          ▼
 /Library/Application Support/TuneVPN/libexec   (root:wheel, 755)
    up.sh run.sh down.sh status.sh vpnrun wg wireguard-go
    nohup-compat.sh tunevpn-detach
```

The only requests are `launch(appPaths, countryCode)`, `disconnect`,
`status` and `verify`. The app never sends a shell command.

- **Launch:** if the recorded interface is not up, the helper runs `up.sh`,
  with `COUNTRY` set when a country is chosen. It then runs `run.sh` once per
  app, through `launchctl asuser <uid>` and `tunevpn-detach`. `asuser` puts
  the launch in your login session: the helper is a LaunchDaemon, and a GUI
  app started from the system context cannot reach the desktop and quits
  immediately. It keeps root, which `vpnrun` needs to set the group.
  Each launch also goes through `env`, which gives the app your normal login
  environment (`HOME`, `USER`, `LOGNAME`, `SHELL`, `TMPDIR`, a plain `PATH`,
  and `__CF_USER_TEXT_ENCODING`) and drops `BASH_ENV`. `vpnrun` passes on whatever it was given, which from the helper is root's
  environment. With `HOME=/var/root` macOS finds no default keychain, so apps
  that keep their sign-in in the login keychain would lose it.
- **Disconnect:** runs `down.sh`. The phrase "Still open, held offline by the
  kill switch" in its output becomes a visible warning in the app.
- **Status:** runs `status.sh` as root, so it can show the in-tunnel IP. The
  app strips terminal colour codes from the output.
- **Verify:** read-only. It prints `key=value` lines: the recorded tunnel,
  whether it is up, whether PF is enabled, the group ID, the anchor's rules
  (`pfctl -a com.apple/tunevpn -sr`), the normal public IP, and the exit IP
  from `run.sh /usr/bin/curl` inside the group, with the tunnel's `netstat -ibn`
  counters read on either side of it. `VPNRouteVerificationParser` accepts the
  result only when all of these hold: the tunnel is up; PF is enabled; the pass rules
  for TCP and UDP route to this tunnel for this group, ahead of the `block return`
  kill switch, with no other pass rule for the group; the exit IP differs from
  the normal IP; and both counters grew during the probe. Anything else is a
  failure with a reason.

### What "Routed" means

PF's `group` matches the socket's effective group ID, so the app counts a
process as in the VPN by `ps -o gid` (effective), not `rgid`. Group
membership alone is not shown as routed. The *Routed* badge needs a
`VPNRouteVerification` for the current tunnel that is under 5 minutes old.
The model re-verifies on its own when routed apps are running and the proof
is missing or stale, but only when the helper is installed, because that path
never prompts. A failed check is retried after a minute. Every Connect &
Launch verifies before it reports success.

### Why `nohup-compat.sh` and `tunevpn-detach`

`up.sh` starts WireGuard with `nohup … &`. With no controlling terminal,
the system `nohup` fails.

- `nohup-compat.sh` is loaded through `BASH_ENV`. It replaces `nohup` with a
  function that ignores SIGHUP and execs `tunevpn-detach`.
- `tunevpn-detach` calls `setsid()` and then execs its arguments.

`setsid()` refuses a process-group leader. That is the case in the helper:
`Process` makes `bash` a group leader, and `bash -c` execs its last command in
place. When `tunevpn-detach` finds itself a leader, it forks once, starts the
session in the child, and returns the child's exit status. Otherwise, as on
the `nohup` path, it execs directly.

`wireguard-go` therefore runs in its own session under the PID `up.sh`
recorded, and the helper's shell can exit cleanly. `run.sh` launches go
through `tunevpn-detach` for the same reason.

## Security model

**The goal:** only TuneVPN, confirmed by you, can start, stop or inspect the
tunnel, and nothing in this design gives another program root.

| Threat | Defence |
| --- | --- |
| Another program calls the helper | `NSXPCConnection.setCodeSigningRequirement` accepts only `identifier "io.github.mauriziojj.tunevpn" and anchor apple generic and certificate leaf[subject.OU] = "<team>"`. Ad-hoc or foreign signatures fail. The requirement is passed as the daemon's argument from its root-owned plist, so a caller cannot change it. |
| Code injected into TuneVPN to borrow its identity | The app and its helpers are signed with the hardened runtime, which blocks dylib injection and debugger attachment. |
| Arbitrary root commands | The protocol carries three typed actions. The helper validates them again: app paths must be standardized existing `.app` directories, and the country must be on the list. It chooses the scripts itself. |
| Tampering with the scripts or binaries | The app bundle and `/opt/homebrew` (where `wg` lives) are writable without a password, so the helper never runs anything there. It runs root-owned copies of the scripts, `vpnrun`, `wg` and `wireguard-go`; `up.sh` prefers the `wg` next to itself. |
| A planted `curl` or `python3` on PATH | The helper's PATH holds system folders only. Homebrew folders are excluded. |
| Impersonating another user | `SUDO_USER` and the config folder come from the XPC connection's effective UID via `getpwuid`, never from the request. Root (UID 0) callers are refused. |
| Swapping the protected folder | `/Library/Application Support`, `/Library/PrivilegedHelperTools` and `/Library/LaunchDaemons` can only be changed by root. |

**What Touch ID is:** the app's own confirmation. It keeps the app from
acting without you, but the helper cannot tell whether a prompt was shown. A
signed TuneVPN build that skipped the prompt would still be accepted. The
security boundary is the code signature and the three fixed actions.

**Without the helper:** the app falls back to `sudo -A` with the bundled
password dialog (`Resources/tunevpn-askpass`), running the scripts inside the app
bundle. Touch ID for `sudo` does not reach the app: `pam_tid` offers it
in Terminal but not to a GUI process, even when that process is given a
pseudo-terminal.

## Testing

`swift test` covers the following. None of the unit tests touch the network
or need privileges.

- The auto-disconnect rule.
- Stale-helper detection.
- Failure summaries: the last line only, with colour codes removed.
- Favorites.
- Request validation.
- JSON round-trips of requests.
- Command construction: order, quoting, country, and the protected PATH.
- Status parsing and colour stripping.
- Interface-flag parsing.
- Group-process parsing.
- Routing verification: a proven result; a leak (same IP); no answer; a probe
  that never crossed the tunnel; PF disabled; rules for another tunnel; a
  missing or misplaced kill switch; a stray pass rule; expiry and tunnel
  binding; and the verify command's probe order.
- The quit policy.
- App search and launch feedback.

Things to check by hand after changes:

1. `codesign -v -R='<requirement>' /Applications/TuneVPN.app` passes, and an
   ad-hoc re-signed copy fails it.
2. **Check status** asks for Touch ID and shows `vpn ip` while the tunnel is
   up.
3. **Connect & Launch** for a third-party app: the app appears under **In VPN
   now** and in `ps -axo gid=,comm= | awk '$1==501'`, and the message reports
   *Verified: exits as <VPN IP>*. With the helper outdated, it says it
   couldn't prove the routing instead.
4. **Disconnect** with a routed app open shows the kill-switch warning.
