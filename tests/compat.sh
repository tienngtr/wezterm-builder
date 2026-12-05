#!/usr/bin/env bash
# compat.sh <assets-dir>
# Weekly check of the published Arch packages against a fully updated Arch
# Linux. Prints and records one verdict:
#   compatible    everything passed
#   incompatible  a dependency/ABI failure (exit 2) reproduced on a second,
#                 fresh run -> triggers an Arch-only rebuild
#   inconclusive  network/mirror problems persisted -> no rebuild, retried next week
#   failed        some other test failure -> needs a human, no rebuild
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
assets=$1
suites=(arch-native arch-portable arch-appimage e2e-native)

run_suite() { # retries infrastructure failures, returns the final exit code
  local s=$1 rc
  for attempt in 1 2 3; do
    bash "$HERE/run.sh" "$s" "$assets"; rc=$?
    (( rc == 75 )) || return $rc
    echo "::warning::$s: infrastructure failure (attempt $attempt)"; sleep $((attempt * 60))
  done
  return 75
}

verdict=compatible
for s in "${suites[@]}"; do
  echo "::group::$s"; run_suite "$s"; rc=$?; echo "::endgroup::"
  case $rc in
    0) echo "$s: ok" ;;
    2)
      echo "::warning::$s: dependency/ABI failure, confirming with a fresh run"
      echo "::group::$s (confirmation)"; run_suite "$s"; rc2=$?; echo "::endgroup::"
      if (( rc2 == 2 )); then verdict=incompatible; echo "::error::$s: confirmed dependency/ABI incompatibility"
      elif (( rc2 != 0 )) && [[ $verdict == compatible ]]; then verdict=failed; fi
      ;;
    75) [[ $verdict == compatible ]] && verdict=inconclusive ;;
    *) [[ $verdict != incompatible ]] && verdict=failed; echo "::error::$s failed (exit $rc)" ;;
  esac
done
echo "verdict: $verdict"
[[ -n ${GITHUB_OUTPUT:-} ]] && echo "verdict=$verdict" >> "$GITHUB_OUTPUT"
exit 0
