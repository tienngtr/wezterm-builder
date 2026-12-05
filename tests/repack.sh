#!/usr/bin/env bash
# repack.sh <release-assets-dir> <out-dir>
# Local development only: rebuild every package from the stage trees inside an
# existing release's portable bundles with the current packaging scripts, without
# compiling. The result can be fed to tests/run.sh. Not used for releases.
set -euo pipefail
REPO=$(cd "$(dirname "$0")/.." && pwd)
in=$(realpath "$1") out=$(realpath -m "$2")
DOCKER=${DOCKER:-docker}
mkdir -p "$out"
run() { $DOCKER run --rm -v "$REPO:/work:ro" -v "$in:/in:ro" -v "$out:/out" "$@"; }

run docker.io/library/archlinux:latest bash -euc '
  . /work/scripts/lib.sh
  info=/in/buildinfo-arch.json
  ver=$(sed -n "s/.*\"package_version\": *\"\(.*\)-\([0-9]*\)\".*/\1/p" $info)
  rev=$(sed -n "s/.*\"package_version\": *\".*-\([0-9]*\)\".*/\1/p" $info)
  up=$(sed -n "s/.*\"upstream_version\": *\"\([^\"]*\)\".*/\1/p" $info)
  retry 4 pacman -Syu --noconfirm --needed base-devel python patchelf squashfs-tools >/dev/null
  deps=$(python -c "import json;print(json.load(open(\"$info\"))[\"depends\"])")
  pacman -S --noconfirm --needed $(echo $deps | sed "s/ttf-font/ttf-dejavu/") >/dev/null
  w=$(mktemp -d); chmod 755 $w; tar -C $w -xJf /in/wezterm-pinned-*-arch-x86_64-portable.tar.xz
  stage=$(echo $w/wezterm-pinned-*); rm -f $stage/wezterm-portable $stage/BUNDLE $stage/README.txt
  sed "s|^REPO=\${WEZTERM_REMOTE_REPO:-[^}]*}|REPO=\${WEZTERM_REMOTE_REPO:-tienngtr/wezterm-builder}|" /work/scripts/wezterm-remote > $stage/bin/wezterm-remote
  chmod 755 $stage/bin/wezterm-remote
  split=$(/work/scripts/appimage-libs.sh $stage)
  libs=$(sed -n "s/^libs: //p" <<<"$split"); adeps=$(sed -n "s/^deps: //p" <<<"$split")
  echo "AppImage bundles: $libs"
  cp -r /work/scripts /tmp/scripts; cp -r /work/packaging /tmp/packaging
  /tmp/scripts/package-arch.sh $stage /out $ver $rev "$deps"
  /tmp/scripts/package-portable.sh $stage /out arch $ver-$rev "$deps" $up
  /tmp/scripts/package-appimage.sh $stage /out $ver-$rev $libs
  python - "$info" /out/buildinfo-arch.json "$libs" "$adeps" <<PY
import json, sys
d = json.load(open(sys.argv[1]))
d["appimage_bundled_libs"] = sys.argv[3].split(); d["appimage_depends"] = sys.argv[4]
json.dump(d, open(sys.argv[2], "w"), indent=2)
PY
  chown -R 0:0 /out
'
run docker.io/library/ubuntu:24.04 bash -euc '
  apt-get update -q >/dev/null && DEBIAN_FRONTEND=noninteractive apt-get install -y -q xz-utils python3 >/dev/null
  info=/in/buildinfo-ubuntu.json
  ver=$(sed -n "s/.*\"package_version\": *\"\(.*\)-\([0-9]*\)\".*/\1/p" $info)
  rev=$(sed -n "s/.*\"package_version\": *\".*-\([0-9]*\)\".*/\1/p" $info)
  up=$(sed -n "s/.*\"upstream_version\": *\"\([^\"]*\)\".*/\1/p" $info)
  deps=$(python3 -c "import json;print(json.load(open(\"$info\"))[\"depends\"])")
  w=$(mktemp -d); tar -C $w -xJf /in/wezterm-pinned-*-ubuntu24.04-x86_64-portable.tar.xz
  stage=$(echo $w/wezterm-pinned-*); rm -f $stage/wezterm-portable $stage/BUNDLE $stage/README.txt
  cp -r /work/scripts /tmp/scripts; cp -r /work/packaging /tmp/packaging
  /tmp/scripts/package-ubuntu.sh $stage /out $ver $rev "$deps"
  /tmp/scripts/package-portable.sh $stage /out ubuntu $ver-$rev "$deps" $up
  cp $info /out/; chown -R 0:0 /out
'
(cd "$out" && sha256sum wezterm-pinned* buildinfo-*.json > SHA256SUMS)
ls -la "$out"
