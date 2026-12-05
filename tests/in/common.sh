# shellcheck shell=bash
# Helpers sourced by the in-container test scripts.
#
# Exit codes (used by the weekly compatibility check to decide on rebuilds):
#   0  pass
#   1  test failure (needs a human; never triggers an automatic rebuild)
#   2  dependency/ABI incompatibility (missing library, unresolvable package
#      dependency, symbol/version lookup error)
#   75 infrastructure problem (network, mirrors); inconclusive
# No pipefail: tests use `cmd | grep -q`, where grep exiting early would make
# the producer fail with SIGPIPE and turn a match into a false failure.
set -eu
. /work/scripts/lib.sh

ASSETS=${ASSETS:-/assets}
EXPECTED_VERSION=${EXPECTED_VERSION:?}
TESTER=tester

pass() { printf 'PASS: %s\n' "$*"; }
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
fail_abi() { printf 'ABI-INCOMPATIBLE: %s\n' "$*" >&2; exit 2; }
fail_infra() { printf 'INFRA: %s\n' "$*" >&2; exit 75; }

# wait_until <seconds> <cmd...>
wait_until() {
  local t=$1; shift
  for ((i = 0; i < t * 2; i++)); do "$@" >/dev/null 2>&1 && return 0; sleep 0.5; done
  return 1
}

