#!/usr/bin/env bash
# appimage-libs.sh <stage>: decide which libraries the AppImage bundles.
# Prints two lines:
#   libs: <absolute paths to bundle>
#   deps: <Arch packages the host must provide>
# Runs on Arch with the runtime deps installed.
set -euo pipefail
stage=$1
# Bundled: libgit2 and openssl (whose sonames change with Arch upgrades and
# caused every past breakage of distro-independent builds) plus libgit2's own
# dependencies. Not bundled: everything a host library (Mesa, fontconfig, ...)
# might also load, to avoid two versions of one soname in the process.
bundle_re='^(libgit2|libssh2|libllhttp|libhttp_parser|libpcre2-8|libssl|libcrypto)[.]'
closure=$(for f in "$stage"/bin/*; do ldd "$f" 2>/dev/null || true; done |
  awk '$2 == "=>" && $3 ~ /^\// { n = $1; sub(/.*\//, "", n); print n, $3 }' | sort -u)
libs=$(awk -v re="$bundle_re" '$1 ~ re { print $2 }' <<<"$closure" | xargs)
deps=$(
  awk -v re="$bundle_re" '$1 !~ re { print $2 }' <<<"$closure" | xargs -r pacman -Qqo
  # dlopen'ed / implicit, as for the native package
  printf '%s\n' libglvnd wayland fontconfig hicolor-icon-theme ttf-font
)
echo "libs: $libs"
echo "deps: $(echo "$deps" | sort -u | xargs)"
