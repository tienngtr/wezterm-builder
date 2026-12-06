#!/usr/bin/env bash
# server.sh <assets-dir> <shared-dir>
# Runs as root in WSL (Ubuntu 24.04) on the Windows test runner: an SSH server
# for user "tester" without WezTerm, and a local HTTP mirror of the release
# assets for the server-side automatic install. Stays in the foreground so the
# WSL instance keeps running for the whole test.
set -euo pipefail
assets=$1 shared=$2
id tester >/dev/null 2>&1 || useradd -m -s /bin/bash tester
rm -f "$shared"/server-* "$shared"/id_ed25519* "$shared"/known_hosts
ssh-keygen -q -t ed25519 -N '' -C win-e2e -f "$shared/id_ed25519"
install -d -m700 -o tester -g tester ~tester/.ssh
install -m600 -o tester -g tester "$shared/id_ed25519.pub" ~tester/.ssh/authorized_keys
install -m600 "$shared/id_ed25519" /root/srv_key   # drvfs files are too open for ssh
ssh-keygen -A >/dev/null; mkdir -p /run/sshd
/usr/sbin/sshd -p 2222 -o ListenAddress=0.0.0.0 -o PasswordAuthentication=no -E /tmp/sshd.log
for k in /etc/ssh/ssh_host_*_key.pub; do
  printf '[127.0.0.1]:2222 %s\n' "$(cut -d' ' -f1,2 "$k")"
done > "$shared/known_hosts"
(cd "$assets" && exec python3 -m http.server 8000 --bind 127.0.0.1 >/tmp/http.log 2>&1) &
for _ in $(seq 30); do
  if bash "$(dirname "$0")/srv.sh" true 2>/dev/null && curl -fsS -o /dev/null http://127.0.0.1:8000/SHA256SUMS; then
    echo "server: $(. /etc/os-release; echo "$PRETTY_NAME"), kernel $(uname -r), XDG_RUNTIME_DIR in ssh sessions: $(bash "$(dirname "$0")/srv.sh" env | sed -n 's/^XDG_RUNTIME_DIR=//p')"
    bash "$(dirname "$0")/srv.sh" home > "$shared/server-home-before"
    touch "$shared/server-ready"
    exec sleep infinity
  fi
  sleep 1
done
echo "server did not come up"; cat /tmp/sshd.log /tmp/http.log; touch "$shared/server-failed"; exit 1
