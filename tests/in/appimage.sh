#!/usr/bin/env bash
# appimage.sh [phase]: the Arch AppImage on a fully updated Arch Linux with only
# its declared host dependencies (no libgit2 installed: it must be bundled).
#  - runs via FUSE (if the container allows it) and via extract-and-run
#  - every binary resolves its libraries; bundled ones from inside the image
#  - GUI smoke; panes see wezterm-remote on PATH and none of the AppImage's
#    internal variables; a config next to the AppImage (portable config) is used
#  - nothing is written to $HOME except WezTerm's cache
. /work/tests/in/common.sh
phase=${1:-root}

user() {
  local src a before added x log marker pid mode
  src=$(ls "$ASSETS"/wezterm-pinned-*-x86_64.AppImage)
  mkdir -p ~/Apps; before=$(home_files)
  a=~/Apps/WezTerm.AppImage; cp "$src" "$a"; chmod +x "$a"

  # FUSE mount (the normal way to run it) where the container permits it.
  if [[ -e /dev/fuse ]] && "$a" --version >/tmp/fuse.out 2>&1; then
    grep -q "$EXPECTED_VERSION" /tmp/fuse.out || fail "AppImage (FUSE) reports $(cat /tmp/fuse.out)"
    mode=fuse; pass "AppImage runs via FUSE"
  else
    echo "SKIP: FUSE not available in this container ($(head -n2 /tmp/fuse.out | xargs)); using extract-and-run"
    export APPIMAGE_EXTRACT_AND_RUN=1; mode=extract
  fi
  [[ $("$a" --version 2>&1) == "wezterm $EXPECTED_VERSION" ]] || fail "AppImage --version: $("$a" --version 2>&1)"
  "$a" wezterm-remote --help | grep -q "Usage: wezterm-remote" || fail "wezterm-remote entry point"

  # Libraries: bundled ones resolve inside the image, the rest from the host.
  x=$(mktemp -d); (cd "$x" && "$a" --appimage-extract >/dev/null) || fail "--appimage-extract failed"
  check_binaries "$x"/squashfs-root/usr/bin/*
  ldd "$x"/squashfs-root/usr/bin/wezterm-gui | grep -q "libgit2.* => $x/squashfs-root/usr/" || fail "libgit2 not taken from the image"
  pass "binaries resolve; libgit2/openssl come from the image ($(ls "$x"/squashfs-root/usr/lib | xargs))"
  rm -rf "$x"

  # GUI with a portable config next to the AppImage.
  mkdir -p "$a.config/wezterm"
  echo "return { check_for_updates = false, set_environment_variables = { WZ_PORTABLE_CFG = 'yes' } }" \
    > "$a.config/wezterm/wezterm.lua"
  marker=/tmp/pane-env
  Xvfb :99 -screen 0 1280x800x24 -nolisten tcp >/tmp/xvfb.log 2>&1 &
  wait_until 20 test -e /tmp/.X11-unix/X99 || fail "Xvfb did not start"
  log=/tmp/gui.log
  DISPLAY=:99 WEZTERM_LOG=info "$a" start --always-new-process -- bash --norc -c \
    "{ echo cfg=\$WZ_PORTABLE_CFG; echo remote=\$(command -v wezterm-remote); echo appimage=\${APPIMAGE:-}\${APPDIR:-}\${LD_LIBRARY_PATH:-}\${XDG_CONFIG_HOME:-}; } > $marker; exec sleep 600" \
    >"$log" 2>&1 &
  pid=$!
  wait_until 60 test -s "$marker" || { cat "$log" >&2; fail "GUI did not spawn its pane"; }
  sleep 2; kill -0 "$pid" 2>/dev/null || { cat "$log" >&2; fail "GUI exited"; }
  cat "$marker"
  grep -E "panic|ERROR" "$log" | grep -v "window manager name" >&2 && fail "errors in GUI log"
  grep -qx "cfg=yes" "$marker" || fail "portable config ($a.config) not used"
  grep -q "^remote=/.*/usr/bin/wezterm-remote$" "$marker" || fail "wezterm-remote not on the panes' PATH"
  grep -qx "appimage=" "$marker" || fail "AppImage variables leaked into panes"
  kill "$pid"; wait "$pid" 2>/dev/null || true
  pkill -x Xvfb || true
  pass "GUI ($mode): pane started, portable config used, wezterm-remote on PATH, no env leaks"

  # Footprint: the AppImage, its config, WezTerm's cache; nothing else in $HOME
  # (Mesa's shader cache belongs to the GPU driver, written for any GL app).
  added=$(comm -13 <(echo "$before") <(home_files) | grep -Ev '^(Apps/|\.cache/wezterm/|\.cache/mesa_shader_cache/)' || true)
  [[ -z $added ]] || fail "AppImage wrote outside ~/Apps and ~/.cache/wezterm: $added"
  pass "home footprint: only ~/Apps (AppImage + config) and ~/.cache/wezterm"
}

if [[ $phase == user ]]; then user; exit 0; fi

deps=$(sed -n 's/.*"appimage_depends": *"\([^"]*\)".*/\1/p' "$ASSETS"/buildinfo-arch.json)
[[ -n $deps ]] || fail "no appimage_depends in buildinfo-arch.json"
echo "AppImage host dependencies: $deps"
# shellcheck disable=SC2086
setup_arch $deps fuse3 xorg-server-xvfb mesa procps-ng
pacman -Q libgit2 >/dev/null 2>&1 && fail "libgit2 is installed; the test needs a host without it"
make_tester
as_tester bash /work/tests/in/appimage.sh user
