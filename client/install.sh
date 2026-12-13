#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the LocalNetworkAndroidAgents contributors
# Set up, update, check or clean this machine as an lna CLIENT. Details: README.md.
#   client/install.sh            set up or repair (asks before every change; safe to run again)
#   client/install.sh update     git pull, then set up with the new code
#   client/install.sh check      report only; changes nothing
#   client/install.sh clean      list what lna set up here; add --apply to remove it
#   client/install.sh --help     all commands and options
set -euo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if ! command -v python3 >/dev/null 2>&1; then
  echo "CLIENT FAIL  python3 is missing (this installer runs on it)."
  for pm in apt-get dnf zypper pacman; do
    if command -v "$pm" >/dev/null 2>&1; then
      case "$pm" in pacman) cmd=(sudo pacman -S --needed python);; *) cmd=(sudo "$pm" install -y python3);; esac
      read -r -p "CLIENT ?     install it now with: ${cmd[*]} ? [Y/n] " a </dev/tty || a=n
      [[ "${a:-y}" =~ ^[yY] ]] && "${cmd[@]}" && exec "$0" "$@"
      break
    fi
  done
  exit 1
fi
exec python3 -I "$REPO/lib/lna_setup.py" client "$@"
