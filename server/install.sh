#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the LocalNetworkAndroidAgents contributors
# Set up, update, check or clean this machine as an lna SERVER. Details: README.md.
#   server/install.sh            set up or repair (asks before every change; safe to run again)
#   server/install.sh update     git pull, then set up with the new code
#   server/install.sh check      report only; changes nothing
#   server/install.sh clean      list what lna set up here; add --apply to remove it
#   server/install.sh setup      make the AVDs CLIENTs asked for (logged in ~/lna/setup-requests.txt), each after a y
#   server/install.sh --help     all commands and options
set -euo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if ! command -v python3 >/dev/null 2>&1; then
  echo "SERVER FAIL  python3 is missing (this installer runs on it)."
  for pm in apt-get dnf zypper pacman; do
    if command -v "$pm" >/dev/null 2>&1; then
      case "$pm" in pacman) cmd=(sudo pacman -S --needed python);; *) cmd=(sudo "$pm" install -y python3);; esac
      read -r -p "SERVER ?     install it now with: ${cmd[*]} ? [Y/n] " a </dev/tty || a=n
      [[ "${a:-y}" =~ ^[yY] ]] && "${cmd[@]}" && exec "$0" "$@"
      break
    fi
  done
  exit 1
fi
exec python3 -I "$REPO/lib/lna_setup.py" server "$@"
