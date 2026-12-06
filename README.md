# wezterm-builder

Synchronized [WezTerm](https://github.com/wezterm/wezterm) packages for a remote
multiplexing setup, built from one pinned upstream commit:

| Target | Native package | Rootless |
|---|---|---|
| Arch Linux x86-64 (GUI client) | `wezterm-pinned-<ver>-<rel>-x86_64.pkg.tar.zst` | `wezterm-pinned-<ver>-<rel>-x86_64.AppImage`, `wezterm-pinned-<ver>-<rel>-arch-x86_64-portable.tar.xz` |
| Windows x86-64 (GUI client, portable) | | `wezterm-pinned-<ver>-<rel>-windows-x86_64.zip` (unzip and run) |
| Ubuntu 24.04 x86-64 (headless mux server) | `wezterm-pinned-headless_<ver>-<rel>_amd64.deb` | `wezterm-pinned-<ver>-<rel>-ubuntu24.04-x86_64-portable.tar.xz` (installed automatically by `wezterm-remote`) |

Every [release](https://github.com/tienngtr/wezterm-builder/releases/latest) contains
the complete, tested set for both platforms, plus `SHA256SUMS`, `manifest.json`
(upstream commit, packaging revision, build environment) and GitHub
build-provenance attestations. **Client and server must run the same upstream
version**; taking both from the latest release (or letting `wezterm-remote`
pick the server) guarantees it.

Upstream source is not modified. The Ubuntu packages contain only `wezterm`
(CLI), `wezterm-mux-server` and `strip-ansi-escapes`: no GUI and no GUI
library dependencies.

## Recommended setup (cleanest)

* **Client (Arch)**: the pacman package, or the AppImage if you prefer one file
  and no root.
* **Server (Ubuntu 24.04)**: nothing to do by hand. `wezterm-remote` (shipped
  with the client) installs the matching server into `~/.wezterm-server` on
  first connect, like VS Code Remote-SSH, and upgrades it when the client is
  upgraded. Root is never needed on the server.

Everything WezTerm writes, and how to remove it:

| | Client | Server |
|---|---|---|
| Program | pacman-owned files (`pacman -Rns wezterm-pinned`), or the AppImage file | `~/.wezterm-server` (`wezterm-remote uninstall <host>`) |
| Config | `~/.config/wezterm/wezterm.lua` (yours), or `<AppImage>.config/` | none |
| Runtime (socket, logs) | `/run/user/<uid>/wezterm` (memory, gone at reboot) | same |
| Cache | `~/.cache/wezterm` | same (removed by `wezterm-remote uninstall`) |
| Only if used | `~/.local/share/wezterm` (palette/emoji history, plugins) | never |

`loginctl enable-linger` is **not** needed on Ubuntu's defaults
(`KillUserProcesses=no`): after you log out, the session stays open while the
mux server runs, so its socket in `/run/user/<uid>` survives and reconnecting
works (verified with real systemd/logind/sshd, `tests/run.sh ubuntu-logind`).
It is only needed if the server sets `KillUserProcesses=yes`.

## Install the client (Arch)

Download from the release page or with the GitHub CLI and verify:

```sh
gh release download -R tienngtr/wezterm-builder -p '*.pkg.tar.zst' -p SHA256SUMS   # or -p '*.AppImage'
sha256sum -c --ignore-missing SHA256SUMS
```

**pacman package** (replaces `extra/wezterm` if installed):
`sudo pacman -U wezterm-pinned-*.pkg.tar.zst`.

Compared with Arch's own `extra/wezterm`, apart from the upstream commit it is
built from:
* added: `wezterm-remote` and `/usr/share/doc/wezterm-pinned/BUILDINFO.json`;
* missing: the Nautilus "Open in WezTerm" extension and the upstream README;
* package name `wezterm-pinned` (`provides`/`conflicts` `wezterm`, so packages
  depending on `wezterm` are satisfied; `pacman -Q wezterm` does not find it);
* dependencies: any font (`ttf-font`) instead of `ttf-jetbrains-mono` and
  `ttf-roboto`; libssh2 and zstd are built in. Same binaries, completions,
  desktop entry and `/etc/profile.d/wezterm.sh`; both builds keep the built-in
  fonts and the `distro-defaults` feature.

**AppImage**: `chmod +x wezterm-pinned-*.AppImage` and run it (`./wezterm-pinned-*.AppImage`
starts the GUI; any `wezterm` subcommand works, e.g. `… cli list`).
* Needs `fuse3` (or run with `--appimage-extract-and-run`), Mesa/GPU drivers,
  and the host libraries listed as `appimage_depends` in `buildinfo-arch.json`
  (X11/Wayland, fontconfig and at least one font). libgit2 and OpenSSL are
  bundled, so Arch upgrades of those cannot break it.
* Portable config: put it in `<name>.AppImage.config/wezterm/wezterm.lua` next
  to the file. Otherwise `~/.config/wezterm/wezterm.lua` is used.
* `wezterm-remote` is inside: `./WezTerm.AppImage wezterm-remote …`, or create a
  symlink named `wezterm-remote` pointing to the AppImage. In WezTerm's own
  panes and in `proxy_command`, plain `wezterm-remote` works.
* Nothing is integrated into menus; for a launcher entry add a `.desktop` file
  yourself (`Exec=/path/to/WezTerm.AppImage`).
* Upgrade: download the new file. Roll back: keep the old one. Uninstall: delete it.

**Rootless tarball** (alternative to the AppImage): see [Rootless bundles](#rootless-bundles).

## Windows client (portable, no installation)

For working on the server from a Windows machine, including one you cannot
install software on: unzip `wezterm-pinned-<ver>-<rel>-windows-x86_64.zip`
anywhere (a USB drive works) and run `wezterm-gui.exe`. No VC++ runtime or
other software is needed.

1. Rename `wezterm.lua.example` (in the unzipped folder) to `wezterm.lua` and
   set your server; a `wezterm.lua` next to `wezterm.exe` takes precedence
   over `%USERPROFILE%\.wezterm.lua`:

   ```lua
   local wezterm = require 'wezterm'
   local remote = dofile(wezterm.executable_dir .. '/wezterm_remote.lua')
   local config = wezterm.config_builder()
   config.ssh_domains = {
     remote.ssh_domain('myserver', { remote_address = 'server.example.com', username = 'me' }),
   }
   -- config.default_gui_startup_args = { 'connect', 'myserver' }  -- connect on start
   return config
   ```

2. `wezterm-gui.exe connect myserver`. You get the same sessions as from the
   Arch client.

`wezterm_remote.lua` makes an SSH domain whose remote command is the same
server script `wezterm-remote` uses, over WezTerm's built-in SSH client
(so password prompts and host-key confirmation work in the window; no
OpenSSH needed). If the server lacks the matching version, the server
downloads it from this repository's release itself (SHA-256 checked) into
`~/.wezterm-server`; a server without internet access needs one connect from
the Arch client (`wezterm-remote` can upload) or a manual install. Options:
`remote_address` (host[:port] or a `%USERPROFILE%\.ssh\config` alias),
`username`, `dir`, `assets`, `domain` (extra SshDomain fields); see the file.

On a VM or machine without a GPU driver, WezTerm may refuse to start with
"The OpenGL implementation is too old" (Windows' own OpenGL is 1.1 there).
Add `config.prefer_egl = true` (OpenGL through the bundled ANGLE on Direct3D,
which falls back to Windows' software renderer), or
`config.front_end = 'WebGpu'` with `config.webgpu_force_fallback_adapter = true`.
Both are tested on a GPU-less Windows runner; `front_end = 'Software'` does
not help in this build (the system `opengl32.dll` is already loaded).

Files written outside the folder (delete them to leave no trace):
`%USERPROFILE%\.local\share\wezterm` (logs, the GUI's socket) and
`%LOCALAPPDATA%\wezterm` (cache), plus `%USERPROFILE%\.ssh\known_hosts`
entries if you accept host keys.

## Connect to a server

### Automatic (recommended): `wezterm-remote`

Requirements: SSH key/agent authentication to the server (the GUI cannot show
password prompts here), `bash`, `tar` and `xz` on the server (standard on
Ubuntu). Connect once with plain `ssh` first to accept the host key.

`~/.config/wezterm/wezterm.lua`:

```lua
local wezterm = require 'wezterm'
local config = wezterm.config_builder()
config.unix_domains = {
  -- 'myserver' is anything ssh accepts: a ~/.ssh/config alias or user@host
  { name = 'myserver', proxy_command = { 'wezterm-remote', 'proxy', 'myserver' } },
}
return config
```

Then `wezterm connect myserver`. What happens on connect:

1. **Normal connect**: one SSH connection running the server's
   `wezterm cli proxy`. The mux server is started on first use and keeps your
   tabs and processes when you disconnect; `wezterm connect myserver`
   re-attaches.
2. **First connect, or after a client upgrade**: one extra connection checks
   the server. If the matching version is missing, it is downloaded *on the
   server* from this repository's GitHub release and its SHA-256 checked.
   If the server cannot download, the client downloads and uploads it
   instead (cached in `~/.cache/wezterm-remote`). It installs into
   `~/.wezterm-server`, keeping older versions that still run.
3. **A mux server of a different version is still running** (from before an
   upgrade): the connection is refused with an explanation and the old server
   is left running with your sessions. Use a matching client, or end it when
   convenient: `ssh myserver pkill -u '$USER' -f wezterm-mux-server`.

Because it uses OpenSSH, everything in `~/.ssh/config` applies (`ProxyJump`,
`ControlMaster`, `Compression`, `ServerAliveInterval`, …).

Other commands:

```sh
wezterm-remote cli myserver list                    # wezterm cli against the remote mux (scripts, agents)
wezterm-remote cli myserver spawn -- htop
wezterm-remote install myserver                     # install/verify only; prints the server path
wezterm-remote status myserver                      # installed versions, running mux servers
wezterm-remote uninstall myserver [--force]         # remove ~/.wezterm-server and WezTerm's cache there
```

Settings (environment): `WEZTERM_REMOTE_DIR` (server directory, default
`~/.wezterm-server`), `WEZTERM_REMOTE_ASSETS` (a URL or local directory with
release assets and `SHA256SUMS`, e.g. for servers and clients without GitHub
access), `WEZTERM_REMOTE_SSH` (ssh command).

### Manual: SSH domain

With WezTerm's built-in SSH client (it can prompt for passwords), and the
server installed by hand (the `.deb`, or a rootless bundle):

```lua
config.ssh_domains = {
  {
    name = 'server',
    remote_address = 'server.example.com',
    username = 'me',
    multiplexing = 'WezTerm',
    -- Rootless bundle on the server (not on PATH): the output of
    -- `~/.wezterm-server/current/wezterm-portable path` there. Omit for the .deb.
    remote_wezterm_path = '/home/me/.wezterm-server/current/bin/wezterm',
  },
}
```

## Using WezTerm

### Connecting from inside the GUI

Every configured domain (`unix_domains` on Arch, `ssh_domains` on Windows) can
be attached without the command line:
* Command palette (`Ctrl+Shift+P`): **Attach Domain myserver** (and **Detach
  Domain**). The remote tabs open next to the local ones.
* Right-click the **+** (new tab) button: the launcher lists the domains.
* A key: `config.keys = { { key = 'm', mods = 'CTRL|SHIFT', action = wezterm.action.AttachDomain 'myserver' } }`.
* Straight into the server on start: `config.default_gui_startup_args = { 'connect', 'myserver' }`,
  or a desktop entry/shortcut running `wezterm connect myserver`.

Only servers in the config are offered; there is no prompt for an arbitrary host.

### Working from another machine

The sessions live on the server; any client of the **same upstream version**
can attach (several at once). Without installing anything:
* Linux x86-64 with a current distro (the AppImage needs a glibc at least as
  new as Arch's at build time): the AppImage plus its portable config folder
  `<name>.AppImage.config/wezterm/wezterm.lua`, e.g. on a USB stick.
* Windows: the [portable zip](#windows-client-portable-no-installation).
* Anything else with only `ssh`: no interactive attach. `wezterm cli list`,
  `get-text --pane-id N`, `send-text` and `spawn` work on the server
  (`~/.wezterm-server/current/bin/wezterm cli …`).

Afterwards, delete `~/.cache/wezterm` and `~/.cache/wezterm-remote` (Linux) or
the two folders listed in the Windows section to leave no trace.

### Fonts

Fonts are rendered by the client; configure them in the client's
`wezterm.lua` (the server needs nothing):

```lua
config.font = wezterm.font 'Fira Code'               -- an installed family
config.font_size = 12.0
config.font = wezterm.font_with_fallback { 'Fira Code', 'Noto Sans CJK JP' }
config.font = wezterm.font('JetBrains Mono', { weight = 'Medium' })
config.harfbuzz_features = { 'calt=0', 'clig=0', 'liga=0' }  -- no ligatures
```

* `wezterm ls-fonts --list-system` lists the families WezTerm sees;
  `wezterm ls-fonts` shows which font each glyph comes from.
* Install fonts as usual (`pacman -S ttf-…`, `~/.local/share/fonts`, or
  Windows font install). The config reloads on save.
* Missing fonts fall back to the built-in JetBrains Mono; Nerd Font symbols and
  Noto emoji are always available as built-in fallbacks.

### Scrollback, search and full-screen programs

* WezTerm's own scrollback: `Shift+PageUp`/`Shift+PageDown`, the mouse wheel,
  or `Shift`+wheel while a program captures the mouse. Lines are cached on the
  client, so this is fast even over a slow link.
* Search: `Ctrl+Shift+F`. Keyboard selection/copy: copy mode, `Ctrl+Shift+X`.
* Programs that redraw in place or use the alternate screen (editors,
  `htop`, coding agents such as Claude Code) scroll their own history: every
  wheel step goes to the remote program and the redrawn screen comes back, so
  it costs a network round trip per step. Their output in WezTerm's scrollback
  is often garbled (leftovers of redraws). This is the same in tmux and
  Zellij; WezTerm has no advantage there. For long agent output, prefer the
  program's own scrolling or read it from a file with `less` on the server.
* Typing over high latency: WezTerm can predict your input locally before the
  server answers (`local_echo_threshold_ms` on the domain); tmux and Zellij
  have no equivalent.

## Install the server by hand (optional)

**Ubuntu 24.04 `.deb`** (headless, needs root):

```sh
gh release download -R tienngtr/wezterm-builder -p '*.deb' -p SHA256SUMS
sha256sum -c --ignore-missing SHA256SUMS && sudo apt install ./wezterm-pinned-headless_*.deb
```

`wezterm-remote` uses a matching `wezterm` on the server's `PATH` (the `.deb`)
instead of installing its own.

### Rootless bundles

```sh
tar xJf wezterm-pinned-*-portable.tar.xz
./wezterm-pinned-*/wezterm-portable install
```

Everything goes into **one directory**: `~/.wezterm-server` for the Ubuntu
(headless) bundle, `~/.wezterm-client` for the Arch (GUI) bundle (override with
`WEZTERM_PORTABLE_ROOT`; installs made by earlier releases in
`~/.local/share/wezterm-portable` keep being used). Nothing else in your home
is touched, so deleting that directory is a complete cleanup.

* Binaries: `<dir>/current/bin/`; `wezterm-portable path` prints the `wezterm` one.
* The manager: `<dir>/current/wezterm-portable` (below: `wezterm-portable`).
* Optional desktop/shell integration: `wezterm-portable integrate` (or
  `install --integrate`) adds symlinks back into that directory (commands in
  `~/.local/bin`, terminfo, bash completion, and for the Arch bundle a desktop
  entry and icon); `wezterm-portable unintegrate` removes them.
* Upgrade: `wezterm-portable fetch [TAG]` (latest release for the same
  platform, SHA-256 checked). Rollback: `wezterm-portable rollback`,
  `list`, `use <id>`. The three most recent versions are kept
  (`WEZTERM_PORTABLE_KEEP`); versions with running processes are never pruned.
* Uninstall: `wezterm-portable uninstall` (refuses while processes run from
  the install unless `--force`; it never kills them).
* Shell integration (optional): `source <dir>/current/share/wezterm/shell-integration/wezterm.sh`.

### Runtime dependencies

Native packages declare them. For rootless bundles the list is in the bundle's
`BUNDLE` file (`DEPENDS=`):

* Arch: `fontconfig glibc hicolor-icon-theme libgcc libgit2 libglvnd libx11 libxcb libxkbcommon libxkbcommon-x11 openssl ttf-font wayland xcb-util xcb-util-image zlib`
  (`ttf-font` = any font package, e.g. `ttf-dejavu`). Mesa or a GPU driver is needed for the GUI.
* Ubuntu 24.04: only base libraries: `libc6 libgcc-s1 libssl3t64 zlib1g`.

Fonts (JetBrains Mono, Nerd Font symbols, Noto emoji, Roboto) are compiled into
`wezterm-gui`; fontconfig still needs one system font.

## Versions and upgrades

```sh
wezterm --version                     # client
wezterm-remote status myserver        # server (or: ssh server wezterm --version)
```

The strings must be identical (`wezterm YYYYMMDD-HHMMSS-hash`). Every release
rebuilds both platforms with one packaging revision, so client and server files
of a release always carry the same suffix (`…-1`, `…-2`, …). Upgrades never stop running mux servers:
the packages have no maintainer scripts and rootless versions are installed
side by side. A running mux server keeps its version until restarted, and a
client of another version cannot attach to it (`wezterm-remote` says so).

Native rollback: install the older release's file
(`sudo pacman -U <old>.pkg.tar.zst`, `sudo apt install --allow-downgrades ./<old>.deb`).
All previous releases stay available.

## Headless access without `wezterm-remote`

`wezterm cli` ignores `unix_domains.proxy_command` (it connects before reading
the config). Run it on the server over ssh instead, or bridge a local socket:

```sh
socat UNIX-LISTEN:$XDG_RUNTIME_DIR/server.sock,fork \
  EXEC:"ssh -T server /home/me/.wezterm-server/current/bin/wezterm cli --prefer-mux proxy" &
WEZTERM_UNIX_SOCKET=$XDG_RUNTIME_DIR/server.sock wezterm cli list
```

Maintenance, CI and release procedures: [docs/MAINTENANCE.md](docs/MAINTENANCE.md).
