# wg-multitunnel

A tiny macOS menu bar app that keeps **several WireGuard® tunnels connected at the same time**.
The official WireGuard app for macOS only allows one active tunnel; Multitunnel lets you reach
`10.1.0.1` through one server and `172.20.0.1` through another, side by side.

About 700 lines in total: a Swift menu bar app, a zsh helper and an installer, readable in a few minutes.

![menu](https://img.shields.io/badge/macOS-13%2B-blue) ![license](https://img.shields.io/badge/license-MIT-green)

## Install

```sh
brew install wireguard-tools        # provides wg and wireguard-go
git clone https://github.com/cnbhl/wg-multitunnel && cd wg-multitunnel
./install.sh ~/Downloads/WireGuard-export.zip   # or .conf files or a folder
```

The installer builds the app with the Xcode Command Line Tools (`xcode-select --install`), copies it to
`~/Applications/Multitunnel.app` and asks for your administrator password once. To export your
tunnels from the WireGuard app, use *Export tunnels to zip*, and **delete the zip after the import**:
it holds your private keys in plain text. To update, run `git pull && ./install.sh`. It asks
whether connected tunnels keep running (the default) or are reconnected with the new version;
reconnecting briefly interrupts open connections such as network drives.
Also run `./install.sh` after `brew upgrade wireguard-tools`: Homebrew does not update the root-owned
copies of `wg` and `wireguard-go` that Multitunnel uses.
`./install.sh --uninstall` removes everything except your profiles.

### What you download and how much space it takes

| | Size |
|---|---|
| This project (release zip) | about 20 KB |
| Installed: app, `wgctl` and root-owned copies of `wg` and `wireguard-go` | about 3.3 MB |
| `brew install wireguard-tools` | about 80 MB, of which `wg` and `wireguard-go` are 3 MB; the rest (bash, gettext, ncurses …) is for `wg-quick`, which Multitunnel does not use |
| Xcode Command Line Tools, to build the app | about 2.7 GB, but Homebrew installs them anyway: if you have Homebrew, you have them |

Measured with version 0.3 on Apple Silicon.

## Use

Click the shield in the menu bar and tick the tunnels you want. Hover over a tunnel to see its routes.

- Next to each connected tunnel you see when its server last answered. If it has not answered for
  3 minutes, the text turns orange and the shield shows an exclamation mark.
- If part of a connected tunnel's networks is routed past it, the shield turns orange and the tunnel
  shows which network goes where, for example `192.168.1.0/24 bypasses the tunnel (en0)`. See
  [Security](#security).
- *Import Tunnels …* adds `.conf` files or a WireGuard export (`.zip`); macOS asks for your
  administrator password. An existing profile is never replaced: remove it first with
  `sudo rm /etc/wireguard/NAME.conf`.
- Tunnels that route the same addresses are switched over: connecting one disconnects the other.
- A profile that is connected in the official WireGuard app is greyed out; disconnect it there first,
  because both would use the same key.
- *Reconnect Automatically* (off by default): if the server of a connected tunnel stops answering,
  Multitunnel looks up its host name again every minute. This helps when a server with a dynamic IP
  address, such as a FRITZ!Box with MyFRITZ, gets a new address. It does not connect any tunnel by itself.
- *Open at Login* starts Multitunnel with your Mac.
- Tunnels keep running when you quit Multitunnel. After a restart of your Mac, all tunnels are
  disconnected; tick them again.
- *Check for Updates …* asks GitHub for the latest release, only when you click it. It installs nothing.
- *About Multitunnel* shows the version and links to this page.

## How it works

```
Multitunnel.app ──sudo -n──▶ /opt/wg-multitunnel/bin/wgctl ──▶ wireguard-go + wg setconf + ifconfig/route
   (your user)              (root, list | up | down | down-all | renew)     profiles: /etc/wireguard/*.conf
```

- `wgctl` starts one `wireguard-go` per tunnel, applies the keys and peers with `wg setconf`, sets the
  addresses and adds a route for each `AllowedIPs` network. Stopping removes the control socket;
  `wireguard-go` exits and the interface and its routes disappear.
- A peer without `PersistentKeepalive` gets 25 seconds, so a reachable server answers at least every
  2 minutes and the menu can tell whether a tunnel works.
- It does not use `wg-quick`, so the profiles run without bash 4 and without `PostUp` scripts.

## Security

- `/etc/sudoers.d/wg-multitunnel` lets your user run `wgctl list | up | down | down-all | renew`
  without a password, nothing else. Importing profiles (`wgctl import`) always needs the administrator
  password, so no program can silently add a tunnel that captures your traffic.
- Everything that runs as root is owned by root: `wgctl`, copies of `wg` and `wireguard-go` in
  `/opt/wg-multitunnel/bin` (the installer refuses binaries that link non-system libraries) and
  macOS tools. `wgctl` is a `zsh -f` script, so it reads no user startup files.
- Profiles contain private keys and are readable by root only (`/etc/wireguard`, mode 600).
- `wgctl` accepts only names of existing profiles and never writes a private key to disk.
- When a tunnel starts, `wgctl` checks that each of its routes exists on the tunnel. If the same
  network is already routed elsewhere, for example because a foreign Wi-Fi uses the address range of
  your home network, the tunnel is not started instead of quietly sending that traffic to the local
  network.
- While a tunnel is connected, Multitunnel checks the routing table every minute and whenever you open
  the menu. If a route sends part of a tunnel's networks through another interface, the shield turns
  orange. This covers a Wi-Fi you join later that uses the same or an overlapping range, a smaller
  local network inside a tunnel's range (with a `10.0.0.0/8` tunnel in a `10.5.5.0/24` Wi-Fi,
  `10.5.5.x` stays local) and more specific routes pushed by a DHCP server (TunnelVision,
  CVE-2024-3661). It only warns: that traffic goes to the local network until you leave it, also in
  the minute before the check. Services without their own encryption, such as SMB shares or plain
  HTTP pages, are the ones exposed.
- Any program running as your user can connect, disconnect and list tunnels (names and routes,
  never keys).
- Only import profiles you trust: `AllowedIPs` decides what goes through a tunnel, and a profile with
  `0.0.0.0/1, 128.0.0.0/1` would capture all traffic.
- There is no kill switch: after disconnecting, traffic to those networks takes the normal route.

Please report vulnerabilities privately, see [SECURITY.md](SECURITY.md).

## Limitations

- **Split tunnels only.** Default routes (`0.0.0.0/0`, `::/0`) are skipped, so profiles exported from a
  FRITZ!Box work as split tunnels. A profile that has nothing else is refused.
- **No DNS.** `DNS =` lines are ignored. If a name resolves to a private address and your router
  hides such answers (DNS rebind protection), add a resolver for that domain, for example:
  `printf 'nameserver 9.9.9.9\n' | sudo tee /etc/resolver/example.com`
- If a tunnel is refused because your local network uses the same range, narrow `AllowedIPs` in
  `/etc/wireguard/NAME.conf` to the remote subnet you need, for example `192.168.178.0/24`.
- Every profile in `/etc/wireguard` is listed, also ones written for `wg-quick`; their `PostUp` and
  similar scripts are not run.
- Endpoint host names are resolved once when a tunnel starts.
- IPv6 routes are set, but the overlap check and the check for more specific routes only look at IPv4.

## Related projects

- [WireGuide](https://github.com/korjwl1/wireguide): full client with multi-tunnel support and a kill switch.
- [WireGuardStatusbar](https://github.com/aequitas/macos-menubar-wireguard): menu bar wrapper around `wg-quick`.

## Disclaimer

**Use Multitunnel at your own risk.** It is provided "as is", without warranty of any kind, see
[LICENSE](LICENSE). It runs parts of itself as root and changes your network routes. You are
responsible for checking whether it is suitable and safe for your purpose, and for your profiles and
keys. To the extent permitted by law, the author is not liable for any damage arising from its use,
such as data loss, security incidents, network outages or lost profits.

## License

MIT. "WireGuard" and the "WireGuard" logo are registered trademarks of Jason A. Donenfeld.
This project is not affiliated with or endorsed by the WireGuard project.
