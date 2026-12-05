#!/usr/bin/env bash
# build.sh <platform> <upstream-src> <outdir>
#
# Runs as root inside the platform's container (archlinux:latest or
# ubuntu:24.04). Compiles once, assembles a prefix-independent staging tree,
# then produces both the native package and the portable bundle from it.
#
# Env: ARCH_REV / UBUNTU_REV (packaging revision), GITHUB_* (provenance).
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
. "$HERE/lib.sh"

platform=$1 src=$(realpath "$2") out=$(realpath -m "$3")
mkdir -p "$out"
export CARGO_NET_RETRY=10 CARGO_TERM_COLOR=never CARGO_INCREMENTAL=0

case $platform in
  arch)
    rev=${ARCH_REV:?}
    crates=(wezterm wezterm-gui wezterm-mux-server strip-ansi-escapes)
    features=(--features wezterm-gui/distro-defaults)
    ;;
  ubuntu)
    rev=${UBUNTU_REV:?}
    # Headless: no wezterm-gui, so no GUI libraries are linked or required.
    crates=(wezterm wezterm-mux-server strip-ansi-escapes)
    features=()
    ;;
  *) die "unknown platform $platform" ;;
esac

upstream_version=$(cat "$src/.tag")
pkgver=$(pkg_version_of "$upstream_version")

log "installing build dependencies ($platform)"
case $platform in
  arch)
    retry 5 pacman -Syu --noconfirm --needed git base-devel python patchelf squashfs-tools
    # Reuse upstream's dependency list (also installs cargo/rust).
    (cd "$src" && retry 3 ./get-deps)
    ;;
  ubuntu)
    export DEBIAN_FRONTEND=noninteractive
    retry 5 apt-get update -q
    retry 5 apt-get install -y -q --no-install-recommends ca-certificates curl git python3 build-essential
    # get-deps checks for a Rust toolchain, so install it first (rustup stable).
    if ! command -v cargo >/dev/null; then
      retry 5 sh -c 'curl --proto =https --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y --profile minimal --default-toolchain stable'
    fi
    export PATH=$HOME/.cargo/bin:$PATH
    (cd "$src" && retry 3 env CI=yes ./get-deps)
    ;;
esac
rustc --version; cargo --version

log "compiling ${crates[*]}"
pkgargs=(); for c in "${crates[@]}"; do pkgargs+=(-p "$c"); done
(cd "$src" && retry 3 cargo fetch --locked)
(cd "$src" && cargo build --release --locked "${pkgargs[@]}" "${features[@]}")

# ---------------------------------------------------------------- stage tree
stage=$out/stage
rm -rf "$stage"; mkdir -p "$stage"
log "assembling stage tree"
for c in "${crates[@]}"; do install -Dsm755 "$src/target/release/$c" -t "$stage/bin"; done
s=$stage/share
install -Dm644 "$src/assets/shell-completion/bash" "$s/bash-completion/completions/wezterm"
install -Dm644 "$src/assets/shell-completion/zsh" "$s/zsh/site-functions/_wezterm"
install -Dm644 "$src/assets/shell-completion/fish" "$s/fish/vendor_completions.d/wezterm.fish"
install -Dm644 "$src/assets/shell-integration/wezterm.sh" "$s/wezterm/shell-integration/wezterm.sh"
mkdir -p "$s/terminfo"
tic -x -o "$s/terminfo" "$src/termwiz/data/wezterm.terminfo"
install -Dm644 "$src/LICENSE.md" "$s/licenses/wezterm/LICENSE.md"
cp -r "$src/licenses/." "$s/licenses/wezterm/"
if [[ $platform == arch ]]; then
  # Client helper for automatic server deployment, pointed at this repository's releases.
  sed "s|^REPO=\${WEZTERM_REMOTE_REPO:-[^}]*}|REPO=\${WEZTERM_REMOTE_REPO:-${GITHUB_REPOSITORY:-tienngtr/wezterm-builder}}|" \
    "$HERE/wezterm-remote" > "$stage/bin/wezterm-remote"
  chmod 755 "$stage/bin/wezterm-remote"
  install -Dm755 "$src/assets/open-wezterm-here" "$stage/bin/open-wezterm-here"
  install -Dm644 "$src/assets/icon/terminal.png" "$s/icons/hicolor/128x128/apps/org.wezfurlong.wezterm.png"
  install -Dm644 "$src/assets/wezterm.desktop" "$s/applications/org.wezfurlong.wezterm.desktop"
  install -Dm644 "$src/assets/wezterm.appdata.xml" "$s/metainfo/org.wezfurlong.wezterm.appdata.xml"
