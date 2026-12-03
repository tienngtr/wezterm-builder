#!/usr/bin/env bash
# package-ubuntu.sh <stage> <outdir> <pkgver> <rev> <depends>
# Headless Debian package: wezterm CLI, wezterm-mux-server, strip-ansi-escapes.
set -euo pipefail
. "$(dirname "$0")/lib.sh"
stage=$1 out=$2 version="$3-$4" depends=$5
name=wezterm-pinned-headless

root=$(mktemp -d)/pkg
install -d "$root/DEBIAN" "$root/usr/share/doc/$name"
cp -a "$stage/bin" "$root/usr/bin"
for d in bash-completion zsh fish; do
  install -d "$root/usr/share/$d"; cp -a "$stage/share/$d/." "$root/usr/share/$d/"
done
# Terminfo comes from ncurses-term (Recommends) to avoid a file conflict.
install -Dm644 "$stage/share/wezterm/shell-integration/wezterm.sh" "$root/etc/profile.d/wezterm.sh"
cp -a "$stage/share/licenses/wezterm/." "$root/usr/share/doc/$name/"
cp "$stage/share/licenses/wezterm/LICENSE.md" "$root/usr/share/doc/$name/copyright"
cp "$stage/share/doc/wezterm-pinned/BUILDINFO.json" "$root/usr/share/doc/$name/"

# No maintainer scripts: installing, upgrading or removing never touches
# running wezterm-mux-server processes.
cat > "$root/DEBIAN/control" <<EOF
Package: $name
Version: $version
Architecture: amd64
Maintainer: wezterm-builder <noreply@github.com>
Section: utils
Priority: optional
Homepage: https://github.com/wezterm/wezterm
Depends: $depends
Recommends: openssh-server, ncurses-term
Provides: wezterm-mux-server
Conflicts: wezterm, wezterm-nightly
Replaces: wezterm, wezterm-nightly
Installed-Size: $(du -sk "$root" | cut -f1)
Description: WezTerm headless multiplexer server and CLI (pinned upstream revision)
 Provides wezterm-mux-server and the wezterm CLI needed for remote
 multiplexing over SSH (ssh_domains with multiplexing = "WezTerm").
 No GUI components or GUI library dependencies.
EOF
dpkg-deb --root-owner-group -Zxz --build "$root" "$out/${name}_${version}_amd64.deb"
rm -rf "$(dirname "$root")"
