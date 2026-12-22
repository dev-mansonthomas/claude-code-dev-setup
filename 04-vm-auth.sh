#!/usr/bin/env bash
# 04-vm-auth.sh — authenticate the VM's Claude with a long-lived OAuth token (host-side).
#
# Prepares a host-only token file (chmod 600, in a 700 directory), runs `claude setup-token` on the
# HOST (it opens a browser and prints an sk-ant-oat01-… token), then tells you which file to put
# that token in. You write it yourself (e.g. `vi <file>`): the script never reads the token, so
# there is no prompt that can hang and no second copy of it on screen. `ccvm` injects the file's
# content into each VM session — the token is never written into the VM image or under ~/Projects.
#   Rotate: re-run this script.    Revoke: https://console.anthropic.com
#
# Environment variables:
#   CC_TOKEN_FILE   where the token lives. Default ~/.config/claude-code-dev-setup/oauth-token.
#                   Refused under ~/Projects: that folder is mounted into the VM.
#   NO_COLOR        any non-empty value disables colours.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib.sh
source "$HERE/scripts/lib.sh"
# Script mode only: abort on unexpected errors. When sourced (tests) nothing runs and the caller's
# shell options are untouched.
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then set -e; fi

is_tty() { [[ -t 0 && -t 1 ]]; }

# Put the tty back in cooked mode after the TUI. SIGTTOU is ignored around it so the call can't
# stop the script if the TUI left another process group in the foreground.
restore_tty() { trap '' TTOU; stty sane 2>/dev/null || true; trap - TTOU; }

_lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }

# check_token_path <file> — refuse a location inside ~/Projects (mounted into the VM), also through
# a symlinked parent; case-insensitive, like the default macOS filesystem.
check_token_path() {
  local file="$1" projects="$HOME/Projects" dir real
  case "$(_lower "$file")" in "$(_lower "$projects")"/*) return 1 ;; esac
  dir="$(dirname "$file")"
  while [[ ! -d "$dir" && "$dir" != / ]]; do dir="$(dirname "$dir")"; done
  real="$(cd -P "$dir" 2>/dev/null && pwd -P)" || return 1
  projects="$(cd -P "$projects" 2>/dev/null && pwd -P || printf '%s' "$projects")"
  case "$(_lower "$real")/" in "$(_lower "$projects")"/*) return 1 ;; esac
  return 0
}

# prepare_token_file <file> — make sure <file> exists as a regular 600 file, so the editor writes
# into a private file from the first keystroke. A directory it creates is 700; an existing file
# keeps its content (only its mode is tightened). A symlink or a directory at <file> is refused.
prepare_token_file() {
  local file="$1" dir
  if [[ -L "$file" || -d "$file" ]]; then return 1; fi
  dir="$(dirname "$file")"
  if [[ ! -d "$dir" ]]; then ( umask 077; mkdir -p "$dir" ) || return 1; fi
  if [[ ! -e "$file" ]]; then ( umask 077; : > "$file" ) || return 1; fi
  chmod 600 "$file"
}

main() {
  local token_file rc=0
  token_file="${CC_TOKEN_FILE:-$HOME/.config/claude-code-dev-setup/oauth-token}"

  step "Authenticate the VM (host-side OAuth token)"
  has claude || die "Claude Code CLI not found on the host. Run ./01-setup.sh first (or open a new shell)."
  is_tty || die "Needs a terminal (it opens a browser for the login)."
  check_token_path "$token_file" \
    || die "Refusing to store the token in $token_file: ~/Projects is mounted into the VM. Pick a path outside it (CC_TOKEN_FILE)."
  prepare_token_file "$token_file" \
    || die "Cannot prepare $token_file (a symlink or a directory is in the way, or no write access)."

  info "'claude setup-token' will open a browser. Approve it; it then prints an sk-ant-oat01-… token."
  log ""
  if claude setup-token; then rc=0; else rc=$?; fi
  restore_tty
  log ""
  [[ "$rc" == 0 ]] || die "claude setup-token failed (needs a Claude Pro/Max/Team/Enterprise subscription)."

  ok "Now put that token in the host-only file (already created, chmod 600):"
  log ""
  log "    vi $token_file"
  log ""
  log "  The file must contain ONLY the sk-ant-oat01-… token (one line; replace any old token)."
  log "  Then clear this terminal's scrollback (Cmd+K): the token is shown above."
  log "  ccvm injects the file into each VM session (never stored in the VM)."
  log "  Test it:  ccvm <project>, then /status     Rotate: re-run ./04-vm-auth.sh     Revoke: https://console.anthropic.com"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then main "$@"; fi
