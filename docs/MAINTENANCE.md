# Maintenance

## Layout

| Path | Purpose |
|---|---|
| `upstream.env` | The pinned upstream commit. Only changed by a human (directly or via the `upstream_ref` release input). |
| `scripts/fetch-source.sh` | Shallow-fetches exactly that commit + submodules, writes upstream's `.tag` version file. |
| `scripts/build.sh` | In the platform container: installs build deps via upstream's `get-deps`, compiles once, assembles a stage tree, resolves runtime deps, writes `buildinfo-<platform>.json`, then calls the packagers. |
| `scripts/package-{arch,ubuntu,portable}.sh`, `packaging/arch/PKGBUILD` | Native package and rootless bundle from the same stage tree. |
| `scripts/wezterm-portable` | Rootless install/upgrade/rollback/uninstall manager shipped in every bundle. |
| `scripts/wezterm-remote` | Client helper (Arch package, tarball and AppImage): installs the matching rootless server on SSH hosts and proxies the mux protocol. Contains the server-side script it runs over ssh. |
| `scripts/package-appimage.sh`, `scripts/appimage-libs.sh`, `packaging/appimage/AppRun` | AppImage from the Arch stage tree: bundled-library selection, RUNPATH patching, pinned type2 runtime. |
| `scripts/build-windows.sh` | Windows client (Git Bash on a GitHub Windows runner): compiles, checks that only Windows' own DLLs are imported, produces the portable zip. |
| `scripts/gen-remote-lua.sh` | Generates `wezterm_remote.lua` for the Windows zip from the server script embedded in `wezterm-remote`. |
| `scripts/release.py` | Release planning (upstream version, revision) and assembly (manifest, checksums, notes). |
| `tests/run.sh <suite> <assets>` | Runs one test suite in fresh containers; `tests/compat.sh` is the weekly check. |
| `tests/repack.sh <assets> <out>` | Local development: rebuilds all packages from an existing release's stage trees with the current packaging scripts (no compilation), for testing packaging changes in minutes. |

## Versions

* **Upstream version**: wezterm's own `YYYYMMDD-HHMMSS-hash` for the pinned commit
  (what `wezterm --version` prints). Package version: same with `.` separators.
* **Packaging revision**: one number shared by all platforms (`pkgrel` on Arch,
  Debian revision on Ubuntu, suffix of bundles and the AppImage). Resets to 1
  when the upstream commit changes, otherwise +1 per release. Every release
  rebuilds every platform, so the numbers never diverge (an Arch-only fix also
  produces an identical-content Ubuntu build with the new number; that costs
  only CI time, and `wezterm-remote` does not reinstall servers for it since it
  matches on the upstream version).
* **Release tag**: `<upstream version>-<revision>`. Releases before 2026-12-06
  used `<upstream version>-arch<A>-ubuntu<U>` with per-platform revisions; the
  first shared revision continues from the higher one. The newest release is
  always marked *Latest*.

## Workflows

**release** (Actions → release → Run workflow):

* `upstream_ref`: branch, tag or SHA to build; after a successful publish the
  workflow commits the new SHA to `upstream.env`. Empty: the pinned commit.
* `publish`: uncheck to build and test without releasing.

Pipeline: plan → build (Arch and Ubuntu containers, Windows runner; no
duplicated compilation) → assemble → test (8 container suites in parallel,
plus the Windows suite) → publish (draft,
upload, attest provenance, then mark latest). Any failure stops before
publishing.

CLI equivalents:

```sh
gh workflow run release.yml -R tienngtr/wezterm-builder                       # rebuild, pinned commit
gh workflow run release.yml -R tienngtr/wezterm-builder -f upstream_ref=<sha> # upgrade upstream
```

**arch-compat** (Mondays 04:23 UTC, or manual): downloads the latest release
and runs `arch-native`, `arch-portable`, `arch-appimage` and `e2e-native` on a freshly
`pacman -Syu`'d Arch container. Verdicts:

| Verdict | Meaning | Action |
|---|---|---|
| compatible | all passed | none |
| incompatible | missing/unresolvable library, unsatisfiable dependency or symbol error, reproduced on a second fresh run | calls **release** (new shared revision, same upstream) |
| inconclusive | network/mirror failures persisted through retries | warning only; next week retries |
| failed | other test failures | workflow fails (e-mail notification); investigate |

Use `force_rebuild` to rebuild manually from this workflow.

## Changing the pinned upstream revision

1. Pick a commit whose upstream Linux CI is green
   (`gh api repos/wezterm/wezterm/commits/<sha>/check-runs`).
2. Either run **release** with `upstream_ref=<sha>`, or edit `upstream.env`,
   push, and run **release**.
3. After the release, upgrade both client and server, then restart the mux
   server when convenient (old servers keep running the old version).

## Test suites

