# shellcheck shell=bash
# Shared helpers for build, packaging and test scripts.

log() { printf '\n==> %s\n' "$*" >&2; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

# retry <attempts> <cmd...>: retry a command with linear backoff. Used for every
# network operation so transient failures do not fail (or rebuild) anything.
retry() {
  local attempts=$1 n=1; shift
  until "$@"; do
    if (( n >= attempts )); then
      printf 'retry: giving up after %d attempts: %s\n' "$n" "$*" >&2
      return 1
    fi
    printf 'retry: attempt %d failed, retrying in %ds: %s\n' "$n" "$((n * 10))" "$*" >&2
    sleep $((n * 10)); n=$((n + 1))
  done
}

# Version helpers. UPSTREAM_VERSION is wezterm's own version string
# (YYYYMMDD-HHMMSS-hash), PKG_VERSION is the distro-safe form.
pkg_version_of() { echo "${1//-/.}"; }