fi

# --------------------------------------------------- runtime dependencies
log "resolving runtime dependencies"
needed=$(for f in "$stage"/bin/*; do { readelf -d "$f" 2>/dev/null || true; } | sed -n 's/.*(NEEDED).*\[\(.*\)\]/\1/p'; done | sort -u)
echo "$needed" > "$out/needed-sonames.txt"
case $platform in
  arch)
    # Map each linked soname to its owning package, plus libraries wezterm-gui
    # loads at runtime with dlopen (EGL/GL, wayland-egl) and the icon theme.
    deps=$(
      for so in $needed; do
        p=$(ldconfig -p | awk -v so="$so" '$1 == so { print $NF; exit }')
        [[ -n $p ]] || die "cannot resolve $so"
        pacman -Qqo "$p"
      done
      # fontconfig needs at least one system font even though fonts are built in.
      printf '%s\n' libglvnd wayland fontconfig hicolor-icon-theme ttf-font
    )
    deps=$(echo "$deps" | sort -u | tr '\n' ' ')

    split=$("$HERE/appimage-libs.sh" "$stage")
    appimage_libs=$(sed -n 's/^libs: //p' <<<"$split")
    appimage_deps=$(sed -n 's/^deps: //p' <<<"$split")
    log "AppImage bundles: $appimage_libs"
    ;;
  ubuntu)
    tmp=$(mktemp -d); mkdir -p "$tmp/debian"
    printf 'Source: wezterm\n\nPackage: wezterm\nArchitecture: any\n' > "$tmp/debian/control"
    cp -r "$stage/bin" "$tmp/bin"
    deps=$(cd "$tmp" && dpkg-shlibdeps -O -e bin/* | sed 's/^shlibs:Depends=//')
    rm -rf "$tmp"
    ;;
esac
echo "$deps" > "$out/depends.txt"
log "depends: $deps"

# ---------------------------------------------------------------- buildinfo
os_pretty=$(. /etc/os-release && echo "$PRETTY_NAME")
python3 - "$out/buildinfo-$platform.json" <<EOF
import json, sys
json.dump({
  "platform": "$platform",
  "revision": int("$rev"),
  "upstream_commit": "$(git -C "$src" rev-parse HEAD)",
  "upstream_version": "$upstream_version",
  "package_version": "$pkgver-$rev",
  "packaging_commit": "${GITHUB_SHA:-unknown}",
  "workflow_run": "${GITHUB_SERVER_URL:-}/${GITHUB_REPOSITORY:-}/actions/runs/${GITHUB_RUN_ID:-}",
  "container_image": "${BUILD_IMAGE:-unknown}",
  "os": "$os_pretty",
  "rustc": "$(rustc --version)",
  "cargo_features": "${features[*]}",
  "crates": "${crates[*]}",
  "build_date": "$(date -u +%Y-%m-%dT%H:%M:%SZ)",
  "linked_sonames": """$needed""".split(),
  "depends": """$deps""",
  "appimage_bundled_libs": """${appimage_libs:-}""".split(),
  "appimage_depends": """${appimage_deps:-}""",
}, open(sys.argv[1], "w"), indent=2)
EOF
install -Dm644 "$out/buildinfo-$platform.json" "$s/doc/wezterm-pinned/BUILDINFO.json"

# ---------------------------------------------------------------- packages
pkgdir=$out/packages; mkdir -p "$pkgdir"
"$HERE/package-$platform.sh" "$stage" "$pkgdir" "$pkgver" "$rev" "$deps"
"$HERE/package-portable.sh" "$stage" "$pkgdir" "$platform" "$pkgver-$rev" "$deps" "$upstream_version"
if [[ $platform == arch ]]; then
  # shellcheck disable=SC2086
  "$HERE/package-appimage.sh" "$stage" "$pkgdir" "$pkgver-$rev" $appimage_libs
fi
cp "$out/buildinfo-$platform.json" "$pkgdir/"
ls -la "$pkgdir"
