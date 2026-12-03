#!/usr/bin/env bash
# package-arch.sh <stage> <outdir> <pkgver> <pkgrel> <depends>
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
. "$HERE/lib.sh"
stage=$1 out=$2

# makepkg refuses to run as root.
id builder >/dev/null 2>&1 || useradd -m builder
work=$(mktemp -d); cp "$HERE/../packaging/arch/PKGBUILD" "$work/"
chown -R builder "$work" "$out"; chmod -R a+rX "$stage"
su builder -c "cd '$work' && env WZ_STAGE='$stage' WZ_PKGVER='$3' WZ_PKGREL='$4' WZ_DEPENDS='$5' \
  PKGDEST='$out' PKGEXT=.pkg.tar.zst makepkg --nodeps --noconfirm --force"
rm -rf "$work"
