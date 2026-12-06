#!/usr/bin/env bash
# fetch-source.sh <commit> <dest>
# Shallow-fetch the exact upstream commit (plus submodules) and write the
# `.tag` file wezterm uses for its version string. No source modifications.
set -euo pipefail
. "$(dirname "$0")/lib.sh"

commit=$1 dest=$2
repo=${UPSTREAM_REPO:-https://github.com/wezterm/wezterm.git}
[[ $commit =~ ^[0-9a-f]{40}$ ]] || die "upstream commit must be a full 40-char SHA: $commit"

rm -rf "$dest"; mkdir -p "$dest"; cd "$dest"
git init -q
git config advice.detachedHead false
# Byte-identical sources on every platform (Windows runners default to CRLF
# conversion); long paths for deep submodule trees on Windows.
export GIT_CONFIG_COUNT=2 GIT_CONFIG_KEY_0=core.autocrlf GIT_CONFIG_VALUE_0=false \
  GIT_CONFIG_KEY_1=core.longpaths GIT_CONFIG_VALUE_1=true
git remote add origin "$repo"
retry 5 git fetch -q --depth 1 origin "$commit"
git checkout -q FETCH_HEAD
retry 5 git submodule update -q --init --recursive --depth 1 --jobs 4

# Same derivation as upstream ci/tag-name.sh (commit date in its own timezone).
git -c core.abbrev=8 show -s --format=%cd-%h --date=format:%Y%m%d-%H%M%S > .tag
log "upstream $(git rev-parse HEAD) -> version $(cat .tag)"
