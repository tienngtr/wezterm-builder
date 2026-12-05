# Maintenance

## Layout

| Path | Purpose |
|---|---|
| `upstream.env` | The pinned upstream commit. Only changed by a human (directly or via the `upstream_ref` release input). |
| `scripts/fetch-source.sh` | Shallow-fetches exactly that commit + submodules, writes upstream's `.tag` version file. |
| `scripts/build.sh` | In the platform container: installs build deps via upstream's `get-deps`, compiles once, assembles a stage tree, resolves runtime deps, writes `buildinfo-<platform>.json`, then calls the packagers. |
| `scripts/package-{arch,ubuntu,portable}.sh`, `packaging/arch/PKGBUILD` | Native package and rootless bundle from the same stage tree. |
| `scripts/wezterm-portable` | Rootless install/upgrade/rollback/uninstall manager shipped in every bundle. |
| `scripts/release.py` | Release planning (versions/revisions) and assembly (merging rebuilt and reused assets, manifest, checksums). |
| `tests/run.sh <suite> <assets>` | Runs one test suite in fresh containers; `tests/compat.sh` is the weekly check. |

## Versions

* **Upstream version**: wezterm's own `YYYYMMDD-HHMMSS-hash` for the pinned commit
  (what `wezterm --version` prints). Package version: same with `.` separators.
* **Packaging revision**: per platform (`pkgrel` on Arch, Debian revision on Ubuntu).
  Resets to 1 when the upstream commit changes; incremented only for the
  platform being rebuilt.
* **Release tag**: `<upstream version>-arch<A>-ubuntu<U>`. Each release contains
  the full current set; assets of a platform that was not rebuilt are copied
  unchanged from the previous release (their `built_in_release` in
  `manifest.json` says where they were built). The newest release is always
  marked *Latest*.

## Workflows

**release** (Actions → release → Run workflow):

* `platforms`: `all`, `arch` or `ubuntu`. Partial rebuilds always keep the
  upstream commit of the latest release.
* `upstream_ref`: (only with `all`) branch, tag or SHA to build; after a
  successful publish the workflow commits the new SHA to `upstream.env`.
* `publish`: uncheck to build and test without releasing.

Pipeline: plan → build (one container job per rebuilt platform, no
duplicated compilation) → assemble (adds reused assets from the latest
release) → test (6 suites in parallel, fresh containers) → publish (draft,
upload, attest provenance, then mark latest). Any failure stops before
publishing.

CLI equivalents:

```sh
gh workflow run release.yml -R tienngtr/wezterm-builder                       # full, pinned commit
gh workflow run release.yml -R tienngtr/wezterm-builder -f platforms=arch     # Arch-only rebuild
gh workflow run release.yml -R tienngtr/wezterm-builder -f upstream_ref=<sha> # upgrade upstream
```

**arch-compat** (Mondays 04:23 UTC, or manual): downloads the latest release
and runs `arch-native`, `arch-portable` and `e2e-native` on a freshly
`pacman -Syu`'d Arch container. Verdicts:

| Verdict | Meaning | Action |
|---|---|---|
| compatible | all passed | none |
| incompatible | missing/unresolvable library, unsatisfiable dependency or symbol error, reproduced on a second fresh run | calls **release** with `platforms=arch` (new pkgrel, same upstream) |
| inconclusive | network/mirror failures persisted through retries | warning only; next week retries |
| failed | other test failures | workflow fails (e-mail notification); investigate |

Use `force_rebuild` to rebuild Arch manually from this workflow.

## Changing the pinned upstream revision

1. Pick a commit whose upstream Linux CI is green
   (`gh api repos/wezterm/wezterm/commits/<sha>/check-runs`).
2. Either run **release** with `upstream_ref=<sha>`, or edit `upstream.env`,
   push, and run **release** with `platforms=all`.
3. After the release, upgrade both client and server, then restart the mux
   server when convenient (old servers keep running the old version).

## Test suites

| Suite | Checks |
|---|---|
| `arch-native` | pacman dependency resolution, `ldd`, `--version` of every binary, files (desktop, license, profile.d), mux server as unprivileged user, GUI smoke (Xvfb + Mesa), reinstall and removal while the mux server keeps running, clean removal |
| `arch-portable` | only the bundle's declared deps installed; default install writes only its own directory; `integrate`/`unintegrate` links; install/upgrade/rollback/remove/uninstall as unprivileged user, home directory file set restored afterwards; auto-started mux server runs from the installed version and survives every step; GUI smoke; desktop entry, terminfo |
| `ubuntu-native` | Depends contains no GUI libraries, no `wezterm-gui`; same install/run/reinstall/removal checks, headless |
| `ubuntu-portable` | as `arch-portable`, headless |
| `e2e-native` / `e2e-portable` | Ubuntu sshd container with the deb / rootless bundle; Arch client: version equality, remote pane via mux protocol over SSH, command execution, disconnect, reconnect to the same pane/shell PID/scrollback, then the GUI (`wezterm connect`, SSH domain) attaches the existing remote pane, drives it, disconnects, session persists |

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
* No build cache: builds are rare and a cold Arch build fits comfortably in the
  job timeout.
* GitHub disables scheduled workflows after 60 days without repository
  activity; the weekly job re-enables itself through the API (if that ever
  stops working, re-enable it in the Actions tab).

## Known limitations

* Upstream quirks at the pinned revision: `wezterm-gui --version` prints a
  placeholder (use `wezterm --version`); `wezterm cli` ignores
  `unix_domains.proxy_command` (see README for the socat bridge).

* x86-64 only. Windows is not built; adding it means a `windows` entry in the
  build matrix running upstream's `ci/deploy.sh`-style packaging (zip +
  `ci/windows-installer.iss`) and a platform key in `scripts/release.py`.
* GUI tests use Xvfb with Mesa software rendering; Wayland and real GPUs are
  not exercised.
* The weekly check only covers Arch. Ubuntu 24.04 is a stable release; rebuild
  it manually if ever needed (`platforms=ubuntu`).
* Native packages conflict with `extra/wezterm` (same file paths).
* Upgrading never restarts a running mux server; it keeps the old version until
  restarted manually.
