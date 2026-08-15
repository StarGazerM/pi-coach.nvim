#!/bin/sh
set -eu

repository_root=$(CDPATH= cd -P "$(dirname "$0")/.." && pwd -P)
pi_coach_test_root=$(mktemp -d "${TMPDIR:-/tmp}/pi-coach-install.XXXXXX")
trap 'rm -rf "$pi_coach_test_root"' EXIT HUP INT TERM

symlink_config="$pi_coach_test_root/symlink/config"
symlink_data="$pi_coach_test_root/symlink/data"
managed_file="$pi_coach_test_root/managed-pi-coach.lua"
mkdir -p "$symlink_config/nvim/lua/plugins" "$symlink_data"
printf '%s\n' '-- managed by dotfiles' > "$managed_file"
ln -s "$managed_file" "$symlink_config/nvim/lua/plugins/pi-coach.lua"

if XDG_CONFIG_HOME="$symlink_config" XDG_DATA_HOME="$symlink_data" PI_COACH_SKIP_INSTALL=1 \
  "$repository_root/install.sh" > "$pi_coach_test_root/symlink-output" 2>&1; then
  echo "installer unexpectedly accepted a symlinked target" >&2
  exit 1
fi
grep -q "Refusing to write through symlink" "$pi_coach_test_root/symlink-output"
grep -q "managed by dotfiles" "$managed_file"
test ! -e "$symlink_config/nvim/lua/pi-coach/init.lua"

plain_config="$pi_coach_test_root/plain/config"
plain_data="$pi_coach_test_root/plain/data"
mkdir -p "$plain_config/nvim" "$plain_data"
XDG_CONFIG_HOME="$plain_config" XDG_DATA_HOME="$plain_data" PI_COACH_SKIP_INSTALL=1 \
  "$repository_root/install.sh" >/dev/null
cmp "$repository_root/lua/pi-coach/init.lua" "$plain_config/nvim/lua/pi-coach/init.lua"
cmp "$repository_root/lua/plugins/pi-coach.lua" "$plain_config/nvim/lua/plugins/pi-coach.lua"
test ! -e "$plain_config/nvim/lua/plugins/cmdline-quiet.lua"

XDG_CONFIG_HOME="$plain_config" XDG_DATA_HOME="$plain_data" PI_COACH_SKIP_INSTALL=1 \
  PI_COACH_INSTALL_CMDLINE_QUIET=1 "$repository_root/install.sh" >/dev/null
cmp "$repository_root/lua/plugins/cmdline-quiet.lua" "$plain_config/nvim/lua/plugins/cmdline-quiet.lua"

failure_config="$pi_coach_test_root/failure/config"
failure_data="$pi_coach_test_root/failure/data"
failure_bin="$pi_coach_test_root/failure/bin"
mkdir -p "$failure_config/nvim" "$failure_data" "$failure_bin"
printf '%s\n' '#!/bin/sh' 'exit 1' > "$failure_bin/nvim"
chmod +x "$failure_bin/nvim"
if PATH="$failure_bin:$PATH" XDG_CONFIG_HOME="$failure_config" XDG_DATA_HOME="$failure_data" \
  "$repository_root/install.sh" > "$pi_coach_test_root/failure-output" 2>&1; then
  echo "installer unexpectedly succeeded after dependency installation failed" >&2
  exit 1
fi
grep -q "nvim-pi installation failed" "$pi_coach_test_root/failure-output"
if grep -q "Pi Code Coach is enabled" "$pi_coach_test_root/failure-output"; then
  echo "installer reported success after dependency installation failed" >&2
  exit 1
fi

echo "install_spec: ok"
