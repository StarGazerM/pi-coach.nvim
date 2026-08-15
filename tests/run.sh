#!/bin/sh
set -eu

repository_root=$(CDPATH= cd -P "$(dirname "$0")/.." && pwd -P)
pi_coach_state_root=$(mktemp -d "${TMPDIR:-/tmp}/pi-coach-state.XXXXXX")
trap 'rm -rf "$pi_coach_state_root"' EXIT HUP INT TERM

XDG_STATE_HOME="$pi_coach_state_root" PI_COACH_TEST_ROOT="$repository_root" \
  nvim --clean --headless -l "$repository_root/tests/goal_spec.lua"
"$repository_root/tests/install_spec.sh"
