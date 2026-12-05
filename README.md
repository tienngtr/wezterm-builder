# wezterm-builder

Synchronized [WezTerm](https://github.com/wezterm/wezterm) packages for a remote
multiplexing setup, built from one pinned upstream commit:

| Target | Native package | Rootless bundle |
|---|---|---|
| Arch Linux x86-64 (GUI client) | `wezterm-pinned-<ver>-<rel>-x86_64.pkg.tar.zst` | `wezterm-pinned-<ver>-<rel>-arch-x86_64-portable.tar.xz` |
| Ubuntu 24.04 x86-64 (headless mux server) | `wezterm-pinned-headless_<ver>-<rel>_amd64.deb` | `wezterm-pinned-<ver>-<rel>-ubuntu24.04-x86_64-portable.tar.xz` |

Every [release](https://github.com/tienngtr/wezterm-builder/releases/latest) contains
the complete, tested set for both platforms, plus `SHA256SUMS`, `manifest.json`
(upstream commit, per-platform packaging revision, build environment) and GitHub
build-provenance attestations. **Always take both sides from the same release**
(the latest one, unless rolling back).

Upstream source is not modified. The Ubuntu packages contain only `wezterm`
(CLI), `wezterm-mux-server` and `strip-ansi-escapes` — no GUI and no GUI
library dependencies.

## Install

Download assets with the GitHub CLI (`gh release download -R tienngtr/wezterm-builder -p '<pattern>'`)
or from the release page, and verify: `sha256sum -c --ignore-missing SHA256SUMS`.

**Arch, native** (replaces the `extra/wezterm` package if installed):

```sh
gh release download -R tienngtr/wezterm-builder -p '*.pkg.tar.zst' -p SHA256SUMS
sha256sum -c --ignore-missing SHA256SUMS && sudo pacman -U wezterm-pinned-*.pkg.tar.zst
```

**Ubuntu 24.04, native (headless)**:

```sh
gh release download -R tienngtr/wezterm-builder -p '*.deb' -p SHA256SUMS
sha256sum -c --ignore-missing SHA256SUMS && sudo apt install ./wezterm-pinned-headless_*.deb
```

**Rootless (either platform, no root needed)**:

```sh
gh release download -R tienngtr/wezterm-builder -p '*-ubuntu24.04-x86_64-portable.tar.xz'   # or *-arch-*
tar xJf wezterm-pinned-*-portable.tar.xz
./wezterm-pinned-*/wezterm-portable install
```

Everything goes into **one directory**, `~/.local/share/wezterm-portable`
(override with `WEZTERM_PORTABLE_ROOT`); nothing else in your home is touched,
so deleting that directory is a complete cleanup. Binaries:
`~/.local/share/wezterm-portable/current/bin/` (`wezterm-portable path` prints
the `wezterm` one). The manager itself is
`~/.local/share/wezterm-portable/current/wezterm-portable` (below: `wezterm-portable`).

Optional, mostly for a desktop: `wezterm-portable integrate` (or
`install --integrate`) adds symlinks back into that directory: commands in
`~/.local/bin`, terminfo in `~/.terminfo`, bash completion and, for the Arch
GUI bundle, a desktop entry and icon. They follow upgrades/rollbacks and are
removed by `wezterm-portable unintegrate` or `uninstall`. A server does not
need them (see `remote_wezterm_path` below).

Later upgrades: `wezterm-portable fetch` (downloads the latest release for the
same platform and checks its SHA-256). Shell integration (optional):
`source ~/.local/share/wezterm-portable/current/share/wezterm/shell-integration/wezterm.sh`.

### Runtime dependencies

Native packages declare them (generated from the binaries' linked libraries).
For rootless bundles install them yourself; the exact list is in the bundle's
`BUNDLE` file (`DEPENDS=`) and README:

* Arch: `fontconfig glibc hicolor-icon-theme libgcc libgit2 libglvnd libx11 libxcb libxkbcommon libxkbcommon-x11 openssl ttf-font wayland xcb-util xcb-util-image zlib`
  (`ttf-font` = any font package, e.g. `ttf-dejavu`; fontconfig needs at least one system font). Mesa or a GPU driver is needed for the GUI.
* Ubuntu 24.04: only base libraries: `libc6 libgcc-s1 libssl3t64 zlib1g`. Recommended: `openssh-server`, `ncurses-term` (system `wezterm` terminfo).

Fonts (JetBrains Mono, Nerd Font symbols, Noto emoji, Roboto) are compiled into
`wezterm-gui`, so no font packages are required.

## SSH remote multiplexing

Client `~/.config/wezterm/wezterm.lua` on Arch:

```lua
local wezterm = require 'wezterm'
local config = wezterm.config_builder()
config.ssh_domains = {
  {
    name = 'server',
    remote_address = 'server.example.com',
    username = 'me',
    multiplexing = 'WezTerm',
    -- Native .deb on the server: omit (wezterm is in /usr/bin).
    -- Rootless bundle on the server: REQUIRED (not on PATH). Use the output
    -- of `wezterm-portable path` on the server:
    remote_wezterm_path = '/home/me/.local/share/wezterm-portable/current/bin/wezterm',
  },
}
return config
```

Connect with `wezterm connect server` (or the launcher). The first connection
starts `wezterm-mux-server` on the server; closing the window or losing the
network leaves it (and every shell / coding agent in it) running, and
`wezterm connect server` re-attaches to the same tabs.

Headless/scripted access to the remote session (scripts, coding agents) uses
the same `wezterm cli proxy` the GUI uses, bridged to a local socket
(`wezterm cli` ignores `unix_domains.proxy_command`, because it connects
before reading the config):

```sh
socat UNIX-LISTEN:$XDG_RUNTIME_DIR/server.sock,fork \
  EXEC:"ssh -T server.example.com /home/me/.local/share/wezterm-portable/current/bin/wezterm cli --prefer-mux proxy" &
export WEZTERM_UNIX_SOCKET=$XDG_RUNTIME_DIR/server.sock
wezterm cli list; wezterm cli spawn --new-window; wezterm cli get-text --pane-id 0
```

If the server uses `KillUserProcesses=yes` in logind, run `loginctl enable-linger $USER`
there so the mux server survives logout (Ubuntu's default is `no`).

## Verifying client/server compatibility

```sh
wezterm --version                                   # on the client
ssh server wezterm --version                        # native server
ssh server ~/.local/share/wezterm-portable/current/bin/wezterm --version   # rootless
```

The strings must be identical (`wezterm YYYYMMDD-HHMMSS-hash`). Packaging
revisions (`-1`, `-2`, …) may differ between platforms; the upstream part may
not. The client refuses to talk to a mux server with a different protocol
version. Note that an *already running* mux server keeps its old version after
an upgrade: check with `ssh server pgrep -a wezterm-mux` /
`wezterm-portable status`, and restart it when convenient
(`wezterm cli --prefer-mux list` on the server, then exit its panes, or
`pkill -f wezterm-mux-server` — this ends the sessions).

## Upgrading and rolling back

Upgrades never stop running mux servers or their processes: the packages have
no maintainer scripts, and rootless versions are installed side by side and
switched with an atomic symlink.

* Native: install the newer file as above. Roll back by downloading the older
  release's file: `sudo pacman -U <old>.pkg.tar.zst` /
  `sudo apt install --allow-downgrades ./<old>.deb`.
* Rootless: `wezterm-portable fetch [TAG]`, `wezterm-portable rollback`,
  `wezterm-portable list`, `wezterm-portable use <id>`. The three most recent
  versions are kept (`WEZTERM_PORTABLE_KEEP`); versions with running processes
  are never pruned.

Upgrade both sides from the same release. All previous releases stay available
for rollback.

## Uninstalling

* Arch: `sudo pacman -R wezterm-pinned` · Ubuntu: `sudo apt purge wezterm-pinned-headless`
* Rootless: `wezterm-portable uninstall` (refuses while processes run from the
  install unless `--force`; it never kills them). It removes the install
  directory and any `integrate` links; nothing else was created.
  WezTerm itself (any variant) may also keep runtime data in
  `~/.local/share/wezterm` (logs, and sockets when `XDG_RUNTIME_DIR` is unset)
  and your config in `~/.config/wezterm`; delete those yourself if wanted.

Maintenance, CI and release procedures: [docs/MAINTENANCE.md](docs/MAINTENANCE.md).
