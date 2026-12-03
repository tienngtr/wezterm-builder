#!/usr/bin/env bash
# native.sh <arch|ubuntu> [phase]
# Native package: install, dependency resolution, startup, mux operation as an
# unprivileged user, GUI smoke test (Arch), reinstall/upgrade and removal
# while a mux server keeps running, and clean uninstallation.
. /work/tests/in/common.sh
platform=$1 phase=${2:-root}
CLI="wezterm cli --prefer-mux --no-auto-start"

user_start() {
  wezterm-mux-server --daemonize || fail "wezterm-mux-server --daemonize failed"
  wait_until 20 $CLI list || fail "mux server socket not reachable"
  pane=$(mux_spawn_and_run "$CLI")
  echo "$pane" > /tmp/pane; pane_pid "$CLI" "$pane" > /tmp/shellpid
  pgrep -o -u "$(id -u)" -f wezterm-mux-server > /tmp/muxpid || fail "mux server process not found"
  pass "mux server running as $(id -un), pane $pane executed a command"
}

user_verify() { # the session survived whatever root just did
  local pane; pane=$(cat /tmp/pane)
  kill -0 "$(cat /tmp/muxpid)" || fail "mux server was terminated ($1)"
  if ! command -v wezterm >/dev/null; then pass "mux server still running after $1"; return; fi
  $CLI send-text --pane-id "$pane" --no-paste $'echo AFTER_'"$1"$' PID=$$\n'
  wait_until 20 pane_has "$pane" "AFTER_$1 PID=$(cat /tmp/shellpid)" $CLI || fail "session lost after $1"
  pass "running mux server and its shell survived $1"
}

case $phase in
  user-start) user_start; exit 0 ;;
  user-verify) user_verify "$3"; exit 0 ;;
  user-gui) gui_smoke; exit 0 ;;
esac

# ------------------------------------------------------------------ root
case $platform in
  arch)
    setup_arch xorg-server-xvfb mesa procps-ng
    pkg=$(ls "$ASSETS"/wezterm-pinned-*-x86_64.pkg.tar.zst)
    # Dependency resolution against the current repositories.
    install_pkgs pacman -U --noconfirm "$pkg"
    name=wezterm-pinned
    bins=(/usr/bin/wezterm /usr/bin/wezterm-gui /usr/bin/wezterm-mux-server /usr/bin/strip-ansi-escapes)
    reinstall() { pacman -U --noconfirm "$pkg"; }
    remove() { pacman -Rns --noconfirm "$name"; }
    owned() { pacman -Ql "$name" | awk '{print $2}'; }
    ;;
  ubuntu)
    setup_ubuntu procps
    pkg=$(ls "$ASSETS"/wezterm-pinned-headless_*_amd64.deb)
    # Headless guarantee: no GUI libraries may be required.
    deps=$(dpkg-deb -f "$pkg" Depends)
    echo "Depends: $deps"
    if grep -Eiq "libx11|libxcb|libwayland|libegl|libgl|libxkbcommon|libvulkan|libfontconfig|libfreetype" <<<"$deps"; then
      fail "headless package depends on GUI libraries: $deps"
    fi
    dpkg-deb -c "$pkg" | grep -q wezterm-gui && fail "headless package contains wezterm-gui"
    install_pkgs apt-get install -y -q --no-install-recommends "$pkg"
    name=wezterm-pinned-headless
    bins=(/usr/bin/wezterm /usr/bin/wezterm-mux-server /usr/bin/strip-ansi-escapes)
    reinstall() { apt-get install -y -q --reinstall "$pkg"; }
    remove() { apt-get purge -y -q "$name"; }
    owned() { dpkg -L "$name"; }
    ;;
esac
pass "installed $(basename "$pkg")"
check_binaries "${bins[@]}"
owned | grep -q '/etc/profile.d/wezterm.sh' || fail "shell integration missing"
owned | grep -q 'LICENSE.md\|copyright' || fail "license missing"
owned | grep -q 'BUILDINFO.json' || fail "build info missing"
infocmp -x wezterm >/dev/null 2>&1 || echo "note: wezterm terminfo not available from system ncurses"
[[ $platform == arch ]] && { owned | grep -q 'org.wezfurlong.wezterm.desktop' || fail "desktop file missing"; }

make_tester
self=/work/tests/in/native.sh
as_tester bash "$self" "$platform" user-start
[[ $platform == arch ]] && as_tester bash "$self" "$platform" user-gui

reinstall >/dev/null || fail "reinstall/upgrade failed"
as_tester bash "$self" "$platform" user-verify upgrade

remove >/dev/null || fail "removal failed"
as_tester bash "$self" "$platform" user-verify uninstall
for b in "${bins[@]}"; do [[ ! -e $b ]] || fail "$b left behind after removal"; done
[[ ! -e /etc/profile.d/wezterm.sh ]] || fail "profile.d script left behind"
pkill -u "$TESTER" -f wezterm-mux-server || true
pass "native $platform package: all checks passed"
