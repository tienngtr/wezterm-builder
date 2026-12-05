#!/usr/bin/env bash
# package-appimage.sh <stage> <outdir> <version-rev> <libs-to-bundle...>
# Repackages the Arch stage tree (no recompilation) as a single-file AppImage.
# Libraries given as arguments (absolute paths, usually libgit2/openssl and
# their dependencies) are bundled and found via RUNPATH ($ORIGIN), so nothing
# leaks into the environment of child processes; graphics, X11/Wayland, font
# and C runtime libraries come from the host.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
. "$HERE/lib.sh"
stage=$1 out=$2 version=$3; shift 3

# Pinned AppImage runtime (static, FUSE 3; also supports --appimage-extract-and-run).
RUNTIME_URL=https://github.com/AppImage/type2-runtime/releases/download/20251108/runtime-x86_64
RUNTIME_SHA256=2fca8b443c92510f1483a883f60061ad09b46b978b2631c807cd873a47ec260d

is_elf() { cmp -s -n 4 "$1" <(printf '\177ELF'); }
work=$(mktemp -d); app=$work/AppDir
mkdir -p "$app/usr/lib"
cp -a "$stage/bin" "$app/usr/bin"
cp -a "$stage/share" "$app/usr/share"
for lib in "$@"; do cp -L "$lib" "$app/usr/lib/$(basename "$lib")"; done
for f in "$app"/usr/bin/*; do
  if is_elf "$f"; then patchelf --set-rpath '$ORIGIN/../lib' "$f"; fi
done
for f in "$app"/usr/lib/*; do patchelf --set-rpath '$ORIGIN' "$f"; done
install -m755 "$HERE/../packaging/appimage/AppRun" "$app/AppRun"
cp "$stage/share/applications/org.wezfurlong.wezterm.desktop" "$app/"
cp "$stage/share/icons/hicolor/128x128/apps/org.wezfurlong.wezterm.png" "$app/"
ln -s org.wezfurlong.wezterm.png "$app/.DirIcon"

# Every bundled binary must resolve its libraries inside the AppDir or on the host.
for f in "$app"/usr/bin/* "$app"/usr/lib/*; do
  is_elf "$f" || continue
  if ldd "$f" | grep -q 'not found'; then die "$f: unresolved libraries"; fi
done

retry 5 curl -fsSL -o "$work/runtime" "$RUNTIME_URL"
echo "$RUNTIME_SHA256  $work/runtime" | sha256sum -c --quiet - || die "AppImage runtime checksum mismatch"
mksquashfs "$app" "$work/fs.squashfs" -root-owned -noappend -comp zstd -Xcompression-level 19 -quiet
name=wezterm-pinned-$version-x86_64.AppImage
cat "$work/runtime" "$work/fs.squashfs" > "$out/$name"
chmod 755 "$out/$name"
rm -rf "$work"
log "built $name"
