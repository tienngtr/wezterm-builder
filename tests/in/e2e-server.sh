#!/usr/bin/env bash
# e2e-server.sh <native|portable>: Ubuntu 24.04 SSH server with the headless
# package (native) or the rootless bundle installed for the login user.
. /work/tests/in/common.sh
variant=$1
trap 'echo failed > /shared/server-failed' ERR

case $variant in
  native)
    setup_ubuntu openssh-server procps
    install_pkgs apt-get install -y -q --no-install-recommends "$(ls "$ASSETS"/wezterm-pinned-headless_*_amd64.deb)"
    echo wezterm > /shared/remote-wezterm   # on the default PATH
    ;;
  portable)
    bundle=$(ls "$ASSETS"/wezterm-pinned-*-ubuntu24.04-x86_64-portable.tar.xz)
    deps=$(tar -xJOf "$bundle" --wildcards '*/BUNDLE' | sed -n 's/^DEPENDS=//p')
    # shellcheck disable=SC2086
    setup_ubuntu openssh-server procps xz-utils $deps
    ;;
esac
make_tester
install -d -m 700 -o "$TESTER" "/home/$TESTER/.ssh"
install -m 600 -o "$TESTER" /shared/id_ed25519.pub "/home/$TESTER/.ssh/authorized_keys"
if [[ $variant == portable ]]; then
  # Default (self-contained) install: nothing is linked into PATH, so the
  # client uses the absolute path that `wezterm-portable path` prints.
  as_tester bash -c 'd=$(mktemp -d); tar -C "$d" -xJf "$0"; "$d"/wezterm-pinned-*/wezterm-portable install' "$bundle"
  as_tester bash -c '~/.local/share/wezterm-portable/current/wezterm-portable path' > /shared/remote-wezterm
fi
mkdir -p /run/sshd; ssh-keygen -A
/usr/sbin/sshd -e -o PasswordAuthentication=no
touch /shared/server-ready
exec sleep infinity
