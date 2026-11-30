# TuneVPN

A macOS menu-bar app that sends **only the apps you choose** through a
WireGuard VPN. The rest of the Mac keeps its normal connection. For example,
a streaming app can use the VPN while your browser, mail and backups do not.

> **Disclaimer:** TuneVPN is a hobby project, written with a lot of help from
> AI ("vibe coded"). It is free, comes with no warranty, and is not made by or
> linked to any VPN provider. Test it before you trust it with anything
> important.

- [What you need](#what-you-need)
- [Which VPNs work](#which-vpns-work)
- [Install](#install)
- [Connect your VPN account](#connect-your-vpn-account)
- [Everyday use](#everyday-use)
- [Updates](#updates)
- [Permissions after an update](#permissions-after-an-update)
- [What it puts on your Mac](#what-it-puts-on-your-mac)
- [Uninstall](#uninstall)
- [Limits](#limits)
- [Troubleshooting](#troubleshooting)
- [Build from source](#build-from-source)

## What you need

| | |
| --- | --- |
| Mac | Apple silicon (M1 or later). Intel Macs are not supported. |
| macOS | 14 Sonoma or later. Only macOS 27 is tested. |
| Disk space | About 5 MB for the app. Its settings use less than 1 MB. |
| Account | An administrator account on the Mac (you type its password to connect). |
| VPN | A VPN subscription that works with WireGuard. See [Which VPNs work](#which-vpns-work). |
| Extra tool | WireGuard tools from [Homebrew](https://brew.sh): `brew install wireguard-tools` |

## Which VPNs work

**Rule:** if your VPN provider lets you download a **WireGuard config file**
(a file that ends in `.conf`), TuneVPN can use it.

| Provider | Works? | How |
| --- | --- | --- |
| **NordVPN** | Yes, tested | Full support. You can pick the exit country in the app. |
| Mullvad, Proton VPN, IVPN, AirVPN, your own WireGuard server | Should work, not tested | Download a WireGuard `.conf` file from the provider and import it. You get the one server in that file, so leave **VPN exit** on **Automatic**. |
| Other providers | Only if they give you a WireGuard `.conf` file | Same as above. |
| **ExpressVPN** | No | ExpressVPN uses its own Lightway protocol and does not give WireGuard config files. |

## Install

1. Install WireGuard tools. Open Terminal and run:

   ```sh
   brew install wireguard-tools
   ```

   No Homebrew yet? Install it first from [brew.sh](https://brew.sh).
2. Download [`TuneVPN.dmg`](https://github.com/MaurizioJJ/TuneVPN/releases/latest/download/TuneVPN.dmg)
   (all versions: [Releases page](https://github.com/MaurizioJJ/TuneVPN/releases)), open it,
   and drag **TuneVPN** into **Applications**.
3. Open TuneVPN from Applications. macOS says it cannot check the app,
   because the app is not notarized by Apple. Click **Done**, then open
   **System Settings › Privacy & Security**, scroll down, and click
   **Open Anyway** next to TuneVPN.
4. A shield appears in the menu bar. If you use Bartender or Ice, it may be
   in the hidden section.

Always run TuneVPN from **Applications**. From other folders, macOS may not
show its menu-bar icon.

## Connect your VPN account

Do this once. Pick the part for your provider.

### NordVPN

1. Get an access token: log in at
   [my.nordaccount.com](https://my.nordaccount.com/dashboard/nordvpn/manual-configuration/),
   open **Manual setup › Access token**, and click **Generate new token**.
2. In Terminal, run this and paste the token when asked:

   ```sh
   /Applications/TuneVPN.app/Contents/Resources/tunnel/fetch-creds.sh
   ```

   It saves your WireGuard key in `~/.config/tunevpn/wg.key`, readable only
   by you. You can delete the token in your Nord account afterwards.

### Any other WireGuard provider

1. Download a WireGuard config file (`.conf`) from your provider's website.
2. In Terminal, run:

   ```sh
   /Applications/TuneVPN.app/Contents/Resources/tunnel/import-conf.sh ~/Downloads/your-file.conf
   ```

   It checks the file and saves a private copy in `~/.config/tunevpn/`.

To switch back to NordVPN later, run `fetch-creds.sh` again.

## Everyday use

1. Click the shield in the menu bar.
2. Find the app you want, tick it, and click **Connect & Launch**. Type your
   administrator password when asked. The app must not be running already:
   quit it first if it is open.
3. The app opens inside the VPN. It shows under **In VPN now** and gets a
   *Routed* badge once TuneVPN has checked that its traffic really leaves
   through the VPN.
4. When you quit the last VPN app, TuneVPN disconnects by itself (it asks for
   the password first). You can also click **Stop**.

Other things in the menu:

- **Favorites:** click the heart next to an app to keep it at the top.
- **VPN exit:** pick one or more countries (NordVPN only). TuneVPN tries them
  in order. **Automatic** uses the server NordVPN recommends for you, or the
  server in your imported config file.
- **Kill switch** (off by default): if the VPN drops without you clicking
  Stop, TuneVPN quits the VPN apps. With it off, those apps stay open but
  cannot reach the internet until the VPN is back. They never fall back to
  your normal connection.
- **Check status** (stethoscope icon): shows the tunnel, the apps in it, your
  normal IP address and the VPN's IP address.
- **Menu-bar icon:** an outline shield means disconnected, three dots mean
  connecting, a filled shield with a number means connected (the number is
  how many apps use the VPN), and **!** means something needs attention.

To move an app back to your normal connection, quit it and open it again
normally.

## Updates

The app checks the GitHub releases once a day. When a new version is available, the menu shows **Install Update**. Open the TuneVPN menu and click the download arrow at the bottom for these controls:

- **Check for Updates** checks now and asks before it installs.
- **Update Automatically** installs new versions without asking. The app then restarts. It is off by default.

An update downloads the release DMG, checks that it holds this app with a valid signature, replaces the app in its folder, and restarts it. Only the downloaded app checks for updates. An app built from source does not.

TuneVPN does not update while the VPN is connected or an app runs in it. It updates at the next check after you disconnect.

Versions before 0.2.1 cannot update themselves. Install 0.2.1 by hand once.

## Permissions after an update

TuneVPN asks for your administrator password every time it connects,
disconnects or checks the VPN. That does not change after an update. macOS
may also ask again whether TuneVPN can run after you install a new version,
because each version is a new, unnotarized download. Click **Open Anyway** in
**System Settings › Privacy & Security** again.

## What it puts on your Mac

| Where | What | Size |
| --- | --- | --- |
| `/Applications/TuneVPN.app` | The app, including its tunnel scripts | About 5 MB |
| `~/.config/tunevpn/` | Your VPN key (`wg.key`) or imported config (`provider.conf`), plus small files that record the open tunnel | Less than 10 KB |
| `~/Library/Preferences/io.github.mauriziojj.tunevpn.plist` | Your favorites, countries and switches | Less than 10 KB |
| User group `tunevpn` | Created the first time you connect. Apps in the VPN run in this group | — |
| Firewall rules (PF anchor `com.apple/tunevpn`) | Loaded while connected. After you disconnect, a block rule stays until the last VPN app quits, so those apps never use your normal connection. Your Mac's own firewall settings are not changed | — |

TuneVPN contacts the internet only for this: your VPN provider (to connect,
and NordVPN's server list), and `api.ipify.org` to compare your normal IP
with the VPN IP when it checks the connection.

## Uninstall

1. Click **Stop** in TuneVPN, then quit it.
2. Drag **TuneVPN** from Applications to the Bin.
3. In Terminal, remove its settings, your saved VPN key and the user group:

   ```sh
   rm -rf ~/.config/tunevpn
   defaults delete io.github.mauriziojj.tunevpn
   sudo dseditgroup -o delete tunevpn
   ```

4. Optional: `brew uninstall wireguard-tools` if nothing else uses it.

Built from source with the root helper? Before step 2, run
`sudo /Applications/TuneVPN.app/Contents/Resources/install-helper.sh --uninstall`.

## Limits

- **Only apps started from TuneVPN use the VPN.** macOS fixes an app's group
  when the app starts, so an app that is already running cannot be moved.
- **Safari and other WebKit browsers cannot be routed.** Their pages load
  through system processes outside the VPN, so TuneVPN hides Safari.
- **Some traffic an app hands to macOS skips the VPN,** for example some
  video playback. Check streaming apps with **Check status**.
- **Apple's own apps may refuse to start** inside the VPN. Third-party apps
  work.
- **DNS uses your Mac's normal settings.** A dropped VPN is not reconnected
  automatically.

## Troubleshooting

| Problem | What to do |
| --- | --- |
| No shield in the menu bar | Run TuneVPN from Applications. Check the hidden section of Bartender or Ice. |
| "wg not found" | Run `brew install wireguard-tools`. |
| "No VPN set up yet" | Do [Connect your VPN account](#connect-your-vpn-account). |
| The app opens but is not in **In VPN now** | Another copy was already running. Quit the app completely and try again. |
| *Not verified* | Read the reason under the list. Click **Refresh**, or **Stop** and connect again. |
| "Apps still running in the VPN group remain blocked" | Apps that were in the VPN when you disconnected stay blocked, so they never use your normal connection. Quit them. |
| "No VPN set up yet", but you imported a `.conf` file | Set **VPN exit** to **Automatic**. A country choice always uses NordVPN. |

## Build from source

You need Xcode 27 (or another full Xcode), Go (`brew install go`) and
`wireguard-tools`. Build outside `Documents`, so Finder metadata does not
break signing:

```sh
swift test --scratch-path /tmp/tunevpn-build
TUNEVPN_EDITION=public ./scripts/build-app.sh   # the download build: ad hoc signed, password only
./scripts/build-app.sh                          # private build with the Touch ID root helper
```

The first build downloads and compiles the pinned `wireguard-go` source
with TuneVPN's patch. Later builds reuse it.

**Private build:** it needs an **Apple Development** signing certificate (a
free Apple ID works: Xcode › Settings › Accounts › Manage Certificates ›
**+**). It adds a root helper, so actions ask for Touch ID instead of the
password. After installing the app, click **Set up** on the *Use Touch ID*
card, or run `sudo ./scripts/install-helper.sh`. After every rebuild, click
**Update** on the *Helper out of date* card. How it works and why it is safe:
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

| Path | What it holds |
| --- | --- |
| `Sources/TuneVPN/` | The menu-bar app |
| `Sources/TuneVPNCore/` | Engine, requests, commands, app search, countries |
| `Sources/TuneVPNHelper/` | The root helper (private build only) |
| `Tunnel/` | The tunnel scripts, `vpnrun.c` and the `wireguard-go` patch |
| `Resources/` | `Info.plist`, password dialog, launch helpers |
| `scripts/` | `build-app.sh`, `install-helper.sh`, icon generator |
| `Tests/` | Unit tests |

## Support

TuneVPN is free. If it helps you, you can buy me a coffee:

<a href='https://ko-fi.com/W2T22BGQGD' target='_blank'><img height='36' style='border:0px;height:36px;' src='https://storage.ko-fi.com/cdn/kofi6.png?v=6' border='0' alt='Buy Me a Coffee at ko-fi.com' /></a>

## License

MIT, Copyright (c) 2026 MaurizioJJ. See [LICENSE](LICENSE). Bundled
components keep their own licences: [THIRD-PARTY-NOTICES.txt](THIRD-PARTY-NOTICES.txt).
