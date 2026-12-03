#!/usr/bin/env bash
# e2e-client.sh [phase]: Arch client (native package) against the Ubuntu server.
#  1. client/server versions match
#  2. via the mux protocol over SSH: create a remote pane, run a command
#  3. disconnect; the remote mux server and shell keep running
#  4. reconnect: the same pane, scrollback and shell process are still there
#  5. the GUI connects to the SSH domain, attaches the existing remote pane and
#     drives it; after the GUI disconnects the session still persists
. /work/tests/in/common.sh
phase=${1:-root}

user() {
  local remote cli pane spid gpid log found p gsock sock
  remote=$(cat /shared/remote-wezterm)
  mkdir -p ~/.ssh ~/.config/wezterm
  cp /shared/id_ed25519 ~/.ssh/; chmod 600 ~/.ssh/id_ed25519
  printf 'Host srv\n  User tester\n  IdentityFile ~/.ssh/id_ed25519\n  BatchMode yes\n' > ~/.ssh/config
  wait_until 60 bash -c 'ssh-keyscan -T 5 srv 2>/dev/null | grep -q ssh-ed25519' || fail_infra "server not reachable"
  ssh-keyscan srv 2>/dev/null > ~/.ssh/known_hosts
  cat > ~/.config/wezterm/wezterm.lua <<EOF
local wezterm = require 'wezterm'
return {
  check_for_updates = false,
  -- what the GUI uses: an SSH domain with WezTerm multiplexing
  ssh_domains = { { name = 'srv', remote_address = 'srv', username = 'tester',
                    remote_wezterm_path = '$remote', multiplexing = 'WezTerm' } },
}
EOF
  # Headless CLI access to the remote session: a local socket bridged to
  # `wezterm cli proxy` on the server over ssh (the same stdio proxy the GUI's
  # SSH domain uses). `wezterm cli` ignores unix_domains.proxy_command because it
  # connects before loading the config, hence socat.
  sock=$XDG_RUNTIME_DIR/remote.sock
  socat UNIX-LISTEN:"$sock",fork EXEC:"ssh -T srv $remote cli --prefer-mux proxy" &
  wait_until 10 test -S "$sock" || fail "socat bridge did not start"
  export WEZTERM_UNIX_SOCKET=$sock
  cli="wezterm cli --no-auto-start"

  # 1. version compatibility
  local lv rv
  lv=$(wezterm --version); rv=$(ssh srv "$remote" --version)
  echo "client: $lv / server: $rv"
  [[ $lv == "$rv" && $lv == *"$EXPECTED_VERSION"* ]] || fail "version mismatch: client '$lv' server '$rv'"
  pass "client and server versions match ($lv)"

  # 2. remote pane + command (the remote mux server is auto-started by `cli proxy`)
  pane=$(mux_spawn_and_run "$cli")
  spid=$(pane_pid "$cli" "$pane")
  [[ -n $spid ]] || fail "could not read remote shell pid"
  if ! ssh srv "cat /proc/$spid/comm" | grep -q bash; then
    ssh srv "ps -ef" >&2; $cli get-text --pane-id "$pane" >&2; $cli list >&2
    fail "pane shell $spid not running on the server"
  fi
  pass "remote pane $pane runs shell pid $spid on the server"

  # 3. disconnected (each cli invocation was its own connection): still alive
  ssh srv "pgrep -u tester -f wezterm-mux-server" >/dev/null || fail "remote mux server not running after disconnect"
  ssh srv "kill -0 $spid" || fail "remote shell exited after disconnect"
  pass "remote mux server and shell persist after disconnect"

  # 4. reconnect to the existing session
  $cli list --format json | grep -q "\"pane_id\": *$pane" || fail "pane $pane missing after reconnect"
  pane_has "$pane" "MARK_42 PID=$spid" $cli || fail "scrollback lost"
  $cli send-text --pane-id "$pane" --no-paste $'echo RECONNECT PID=$$\n'
  wait_until 20 pane_has "$pane" "RECONNECT PID=$spid" $cli || fail "reconnected pane did not run the command"
  pass "reconnected to pane $pane (same shell pid, scrollback intact)"

  # 5. GUI client over the SSH domain
  Xvfb :99 -screen 0 1280x800x24 -nolisten tcp >/tmp/xvfb.log 2>&1 &
  wait_until 20 test -e /tmp/.X11-unix/X99 || fail "Xvfb did not start"
  log=/tmp/gui-connect.log
  DISPLAY=:99 WEZTERM_LOG=info env -u WEZTERM_UNIX_SOCKET wezterm connect srv >"$log" 2>&1 &
  gpid=$!
  found=""
  for _ in $(seq 60); do
    sleep 1
    kill -0 "$gpid" 2>/dev/null || break
    # Talk to the GUI's own mux (not the proxy domain) through its socket.
    gsock=$(ls "$XDG_RUNTIME_DIR"/wezterm/gui-sock-* 2>/dev/null | head -n1)
    [[ -n $gsock ]] || continue
    for p in $(WEZTERM_UNIX_SOCKET=$gsock wezterm cli list --format json 2>/dev/null | sed -n 's/.*"pane_id": *\([0-9]*\).*/\1/p'); do
      if WEZTERM_UNIX_SOCKET=$gsock wezterm cli get-text --pane-id "$p" 2>/dev/null | grep -q "RECONNECT PID=$spid"; then found=$p; break 2; fi
    done
  done
  [[ -n $found ]] || { cat "$log" >&2; fail "GUI did not attach the existing remote pane"; }
  WEZTERM_UNIX_SOCKET=$gsock wezterm cli send-text --pane-id "$found" --no-paste $'echo VIA_GUI PID=$$\n'
  wait_until 20 pane_has "$pane" "VIA_GUI PID=$spid" $cli || { cat "$log" >&2; fail "input via GUI did not reach the remote shell"; }
  pass "GUI attached remote pane (local id $found) over SSH and drove the same shell"
  kill "$gpid"; wait "$gpid" 2>/dev/null || true
  sleep 2
  ssh srv "kill -0 $spid" || fail "remote shell exited when the GUI disconnected"
  pane_has "$pane" "VIA_GUI PID=$spid" $cli || fail "session lost after GUI disconnect"
  pass "session persists after GUI disconnect"
  ssh srv "pkill -u tester -f wezterm-mux-server" || true
}

if [[ $phase == user ]]; then user; exit 0; fi

setup_arch openssh socat xorg-server-xvfb mesa procps-ng
install_pkgs pacman -U --noconfirm "$(ls "$ASSETS"/wezterm-pinned-*-x86_64.pkg.tar.zst)"
make_tester
as_tester bash /work/tests/in/e2e-client.sh user
