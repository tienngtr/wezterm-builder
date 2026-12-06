#!/usr/bin/env bash
# srv.sh <command> [arg]: inspect the test server as "tester" over ssh, i.e. in
# the same environment as the Windows client's sessions. Run as root in WSL.
set -euo pipefail
ssh -q -i /root/srv_key -p 2222 -o BatchMode=yes -o StrictHostKeyChecking=no \
  -o UserKnownHostsFile=/dev/null tester@127.0.0.1 bash -s -- "$@" <<'REMOTE'
set -euo pipefail
w=$(ls -d ~/.wezterm-server/versions/*/bin/wezterm 2>/dev/null | head -n1 || true)
cli() { "$w" cli --no-auto-start "$@"; }
case $1 in
  true) ;;
  env) env ;;
  versions) ls ~/.wezterm-server/versions ;;
  version) "$w" --version ;;
  mux) pgrep -u "$USER" -f '[w]ezterm-mux-server' ;;
  has-text) # MARK: some remote pane shows MARK
    for p in $(cli list --format json | sed -n 's/.*"pane_id": *\([0-9]*\).*/\1/p'); do
      cli get-text --pane-id "$p" | grep -q -- "$2" && exit 0
    done
    exit 1 ;;
  panes) cli list --format json | grep -c '"pane_id"' ;;
  stop) pkill -u "$USER" -f '[w]ezterm-mux-server' || true ;;
  home) find ~ -mindepth 1 -maxdepth 2 -not -path '*/.ssh*' -not -name .bash_history | sort ;;
  *) echo "unknown command $1" >&2; exit 2 ;;
esac
REMOTE
