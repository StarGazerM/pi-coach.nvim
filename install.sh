#!/bin/sh
set -eu

package_dir=$(CDPATH= cd -P "$(dirname "$0")" && pwd -P)
nvim_config_dir=${XDG_CONFIG_HOME:-"${HOME}/.config"}/nvim
backup_stamp=$(date +%Y%m%d-%H%M%S)

if [ ! -d "$nvim_config_dir" ]; then
  echo "Neovim configuration not found at: $nvim_config_dir" >&2
  echo "Set XDG_CONFIG_HOME if your configuration is stored elsewhere." >&2
  exit 1
fi

check_symlink() {
  if [ -L "$1" ] && [ "${PI_COACH_ALLOW_SYMLINKS:-0}" != "1" ]; then
    echo "Refusing to write through symlink: $1" >&2
    echo "Update the managed dotfiles source directly, or rerun with PI_COACH_ALLOW_SYMLINKS=1." >&2
    exit 1
  fi
}

check_symlink "$nvim_config_dir"
check_symlink "$nvim_config_dir/lua"
check_symlink "$nvim_config_dir/lua/pi-coach"
check_symlink "$nvim_config_dir/lua/plugins"
check_symlink "$nvim_config_dir/lua/pi-coach/init.lua"
check_symlink "$nvim_config_dir/lua/plugins/pi-coach.lua"

install_file() {
  source_file=$1
  target_file=$2

  mkdir -p "$(dirname "$target_file")"
  if [ -f "$target_file" ]; then
    if cmp -s "$source_file" "$target_file"; then
      echo "Already current: $target_file"
      return
    fi
    backup_file="${target_file}.backup-${backup_stamp}"
    cp -p "$target_file" "$backup_file"
    echo "Backed up: $backup_file"
  fi

  cp "$source_file" "$target_file"
  echo "Installed: $target_file"
}

install_file \
  "$package_dir/lua/pi-coach/init.lua" \
  "$nvim_config_dir/lua/pi-coach/init.lua"
install_file \
  "$package_dir/lua/plugins/pi-coach.lua" \
  "$nvim_config_dir/lua/plugins/pi-coach.lua"

if [ "${PI_COACH_INSTALL_CMDLINE_QUIET:-0}" = "1" ]; then
  check_symlink "$nvim_config_dir/lua/plugins/cmdline-quiet.lua"
  install_file \
    "$package_dir/lua/plugins/cmdline-quiet.lua" \
    "$nvim_config_dir/lua/plugins/cmdline-quiet.lua"
else
  echo "Leaving existing ':' command-line completion behavior unchanged."
fi

pi_coach_dependency_ok=1
if [ "${PI_COACH_SKIP_INSTALL:-${PI_COACH_SKIP_SYNC:-0}}" = "1" ]; then
  echo "Skipping nvim-pi installation (PI_COACH_SKIP_INSTALL=1)."
elif command -v nvim >/dev/null 2>&1; then
  echo "Installing the nvim-pi dependency..."
  if nvim --headless "+Lazy! install nvim-pi" +qa; then
    echo "nvim-pi installation completed."
  else
    echo "The coach files were installed, but nvim-pi installation failed." >&2
    echo "Open Neovim and run :Lazy install nvim-pi manually." >&2
    pi_coach_dependency_ok=0
  fi
else
  echo "Neovim was not found on PATH; run :Lazy install nvim-pi after opening Neovim." >&2
  pi_coach_dependency_ok=0
fi

if command -v pi >/dev/null 2>&1; then
  echo "Pi is installed. If needed, run pi and enter /login."
else
  echo "Pi is not installed. Install it from https://pi.dev, then run pi and enter /login." >&2
fi

if [ "$pi_coach_dependency_ok" != "1" ]; then
  exit 1
fi

echo "Pi Code Coach is enabled by default. Restart Neovim and press <leader>ac."
