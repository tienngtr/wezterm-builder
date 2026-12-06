#!/usr/bin/env bash
# build-windows.sh <upstream-src> <outdir>
#
# Runs in Git Bash on a GitHub-hosted Windows runner (MSVC toolchain, Strawberry
# Perl for openssl-src, 7-Zip). Compiles the client binaries and produces the
# portable zip: no installer, nothing written outside the unzipped folder except
# WezTerm's own runtime/cache directories (see README.txt in the zip).
#
# Env: REVISION (packaging revision, shared by all platforms), GITHUB_* (provenance).
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
. "$HERE/lib.sh"

src=$(cd "$1" && pwd) out=$2
mkdir -p "$out"; out=$(cd "$out" && pwd)
rev=${REVISION:?}
export CARGO_NET_RETRY=10 CARGO_TERM_COLOR=never CARGO_INCREMENTAL=0
# openssl-src needs a complete Perl; Git Bash's is not (same as upstream CI).
export PATH="/c/Strawberry/perl/bin:$PATH"
py=$(command -v python3 || command -v python)

upstream_version=$(cat "$src/.tag")
pkgver=$(pkg_version_of "$upstream_version")
crates=(wezterm wezterm-gui wezterm-mux-server strip-ansi-escapes)

log "toolchain"
retry 3 rustup update stable --no-self-update
rustup default stable
retry 3 rustup component add llvm-tools
rustc --version; cargo --version

log "compiling ${crates[*]}"
pkgargs=(); for c in "${crates[@]}"; do pkgargs+=(-p "$c"); done
(cd "$src" && retry 3 cargo fetch --locked)
# upstream .cargo/config.toml sets +crt-static for MSVC: no VC++ runtime needed.
(cd "$src" && cargo build --release --locked "${pkgargs[@]}")
rel=$src/target/release

# ------------------------------------------------------- imported DLLs check
# Everything must come from Windows itself: no VC++ redistributable, no
# OpenSSL/libgit2/zlib DLLs. (conpty.dll and ANGLE/Mesa are loaded at runtime
# from the zip.)
log "checking imported DLLs"
objdump=$(ls "$(rustc --print sysroot)"/lib/rustlib/*/bin/llvm-objdump.exe | head -n1)
dlls=$(for c in "${crates[@]}"; do "$objdump" -p "$rel/$c.exe" | sed -n 's/^ *DLL Name: *//p'; done | tr 'A-Z' 'a-z' | tr -d '\r' | sort -u)
echo "$dlls"
bad=$(grep -E '^(vcruntime|msvcp|ucrtbase|api-ms-win-crt-|libssl|libcrypto|libgit2|libssh2|zlib|libz)' <<<"$dlls" || true)
[[ -z $bad ]] || die "non-system DLLs imported: $bad"
for d in $dlls; do
  [[ -e /c/Windows/System32/$d || $d == api-ms-win-* || $d == ext-ms-* ]] || die "imported DLL not part of Windows: $d"
done

# ---------------------------------------------------------------- stage
id=$pkgver-$rev
dir=$out/stage/wezterm-pinned-$id
rm -rf "$out/stage"; mkdir -p "$dir/mesa"
log "assembling $dir"
for c in "${crates[@]}"; do cp "$rel/$c.exe" "$dir/"; done
cp "$src/assets/windows/conhost/conpty.dll" "$src/assets/windows/conhost/OpenConsole.exe" \
   "$src/assets/windows/angle/libEGL.dll" "$src/assets/windows/angle/libGLESv2.dll" "$dir/"
cp "$rel/mesa/opengl32.dll" "$dir/mesa/"
mkdir -p "$dir/licenses"
cp "$src/LICENSE.md" "$dir/"
cp -r "$src/licenses/." "$dir/licenses/"
repo=${GITHUB_REPOSITORY:-tienngtr/wezterm-builder}
"$HERE/gen-remote-lua.sh" "$HERE/wezterm-remote" "$repo" > "$dir/wezterm_remote.lua"
cat > "$dir/wezterm.lua.example" <<'EOF'
-- Rename to wezterm.lua (in this folder) and edit. A wezterm.lua next to
-- wezterm.exe takes precedence over %USERPROFILE%\.wezterm.lua.
local wezterm = require 'wezterm'
local remote = dofile(wezterm.executable_dir .. '/wezterm_remote.lua')
local config = wezterm.config_builder()

config.ssh_domains = {
  -- remote_address: host[:port] or a Host alias from %USERPROFILE%\.ssh\config
  remote.ssh_domain('myserver', { remote_address = 'server.example.com', username = 'me' }),
}

-- Only if it fails with "The OpenGL implementation is too old" (VMs and machines
-- without a GPU driver): OpenGL through the bundled ANGLE (Direct3D, software
-- fallback included).
-- config.prefer_egl = true

-- Optional: open the remote session directly when starting wezterm-gui.exe
-- config.default_gui_startup_args = { 'connect', 'myserver' }

return config
EOF
cat > "$dir/README.txt" <<EOF
wezterm-pinned $id for Windows x86-64 (portable client)
WezTerm $upstream_version, built by https://github.com/$repo

No installation: unzip anywhere (also a USB drive) and run wezterm-gui.exe.

Connect to your Ubuntu 24.04 server (sessions persist on the server):
  1. Rename wezterm.lua.example to wezterm.lua and set your server.
  2. wezterm-gui.exe connect myserver   (or set default_gui_startup_args)
The first connect installs the matching server into ~/.wezterm-server on the
host if it is missing (downloaded by the server from the GitHub release; see
wezterm_remote.lua). Key, agent or password authentication all work; unknown
host keys are confirmed in the window. A running mux server of another
version is reported, never stopped.

Files written outside this folder (delete them to leave no trace):
  %USERPROFILE%\.local\share\wezterm   logs and the GUI's socket
  %LOCALAPPDATA%\wezterm               cache
and, only if you create them, %USERPROFILE%\.ssh\known_hosts entries.
EOF

# ---------------------------------------------------------------- buildinfo
info=$out/buildinfo-windows.json
"$py" - "$info" <<EOF
import json, sys
json.dump({
  "platform": "windows",
  "revision": int("$rev"),
  "upstream_commit": "$(git -C "$src" rev-parse HEAD)",
  "upstream_version": "$upstream_version",
  "package_version": "$pkgver-$rev",
  "packaging_commit": "${GITHUB_SHA:-unknown}",
  "workflow_run": "${GITHUB_SERVER_URL:-}/${GITHUB_REPOSITORY:-}/actions/runs/${GITHUB_RUN_ID:-}",
  "container_image": "${BUILD_IMAGE:-unknown}",
  "os": "${ImageOS:-windows} ${ImageVersion:-}",
  "rustc": "$(rustc --version)",
  "cargo_features": "",
  "crates": "${crates[*]}",
  "build_date": "$(date -u +%Y-%m-%dT%H:%M:%SZ)",
  "imported_dlls": """$dlls""".split(),
}, open(sys.argv[1], "w"), indent=2)
EOF
cp "$info" "$dir/BUILDINFO.json"

# ---------------------------------------------------------------- zip
pkgdir=$out/packages; mkdir -p "$pkgdir"
zip=wezterm-pinned-$id-windows-x86_64.zip
(cd "$out/stage" && 7z a -tzip -mx=9 "$pkgdir/$zip" "wezterm-pinned-$id" >/dev/null)
cp "$info" "$pkgdir/"
ls -la "$pkgdir"
