#!/usr/bin/env bash
# logind.sh: on Ubuntu 24.04 with systemd/logind defaults (KillUserProcesses=no,
# no linger), a mux server started over SSH keeps its socket in
# /run/user/<uid> after the user's last SSH session ends, and a new session
# reconnects to it. Run as PID-1-systemd container (tests/run.sh ubuntu-logind).
. /work/tests/in/common.sh
setup_ubuntu
install_pkgs apt-get install -y -q "$(ls "$ASSETS"/wezterm-pinned-headless_*_amd64.deb)"
ssh-keygen -A >/dev/null; systemctl reset-failed ssh; systemctl restart ssh || fail "sshd did not start"
useradd -m -s /bin/bash "$TESTER"; usermod -p '*' "$TESTER"
ssh-keygen -q -t ed25519 -N '' -f /root/k
install -d -m700 -o "$TESTER" /home/$TESTER/.ssh; install -m600 -o "$TESTER" /root/k.pub /home/$TESTER/.ssh/authorized_keys
S=(ssh -i /root/k -o StrictHostKeyChecking=no -o LogLevel=ERROR "$TESTER@localhost")
uid=$(id -u "$TESTER")
[[ $(busctl get-property org.freedesktop.login1 /org/freedesktop/login1 org.freedesktop.login1.Manager KillUserProcesses) == "b false" ]] \
  || fail "unexpected logind KillUserProcesses default"
"${S[@]}" 'wezterm cli --prefer-mux spawn --new-window -- sleep 100000 >/dev/null' || fail "spawn failed"
mpid=$(pgrep -u "$TESTER" -f wezterm-mux-server) || fail "no mux server"
sleep 30   # > UserStopDelaySec (10 s): logind would have removed the runtime dir by now
loginctl show-user "$TESTER" -p State -p Linger || true
kill -0 "$mpid" || fail "mux server died after logout"
[[ -S /run/user/$uid/wezterm/sock ]] || fail "runtime dir/socket removed after logout"
"${S[@]}" 'wezterm cli --prefer-mux --no-auto-start list' | grep -q sleep || fail "could not reconnect"
[[ $(pgrep -u "$TESTER" -f wezterm-mux-server) == "$mpid" ]] || fail "a new mux server was started"
pass "without linger, the mux server and its socket survive logout; reconnect reaches it"