| Suite | Checks |
|---|---|
| `arch-native` | pacman dependency resolution, `ldd`, `--version` of every binary, files (desktop, license, profile.d), mux server as unprivileged user, GUI smoke (Xvfb + Mesa), reinstall and removal while the mux server keeps running, clean removal |
| `arch-portable` | only the bundle's declared deps installed; default install writes only its own directory; `integrate`/`unintegrate` links; install/upgrade/rollback/remove/uninstall as unprivileged user, home directory file set restored afterwards; auto-started mux server runs from the installed version and survives every step; GUI smoke; desktop entry, terminfo |
| `ubuntu-native` | Depends contains no GUI libraries, no `wezterm-gui`; same install/run/reinstall/removal checks, headless |
| `ubuntu-portable` | as `arch-portable`, headless |
| `arch-appimage` | only the AppImage's declared host deps (no libgit2); runs via FUSE (falls back to extract-and-run where the container forbids FUSE, reported as SKIP); binaries resolve, libgit2/OpenSSL from the image; GUI smoke; portable config used; `wezterm-remote` on the panes' PATH; no AppImage variables leak into panes; writes nothing in `$HOME` except `~/.cache/wezterm` |
| `e2e-auto` | Ubuntu server without WezTerm; Arch client with `wezterm-remote`: first connect installs (downloaded on the server), remote pane, later connects silent, GUI via `unix_domains.proxy_command`, server footprint limited to `~/.wezterm-server`, `~/.cache/wezterm`, `/run/user`; a mux server of another version is reported and left running; upload fallback; uninstall restores the server home |
| `windows` (`windows-test.yml`, Windows runner, once with ANGLE and once with WebGpu since the runner has no GPU) | portable zip runs unpacked (no installation); versions; Ubuntu 24.04 sshd in WSL without WezTerm; GUI connects through `wezterm_remote.lua`'s SSH domain: the server installs the matching version by itself (from a local mirror), input typed through the GUI reaches the remote shell and output comes back; GUI exit keeps the session; a second connect re-attaches the same pane without reinstalling; files written on Windows limited to the folder, `%USERPROFILE%\.local\share\wezterm`, `%LOCALAPPDATA%\wezterm` |
| `ubuntu-logind` | (Podman, not in CI) systemd/logind/sshd as on a real server: the mux server and its `/run/user` socket survive logout without linger |
| `e2e-native` / `e2e-portable` | Ubuntu sshd container with the deb / rootless bundle; Arch client: version equality, remote pane via mux protocol over SSH, command execution, disconnect, reconnect to the same pane/shell PID/scrollback, then the GUI (`wezterm connect`, SSH domain) attaches the existing remote pane, drives it, disconnects, session persists |

E2E servers set `XDG_RUNTIME_DIR` for SSH sessions (as pam_systemd does).

Run locally (Docker or Podman): `DOCKER=podman tests/run.sh e2e-native <dir-with-release-assets>`.

## Design decisions affecting maintenance

* Standalone packaging repo, no fork: nothing to rebase; upstream's
  `get-deps`, `.tag` versioning and asset layout are reused.
* Upstream unit tests are not run (they would double compile time); validation
  targets the packaged artifacts instead.
* Arch builds use the current Arch toolchain (`rust` from the repos), Ubuntu
  uses rustup stable; both are recorded in `buildinfo-*.json`.
* Build features are upstream defaults (vendored fonts, bundled libssh2/zstd),
  plus `distro-defaults` (no update check) on Arch. Runtime dependencies are
  generated from the binaries' `NEEDED` entries (Arch: owning packages; Ubuntu:
  `dpkg-shlibdeps`) plus dlopen'ed/implicit ones (`libglvnd`, `wayland`,
  `ttf-font`). `libgit2` (soname bumps on upgrades) and `openssl` are the most
  likely sources of Arch ABI breaks; that is what the weekly check catches.
* AppImage: repackages the Arch binaries (no second compile). It bundles only
  libgit2, OpenSSL and libgit2's private dependencies (the sonames that change
  with Arch upgrades) and loads them via `RUNPATH=$ORIGIN/../lib`, so no
  `LD_LIBRARY_PATH` reaches child processes. Libraries a host library might
  also load (zstd, zlib, X11/Wayland, Mesa, fontconfig) come from the host, to
  avoid two versions of one soname in a process. The runtime is the pinned
  `AppImage/type2-runtime` release `20251108`, checked by SHA-256 in
  `package-appimage.sh`. Built with the current Arch glibc, so it targets
  up-to-date Arch only.
* `wezterm-remote` connects with one ssh connection when the host is known
  (stamp in `~/.cache/wezterm-remote/hosts`) and re-checks server-side anyway
  (exit 86 = install gone, 87 = mux server of another version). The server
  script never reads stdin before exec'ing `wezterm cli proxy`, so early mux
  bytes are not lost.
* No build cache: builds are rare and a cold Arch build fits comfortably in the
  job timeout.
* GitHub disables scheduled workflows after 60 days without repository
  activity; the weekly job re-enables itself through the API (if that ever
  stops working, re-enable it in the Actions tab).

## Known limitations

* Upstream quirks at the pinned revision: `wezterm-gui --version` prints a
  placeholder (use `wezterm --version`); `wezterm cli` ignores
  `unix_domains.proxy_command` (hence `wezterm-remote cli`); the AppImage
  portable `.config` directory is dropped by the `wezterm` launcher before the
  GUI reads its config (AppRun passes `--config-file` instead).
* `wezterm-remote` supports Ubuntu 24.04 x86-64 servers only, needs
  non-interactive SSH authentication for the GUI, and never replaces a running
  mux server of another version.

* x86-64 only. Windows: portable zip only (no installer, no winget). macOS is
  not built.
* The Windows GUI test runs on a runner without a GPU, so it renders with
  `prefer_egl = true` (ANGLE) and with WebGpu's fallback adapter; the default
  WGL/OpenGL path on real GPUs, password authentication and the Windows
  ssh-agent are not exercised. `front_end = 'Software'` does not work in this
  build (`wezterm-gui.exe` imports the system `opengl32.dll`, so the zip's
  `mesa\opengl32.dll` is never loaded).
* GUI tests use Xvfb with Mesa software rendering; Wayland and real GPUs are
  not exercised.
* The weekly check only covers Arch. Ubuntu 24.04 is a stable release; run
  **release** manually if it ever needs a rebuild.
* Native packages conflict with `extra/wezterm` (same file paths).
* Upgrading never restarts a running mux server; it keeps the old version until
  restarted manually.
