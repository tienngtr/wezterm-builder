#!/usr/bin/env bash
# portable.sh <arch|ubuntu> [phase]
# Rootless bundle: install, run, upgrade, rollback and uninstall entirely as an
# unprivileged user, with a mux server that must survive every step.
. /work/tests/in/common.sh
platform=$1 phase=${2:-root}
case $platform in arch) label=arch ;; ubuntu) label=ubuntu24.04 ;; esac
CLI="wezterm cli --prefer-mux"
ROOT=$HOME/.local/share/wezterm-portable

user() {
  [[ $(id -u) != 0 ]] || fail "must run unprivileged"
  sudo -n true 2>/dev/null && fail "tester unexpectedly has sudo"
  local bundle work id id2 pane spid mpid before
  bundle=$(ls "$ASSETS"/wezterm-pinned-*-"$label"-x86_64-portable.tar.xz)
  work=$(mktemp -d); tar -C "$work" -xJf "$bundle"
  before=$(home_files)

  # 1. Default install is self-contained: nothing outside $ROOT.
  "$work"/wezterm-pinned-*/wezterm-portable install || fail "install failed"
  id=$(basename "$(readlink "$ROOT/current")")
  added=$(comm -13 <(echo "$before") <(home_files) | grep -v "^${ROOT#$HOME/}/" || true)
  [[ -z $added ]] || fail "default install wrote outside $ROOT: $added"
  [[ $("$ROOT/current/wezterm-portable" path) == "$ROOT/current/bin/wezterm" ]] || fail "'path' is wrong"
  check_binaries "$ROOT/current/bin/"*
  pass "default install touches only $ROOT"

  # 2. Opt-in integration: PATH links, terminfo, completion (+ desktop entry).
  "$ROOT/current/wezterm-portable" integrate || fail "integrate failed"
  hash -r
  [[ $(command -v wezterm) == "$HOME/.local/bin/wezterm" ]] || fail "wezterm not on PATH via ~/.local/bin"
  infocmp -x wezterm >/dev/null || fail "terminfo not resolvable for the user"
  [[ -L $HOME/.local/share/bash-completion/completions/wezterm ]] || fail "bash completion not linked"
  if [[ $label == arch ]]; then
    grep -q "^Exec=$HOME/.local/bin/wezterm start" "$HOME/.local/share/applications/org.wezfurlong.wezterm.desktop" \
      || fail "desktop entry not installed"
    gui_smoke
  fi
  pass "integrate adds PATH, terminfo, completion$([[ $label == arch ]] && echo ", desktop entry") links"

  # Auto-start path: the CLI must find wezterm-mux-server next to its real path.
  pane=$(mux_spawn_and_run "$CLI")
  spid=$(pane_pid "$CLI" "$pane")
  mpid=$(pgrep -o -u "$(id -u)" -f wezterm-mux-server) || fail "no mux server"
  [[ $(readlink "/proc/$mpid/exe") == "$ROOT/versions/$id/bin/wezterm-mux-server" ]] \
    || fail "mux server not started from the installed version: $(readlink "/proc/$mpid/exe")"
  pass "rootless mux server auto-started; pane $pane ran a command"

  check_session() {
    kill -0 "$mpid" || fail "mux server terminated by $1"
    $CLI send-text --pane-id "$pane" --no-paste $'echo AFTER_'"$1"$' PID=$$\n'
    wait_until 20 pane_has "$pane" "AFTER_$1 PID=$spid" $CLI || fail "session lost after $1"
    pass "$1: mux server and shell untouched"
  }

  # Upgrade to a second version (same binaries, different version id).
  id2=$id.upgrade-test
  mkdir -p "$work/v2"; cp -a "$work"/wezterm-pinned-*/. "$work/v2/wezterm-pinned-$id2"
  sed -i "s/^ID=.*/ID=$id2/" "$work/v2/wezterm-pinned-$id2/BUNDLE"
  tar -C "$work/v2" -cJf "$work/v2.tar.xz" "wezterm-pinned-$id2"
  wezterm-portable install "$work/v2.tar.xz" || fail "upgrade failed"
  [[ $(basename "$(readlink "$ROOT/current")") == "$id2" ]] || fail "upgrade did not activate $id2"
  wezterm-portable status
  check_session upgrade

  wezterm-portable rollback || fail "rollback failed"
  [[ $(basename "$(readlink "$ROOT/current")") == "$id" ]] || fail "rollback did not activate $id"
  check_session rollback

  wezterm-portable use "$id2" >/dev/null
  wezterm-portable remove "$id" 2>/dev/null && fail "removed a version with a running mux server"
  wezterm-portable uninstall 2>/dev/null && fail "uninstalled while a mux server was running"
  check_session refused-removal
  wezterm-portable list

  # Stop the session deliberately (test cleanup).
  kill "$mpid"; wait_until 10 bash -c "! kill -0 $mpid" || fail "could not stop mux server"

  # 3. unintegrate removes every link; only $ROOT remains.
  wezterm-portable unintegrate || fail "unintegrate failed"
  added=$(comm -13 <(echo "$before") <(home_files) | grep -v "^${ROOT#$HOME/}/" || true)
  [[ -z $added ]] || fail "unintegrate left files outside $ROOT: $added"

  # 4. uninstall restores the home directory to its original file set.
  "$ROOT/current/wezterm-portable" uninstall || fail "uninstall failed"
  [[ ! -e $ROOT ]] || fail "$ROOT still exists"
  added=$(comm -13 <(echo "$before") <(home_files))
  [[ -z $added ]] || fail "uninstall left files behind: $added"
  pass "rootless $platform bundle: install/upgrade/rollback/uninstall without privileges"
}

# Files and links under $HOME, ignoring WezTerm's own runtime data (logs,
# sockets) and shell history, which are not created by the installer.
home_files() {
  (cd "$HOME" && find . -mindepth 1 ! -type d | sed 's|^\./||' \
    | grep -Ev '^(\.bash_history|\.cache/|\.local/share/wezterm/|\.local/state/wezterm/)' | sort)
}

if [[ $phase == user ]]; then user; exit 0; fi

# ------------------------------------------------------------------ root
# Install only the documented runtime dependencies listed in the bundle.
bundle=$(ls "$ASSETS"/wezterm-pinned-*-"$label"-x86_64-portable.tar.xz)
deps=$(tar -xJOf "$bundle" --wildcards '*/BUNDLE' | sed -n 's/^DEPENDS=//p')
echo "bundle runtime dependencies: $deps"
case $platform in
  arch)
    # shellcheck disable=SC2086
    setup_arch $deps xorg-server-xvfb mesa procps-ng ncurses
    ;;
  ubuntu)
    # shellcheck disable=SC2086
    setup_ubuntu $deps procps ncurses-bin xz-utils
    ;;
esac
make_tester
as_tester bash /work/tests/in/portable.sh "$platform" user
