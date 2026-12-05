#!/usr/bin/env bash
# e2e-auto.sh [phase]: Arch client (native package) with wezterm-remote against
# an Ubuntu server that has no WezTerm installed.
#  1. first connect installs the matching server, downloaded on the server
#  2. remote pane + command through `wezterm-remote cli`
#  3. later connects do not reinstall
#  4. the GUI (unix domain with proxy_command = wezterm-remote) attaches the
#     existing remote pane and drives it; the session survives the GUI
#  5. server footprint: only ~/.wezterm-server and ~/.cache/wezterm; runtime
#     files in /run/user
#  6. a running mux server of another version is reported, left untouched
#  7. upload fallback when the server cannot download (local assets)
#  8. uninstall restores the server home directory's file set
#  9. a first connect through `proxy` (what `wezterm connect` runs) installs
#     on the fly without disturbing the mux protocol stream
. /work/tests/in/common.sh
phase=${1:-root}

user() {
  local out path pane spid gpid log found p gsock before after added fake
  mkdir -p ~/.ssh ~/.config/wezterm
  cp /shared/id_ed25519 ~/.ssh/; chmod 600 ~/.ssh/id_ed25519
  printf 'Host srv\n  User tester\n  IdentityFile ~/.ssh/id_ed25519\n  BatchMode yes\n' > ~/.ssh/config
  wait_until 60 bash -c 'ssh-keyscan -T 5 srv 2>/dev/null | grep -q ssh-ed25519' || fail_infra "server not reachable"
  ssh-keyscan srv 2>/dev/null > ~/.ssh/known_hosts
  # Release assets served to both machines (stands in for the GitHub release).
  export WEZTERM_REMOTE_ASSETS=http://cli:8000
  ssh srv true || fail "ssh to server failed"
  ssh srv 'command -v wezterm' && fail "server unexpectedly has wezterm"

  # 1. first use installs
  out=$(wezterm-remote install srv 2>&1) || { echo "$out" >&2; fail "install failed"; }
  echo "$out"
  grep -q "downloaded on srv" <<<"$out" || fail "server-side download path not used"
  path=$(tail -n1 <<<"$out")
  [[ $path == /home/tester/.wezterm-server/versions/*/bin/wezterm ]] || fail "unexpected server path $path"
  [[ $(ssh srv "$path --version") == "wezterm $EXPECTED_VERSION" ]] || fail "server version mismatch"
  pass "first connect installed wezterm $EXPECTED_VERSION on the server (downloaded there)"

  # 2. remote session through the helper
  local cli="wezterm-remote cli srv"
  pane=$(mux_spawn_and_run "$cli")
  spid=$(pane_pid "$cli" "$pane")
  ssh srv "cat /proc/$spid/comm" | grep -q bash || fail "pane shell not running on the server"
  pass "remote pane $pane runs shell pid $spid on the server"

  # 3. no reinstall on later connects
  out=$($cli list 2>&1 >/dev/null) || fail "cli list failed"
  [[ -z $out ]] || { echo "$out" >&2; fail "second connect was not silent"; }
  pass "later connects reuse the install (single ssh connection, no output)"

  # 4. GUI via unix domain + proxy_command
  cat > ~/.config/wezterm/wezterm.lua <<'LUA'
return {
  check_for_updates = false,
  unix_domains = { { name = 'srv', proxy_command = { 'wezterm-remote', 'proxy', 'srv' } } },
}
LUA
  Xvfb :99 -screen 0 1280x800x24 -nolisten tcp >/tmp/xvfb.log 2>&1 &
  wait_until 20 test -e /tmp/.X11-unix/X99 || fail "Xvfb did not start"
  log=/tmp/gui-connect.log
  DISPLAY=:99 WEZTERM_LOG=info wezterm connect srv >"$log" 2>&1 &
  gpid=$!
  found=""
  for _ in $(seq 60); do
    sleep 1
    kill -0 "$gpid" 2>/dev/null || break
    gsock=$(ls "$XDG_RUNTIME_DIR"/wezterm/gui-sock-* 2>/dev/null | head -n1)
    [[ -n $gsock ]] || continue
    for p in $(WEZTERM_UNIX_SOCKET=$gsock wezterm cli list --format json 2>/dev/null | sed -n 's/.*"pane_id": *\([0-9]*\).*/\1/p'); do
      if WEZTERM_UNIX_SOCKET=$gsock wezterm cli get-text --pane-id "$p" 2>/dev/null | grep -q "MARK_42 PID=$spid"; then found=$p; break 2; fi
    done
  done
  [[ -n $found ]] || { cat "$log" >&2; fail "GUI did not attach the existing remote pane"; }
  WEZTERM_UNIX_SOCKET=$gsock wezterm cli send-text --pane-id "$found" --no-paste $'echo VIA_GUI PID=$$\n'
  wait_until 20 pane_has "$pane" "VIA_GUI PID=$spid" $cli || { cat "$log" >&2; fail "input via GUI did not reach the remote shell"; }
  kill "$gpid"; wait "$gpid" 2>/dev/null || true
  pkill -x Xvfb || true
  sleep 2
  pane_has "$pane" "VIA_GUI PID=$spid" $cli || fail "session lost after GUI disconnect"
  pass "GUI (proxy_command = wezterm-remote) attached the remote pane; session survives it"

  # 5. server footprint
  before=$(cat /shared/server-home-before)
  after=$(ssh srv 'cd ~ && find . -mindepth 1 ! -type d | sed "s|^\./||" | grep -Ev "^(\.bash_history|\.ssh/|\.cache/motd)" | sort')
  added=$(comm -13 <(echo "$before") <(echo "$after") | grep -Ev '^(\.wezterm-server/|\.cache/wezterm/)' || true)
  [[ -z $added ]] || fail "files outside ~/.wezterm-server and ~/.cache/wezterm: $added"
  ssh srv 'test -S /run/user/$(id -u)/wezterm/sock' || fail "mux socket not in /run/user"
  pass "server footprint: only ~/.wezterm-server, ~/.cache/wezterm and /run/user/<uid>/wezterm"

  # 6. mux server of another version
  # ("[w]" keeps pkill/pgrep from matching the remote shell running them)
  ssh srv 'pkill -u $USER -f "[w]ezterm-mux-server"; sleep 1'
  ssh srv 'mkdir -p /tmp/old && cp /bin/sleep /tmp/old/wezterm-mux-server && (setsid /tmp/old/wezterm-mux-server 600 </dev/null >/dev/null 2>&1 &)'
  sleep 1
  fake=$(ssh srv 'pgrep -u $USER -f "[/]tmp/old/wezterm-mux-server"') || fail "could not start the fake old mux server"
  rc=0; out=$($cli list 2>&1) || rc=$?
  ((rc == 87)) && grep -q "different version is running" <<<"$out" || { echo "$out" >&2; fail "old mux server not reported (rc=$rc)"; }
  ssh srv "kill -0 $fake" || fail "old mux server was killed"
  ssh srv "kill $fake"
  pass "a mux server of another version is reported and left running"

  # 7. upload fallback (assets only on the client)
  out=$(WEZTERM_REMOTE_ASSETS=/assets WEZTERM_REMOTE_DIR='~/.wezterm-server-up' wezterm-remote install srv 2>&1) \
    || { echo "$out" >&2; fail "upload install failed"; }
  grep -q "uploading to srv" <<<"$out" || { echo "$out" >&2; fail "upload path not used"; }
  path=$(tail -n1 <<<"$out")
  [[ $path == /home/tester/.wezterm-server-up/versions/*/bin/wezterm ]] || fail "unexpected path $path"
  [[ $(ssh srv "$path --version") == "wezterm $EXPECTED_VERSION" ]] || fail "uploaded server does not run"
  WEZTERM_REMOTE_DIR='~/.wezterm-server-up' wezterm-remote uninstall srv || fail "uninstall (upload dir) failed"
  pass "upload fallback installs when the server cannot download"

  # 8. uninstall
  wezterm-remote status srv
  wezterm-remote uninstall srv || fail "uninstall failed"
  after=$(ssh srv 'cd ~ && find . -mindepth 1 ! -type d | sed "s|^\./||" | grep -Ev "^(\.bash_history|\.ssh/|\.cache/motd)" | sort')
  [[ $after == "$before" ]] || fail "server home differs after uninstall: $(diff <(echo "$before") <(echo "$after"))"
  ssh srv 'test ! -e ~/.wezterm-server && test ! -e ~/.cache/wezterm && test ! -e /run/user/$(id -u)/wezterm' \
    || fail "uninstall left WezTerm directories behind"
  pass "uninstall restored the server home directory"

  # 9. install inside proxy mode (bridged to a local socket for the CLI)
  local sock=$XDG_RUNTIME_DIR/remote.sock
  socat UNIX-LISTEN:"$sock",fork EXEC:"wezterm-remote proxy srv" 2>/tmp/proxy.err &
  local bridge=$!
  wait_until 10 test -S "$sock" || fail "socat bridge did not start"
  WEZTERM_UNIX_SOCKET=$sock wezterm cli --no-auto-start spawn --new-window -- bash --norc >/dev/null \
    || { cat /tmp/proxy.err >&2; fail "first connect through proxy failed"; }
  grep -q "downloaded on srv" /tmp/proxy.err || { cat /tmp/proxy.err >&2; fail "proxy did not install"; }
  WEZTERM_UNIX_SOCKET=$sock wezterm cli --no-auto-start list | grep -q bash || fail "pane not listed via proxy"
  pass "first connect through proxy installed the server and connected"
  kill "$bridge" 2>/dev/null || true
  ssh srv 'pkill -u $USER -f "[w]ezterm-mux-server"'
  # proxies of closed connections exit shortly after the mux server
  wait_until 30 wezterm-remote uninstall srv || { wezterm-remote status srv; fail "final uninstall failed"; }
}

if [[ $phase == user ]]; then user; exit 0; fi

setup_arch openssh xorg-server-xvfb mesa procps-ng python socat
install_pkgs pacman -U --noconfirm "$(ls "$ASSETS"/wezterm-pinned-*-x86_64.pkg.tar.zst)"
command -v wezterm-remote >/dev/null || fail "wezterm-remote not installed by the package"
python -m http.server 8000 --bind 0.0.0.0 --directory "$ASSETS" >/tmp/http.log 2>&1 &
wait_until 10 curl -fs http://127.0.0.1:8000/SHA256SUMS || fail "asset server did not start"
make_tester
as_tester bash /work/tests/in/e2e-auto.sh user
