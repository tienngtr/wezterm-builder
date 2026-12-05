#!/usr/bin/env bash
# run.sh <suite> <assets-dir>
# Runs one test suite in fresh containers. Suites:
#   arch-native arch-portable arch-appimage ubuntu-native ubuntu-portable
#   e2e-native e2e-portable e2e-auto
#   ubuntu-logind (Podman only: systemd as PID 1; one-off verification, not in CI)
# Exit codes as in tests/in/common.sh (0 ok, 1 fail, 2 ABI, 75 infra).
set -euo pipefail
REPO=$(cd "$(dirname "$0")/.." && pwd)
. "$REPO/scripts/lib.sh"
suite=$1 assets=$(realpath "$2")
DOCKER=${DOCKER:-docker}
ARCH_IMAGE=${ARCH_IMAGE:-docker.io/library/archlinux:latest}
UBUNTU_IMAGE=${UBUNTU_IMAGE:-docker.io/library/ubuntu:24.04}

expected=$(sed -n 's/.*"upstream_version": *"\([^"]*\)".*/\1/p' "$assets"/buildinfo-*.json | sort -u)
[[ $(wc -l <<<"$expected") == 1 && -n $expected ]] || die "assets disagree on upstream version: $expected"

for img in "$ARCH_IMAGE" "$UBUNTU_IMAGE"; do
  retry 4 $DOCKER pull -q "$img" >/dev/null || exit 75
done

common=(-e EXPECTED_VERSION="$expected" -e ASSETS=/assets -v "$REPO:/work:ro" -v "$assets:/assets:ro")
run() { $DOCKER run --rm "${common[@]}" "$@"; }

log "suite $suite (expecting wezterm $expected)"
case $suite in
  arch-native) run "$ARCH_IMAGE" bash /work/tests/in/native.sh arch ;;
  arch-portable) run "$ARCH_IMAGE" bash /work/tests/in/portable.sh arch ;;
  arch-appimage)
    # FUSE is optional: without it the suite falls back to extract-and-run.
    fuse=(); [[ -e /dev/fuse ]] && fuse=(--device /dev/fuse --cap-add SYS_ADMIN --security-opt apparmor=unconfined)
    run "${fuse[@]}" "$ARCH_IMAGE" bash /work/tests/in/appimage.sh ;;
  ubuntu-logind)
    [[ $DOCKER == *podman* ]] || die "ubuntu-logind needs Podman (systemd as PID 1)"
    img=wzt-ubuntu-systemd
    printf '%s\n' "FROM $UBUNTU_IMAGE" \
      'RUN apt-get update -q && DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends systemd systemd-sysv dbus libpam-systemd openssh-server openssh-client procps && rm -f /etc/ssh/ssh_host_*' \
      | retry 3 $DOCKER build -q -t "$img" -f - . >/dev/null || exit 75
    id=wzt-$$-$RANDOM
    $DOCKER run -d --name "$id" --systemd=always "${common[@]}" "$img" /sbin/init >/dev/null
    trap '$DOCKER rm -f "$id" >/dev/null 2>&1 || true' EXIT
    sleep 5
    $DOCKER exec -e EXPECTED_VERSION="$expected" -e ASSETS=/assets "$id" bash /work/tests/in/logind.sh ;;
  ubuntu-native) run "$UBUNTU_IMAGE" bash /work/tests/in/native.sh ubuntu ;;
  ubuntu-portable) run "$UBUNTU_IMAGE" bash /work/tests/in/portable.sh ubuntu ;;
  e2e-native|e2e-portable|e2e-auto)
    variant=${suite#e2e-}
    client=/work/tests/in/e2e-client.sh; [[ $variant == auto ]] && client=/work/tests/in/e2e-auto.sh
    id=wzt-$$-$RANDOM
    shared=$(mktemp -d); chmod 755 "$shared"
    ssh-keygen -q -t ed25519 -N '' -C e2e -f "$shared/id_ed25519"
    chmod 644 "$shared/id_ed25519"   # read by the in-container users
    cleanup() { $DOCKER rm -f "$id-srv" >/dev/null 2>&1 || true; $DOCKER network rm "$id" >/dev/null 2>&1 || true; rm -rf "$shared"; }
    trap cleanup EXIT
    $DOCKER network create "$id" >/dev/null
    $DOCKER run -d --name "$id-srv" --hostname srv --network "$id" --network-alias srv \
      "${common[@]}" -v "$shared:/shared" "$UBUNTU_IMAGE" bash /work/tests/in/e2e-server.sh "$variant" >/dev/null
    for _ in $(seq 600); do
      [[ -e $shared/server-ready || -e $shared/server-failed ]] && break
      [[ $($DOCKER inspect -f '{{.State.Running}}' "$id-srv") == true ]] || break
      sleep 1
    done
    if [[ ! -e $shared/server-ready ]]; then
      $DOCKER logs "$id-srv" 2>&1 | tail -50
      rc=$($DOCKER inspect -f '{{.State.ExitCode}}' "$id-srv"); exit "$(( rc == 0 ? 1 : rc ))"
    fi
    rc=0
    run --network "$id" --hostname cli --network-alias cli -v "$shared:/shared" "$ARCH_IMAGE" bash "$client" || rc=$?
    if (( rc != 0 )); then log "server log"; $DOCKER logs "$id-srv" 2>&1 | tail -30; fi
    exit $rc
    ;;
  *) die "unknown suite $suite" ;;
esac
