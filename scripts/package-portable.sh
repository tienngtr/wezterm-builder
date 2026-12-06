#!/usr/bin/env bash
# package-portable.sh <stage> <outdir> <platform> <version-rev> <depends> <upstream-version>
# Produces a relocatable, user-installable bundle from the same stage tree.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
. "$HERE/lib.sh"
stage=$1 out=$2 platform=$3 version=$4 depends=$5 upstream=$6

case $platform in
  arch) label=arch ;;
  ubuntu) label=ubuntu24.04 ;;
  *) die "unknown platform $platform" ;;
esac
id=$version-$label
name=wezterm-pinned-$id-x86_64-portable
work=$(mktemp -d); dir=$work/wezterm-pinned-$id
cp -a "$stage" "$dir"
install -m755 "$HERE/wezterm-portable" "$dir/wezterm-portable"
# Package names, without version constraints, for documentation and tests.
plain=$(echo "$depends" | sed -e 's/([^)]*)//g' -e 's/|[^,]*//g' -e 's/,/ /g' | xargs -n1 | sort -u | xargs)
cat > "$dir/BUNDLE" <<EOF
ID=$id
PLATFORM=$label
VERSION=$version
UPSTREAM_VERSION=$upstream
REPO=${GITHUB_REPOSITORY:-tienngtr/wezterm-builder}
DEPENDS=$plain
EOF
cat > "$dir/README.txt" <<EOF
wezterm-pinned $id (portable, rootless)

Install (no root; writes only ~/.wezterm-client for the Arch bundle,
~/.wezterm-server for the Ubuntu bundle; override with WEZTERM_PORTABLE_ROOT):
    ./wezterm-portable install
Manager after install:  <that directory>/current/wezterm-portable
    fetch | rollback | list | status | path | uninstall
Optional PATH/terminfo/completion/desktop links:  wezterm-portable integrate

System packages this build links against ($label):
  $plain
EOF
tar -C "$work" -cJf "$out/$name.tar.xz" "wezterm-pinned-$id"
rm -rf "$work"
