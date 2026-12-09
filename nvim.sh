#!/usr/bin/env sh
# assert tools for neovim checks existence and do checks
# POSIX.1-2024 has pipefail
# shellcheck disable=SC3040
set -euo pipefail

if [ -n "${1:-}" ]; then
    NVIM_BIN="$1"
elif command -v nvim >/dev/null 2>&1; then
    NVIM_BIN="$(command -v nvim)"
else
    NVIM_BIN="$HOME/.local/nvim-master/bin/nvim"
fi

if ! command -v emmylua_check >/dev/null 2>&1; then
    printf 'Error: emmylua_check not in PATH.\n' >&2
    exit 1
fi
if ! test -x "$NVIM_BIN"; then
    printf 'Error: no executable nvim binary found at %s\n' "$NVIM_BIN" >&2
    exit 1
fi
VIMRUNTIME=$("$NVIM_BIN" --headless -u NONE -c 'lua io.write(vim.env.VIMRUNTIME)' -c 'qa' 2>&1) emmylua_check --warnings-as-errors .