setup_arch() {
  cat > /etc/pacman.d/mirrorlist <<'EOF'
Server = https://geo.mirror.pkgbuild.com/$repo/os/$arch
Server = https://fastly.mirror.pkgbuild.com/$repo/os/$arch
Server = https://mirror.rackspace.com/archlinux/$repo/os/$arch
Server = https://mirrors.kernel.org/archlinux/$repo/os/$arch
EOF
  sed -i 's/^#\?ParallelDownloads.*/ParallelDownloads = 5/' /etc/pacman.conf
  # A full system upgrade: this is the "fully updated Arch Linux" environment.
  retry 4 pacman -Syyu --noconfirm || fail_infra "pacman -Syu failed (network/mirror)"
  (($# == 0)) || install_pkgs pacman -S --noconfirm --needed "$@"
}

# install_pkgs <cmd...>: classify failures as ABI (package missing/unsatisfiable)
# or infrastructure (anything else, after retries).
install_pkgs() {
  local out
  for i in 1 2 3; do
    out=$("$@" 2>&1) && return 0
    echo "$out" >&2
    if grep -Eq "target not found|unable to satisfy dependency|could not satisfy dependencies|Unable to locate package|unmet dependencies|has no installation candidate" <<<"$out"; then
      fail_abi "dependencies cannot be satisfied: $*"
    fi
    sleep $((i * 15))
  done
  fail_infra "package installation failed: $*"
}

setup_ubuntu() {
  export DEBIAN_FRONTEND=noninteractive
  retry 4 apt-get update -q || fail_infra "apt-get update failed"
  (($# == 0)) || install_pkgs apt-get install -y -q --no-install-recommends "$@"
}

make_tester() {
  id "$TESTER" >/dev/null 2>&1 || useradd -m -s /bin/bash "$TESTER"
  usermod -p '*' "$TESTER"   # no password, but not locked (allows ssh keys)
  install -d -m 700 -o "$TESTER" "/run/user/$(id -u "$TESTER")"
}

# Regular files and links under a home directory, relative, sorted; ignores
# shell history and ssh client files (not created by anything under test).
home_files() {
  (cd "${1:-$HOME}" && find . -mindepth 1 ! -type d | sed 's|^\./||' \
    | grep -Ev '^(\.bash_history|\.ssh/|\.cache/motd)' | sort)
}

# Run a script snippet as the unprivileged tester user.
as_tester() {
  runuser -u "$TESTER" -- env -i HOME="/home/$TESTER" USER="$TESTER" SHELL=/bin/bash \
    PATH="/home/$TESTER/.local/bin:/usr/local/bin:/usr/bin:/bin" LANG=C.UTF-8 \
    XDG_RUNTIME_DIR="/run/user/$(id -u "$TESTER")" EXPECTED_VERSION="$EXPECTED_VERSION" \
    ASSETS="$ASSETS" "$@"
}

# check_binaries <file...>: every dependency resolves and each binary starts.
check_binaries() {
  local f out
  for f in "$@"; do
    out=$(ldd "$f" 2>&1) || true
    if grep -q 'not found' <<<"$out"; then
      fail_abi "$f: unresolved libraries: $(grep 'not found' <<<"$out" | xargs)"
    fi
    case $(basename "$f") in strip-ansi-escapes|open-wezterm-here|wezterm-remote) continue ;; esac
    if ! out=$("$f" --version 2>&1); then
      if grep -Eq "symbol lookup error|error while loading shared libraries|version .* not found|undefined symbol" <<<"$out"; then
        fail_abi "$f: $out"
      fi
      fail "$f --version failed: $out"
    fi
    # Upstream wezterm-gui --version prints a placeholder ("someone forgot to
    # call assign_version_info"); its version is checked via `wezterm --version`.
    [[ $(basename "$f") == wezterm-gui ]] && continue
    [[ $out == *"$EXPECTED_VERSION"* ]] || fail "$f reports '$out', expected $EXPECTED_VERSION"
  done
  pass "binaries resolve and report $EXPECTED_VERSION: $*"
}

# --- the following run as the tester user -------------------------------

# get_text_has <cli...> -- <pane> <pattern>
pane_has() { local pane=$1 pat=$2; shift 2; "$@" get-text --pane-id "$pane" 2>/dev/null | grep -q -- "$pat"; }

# mux_session <cli-cmd> : spawn a pane, run a command, verify output; prints pane id
mux_spawn_and_run() {
  local cli=$1 pane
  pane=$($cli spawn --new-window -- bash --norc --noprofile) || fail "spawn failed"
  $cli send-text --pane-id "$pane" --no-paste $'echo MARK_$((6*7)) PID=$$\n' || fail "send-text failed"
  wait_until 30 pane_has "$pane" "MARK_42 PID=" $cli || { $cli get-text --pane-id "$pane" >&2 || true; fail "command output not seen in pane $pane"; }
  echo "$pane"
}

pane_pid() { local cli=$1 pane=$2; $cli get-text --pane-id "$pane" | sed -n 's/^MARK_42 PID=\([0-9]*\).*/\1/p' | head -n1; }

gui_smoke() {
  local log=/tmp/gui-$$.log marker=/tmp/gui-$$.ok pid
  Xvfb :99 -screen 0 1280x800x24 -nolisten tcp >/tmp/xvfb.log 2>&1 &
  wait_until 20 test -e /tmp/.X11-unix/X99 || fail "Xvfb did not start"
  DISPLAY=:99 WEZTERM_LOG=info wezterm-gui start --always-new-process -- \
    bash --norc -c "echo ok > $marker; exec sleep 600" >"$log" 2>&1 &
  pid=$!
  if ! wait_until 60 test -e "$marker"; then cat "$log" >&2; fail "GUI did not spawn its pane"; fi
  sleep 3
  kill -0 "$pid" 2>/dev/null || { cat "$log" >&2; fail "wezterm-gui exited"; }
  # The CLI reaches the running GUI through its socket.
  wait_until 20 compgen -G "$XDG_RUNTIME_DIR/wezterm/gui-sock-*" || { cat "$log" >&2; fail "no GUI socket"; }
  gui_has_pane() { WEZTERM_UNIX_SOCKET=$(compgen -G "$XDG_RUNTIME_DIR/wezterm/gui-sock-*" | head -n1) wezterm cli list | grep -q sleep; }
  wait_until 20 gui_has_pane || { cat "$log" >&2; fail "GUI pane not visible through the CLI"; }
  # Xvfb has no window manager; that one error is expected.
  grep -E "panic|ERROR" "$log" | grep -v "window manager name" >&2 && fail "errors in GUI log"
  grep -iE "opengl|egl|renderer|front.?end" "$log" | head -n5 || true
  kill "$pid"; wait "$pid" 2>/dev/null || true
  pkill -x Xvfb || true
  pass "GUI starts under Xvfb, opens a window with a pane and serves the CLI"
}
