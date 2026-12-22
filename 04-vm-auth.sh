#!/usr/bin/env bash
# 04-vm-auth.sh — authenticate the VM's Claude with a long-lived OAuth token (host-side).
#
# Runs `claude setup-token` on the HOST (it opens a browser and prints a token), then stores
# the token in a host-only file (chmod 600). `ccvm` injects it into each VM session — the token
# is never written into the VM image or under ~/Projects, so it can't be committed.
#   Rotate: re-run this script.    Revoke: https://console.anthropic.com
#
# Reading the token — macOS: just COPY it (select + Cmd+C). The script watches the clipboard and
# picks up the new token by itself (no paste, no Enter, no keyboard input at all), then clears the
# clipboard. A token already in the clipboard before the run is ignored. Elsewhere (no pbpaste):
# paste it and press Enter (input hidden). The token is never shown and never in shell history.
#
# Why no keyboard input on macOS: `claude setup-token` is a full-screen TUI that can exit leaving
# the terminal in raw mode (Enter sends \r, which `read` never treats as end of line, so a prompt
# hangs). The script still resets the terminal (`stty sane`) afterwards, but never depends on it.
#
# Environment variables:
#   CC_TOKEN_FILE   where to store the token. Default ~/.config/claude-code-dev-setup/oauth-token.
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

# Clipboard polling knobs (tries x seconds = 5 min); tests shrink them.
_POLL_TRIES=300
_POLL_SLEEP=1

# normalize_token <raw> — print the single sk-ant-… token found in <raw>, or fail (prints nothing).
# Tolerates bracketed-paste markers, control bytes, line wraps and a whole copied line around it.
normalize_token() {
  local raw="$1" found n
  # Drop paste markers and CRs, join wrapped lines (trimming their edges), then any control byte.
  # Spaces inside a line are kept: they separate the token from a copied "Your OAuth token:" text.
  raw="$(printf '%s\n' "$raw" | sed $'s/\033\\[20[01]~//g' | tr -d '\r' \
    | awk '{ sub(/^[ \t]+/, ""); sub(/[ \t]+$/, ""); printf "%s", $0 }' | LC_ALL=C tr -d '\000-\037\177')"
  found="$(printf '%s\n' "$raw" | grep -oE 'sk-ant-[A-Za-z0-9_-]+' | sort -u)"
  n="$(printf '%s' "$found" | grep -c . || true)"
  if [[ "$n" != 1 || ${#found} -lt 40 ]]; then return 1; fi
  case "$found" in sk-ant-*sk-ant-*) return 1 ;; esac   # two tokens glued together
  printf '%s' "$found"
}

# read_token — read a hidden paste from stdin, including one split over several lines.
read_token() {
  local line all=""
  IFS= read -rs line || true
  all="$line"
  # The rest of a multi-line paste is already buffered: drain it instead of leaving it to the shell.
  while IFS= read -rs -t 1 line; do all="$all$line"; done
  if [[ -n "$line" ]]; then all="$all$line"; fi   # last chunk without a trailing newline
  printf '%s' "$all"
}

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

# save_token <token> <file> — atomic write: a 600 temp file in the same dir, then rename over the
# target (replaces a symlink instead of following it). A directory it creates is made 700.
save_token() {
  local tok="$1" file="$2" dir tmp
  dir="$(dirname "$file")"
  if [[ -d "$file" && ! -L "$file" ]]; then return 1; fi
  if [[ ! -d "$dir" ]]; then
    ( umask 077; mkdir -p "$dir" ) || return 1
  fi
  tmp="$(umask 077; mktemp "$dir/.oauth-token.XXXXXX")" || return 1
  if ! { printf '%s\n' "$tok" > "$tmp" && chmod 600 "$tmp" && mv -f "$tmp" "$file"; }; then
    rm -f "$tmp"; return 1
  fi
}

# Clipboard seams (macOS pbpaste/pbcopy); tests replace them so the real clipboard is never touched.
clip_available() { has pbpaste && has pbcopy; }
clip_get()       { pbpaste 2>/dev/null || true; }
clip_clear()     { printf '' | pbcopy 2>/dev/null || true; }

# wait_for_clipboard_token <old> — print the first valid token in the clipboard that differs from
# <old> (the token it held before the run, or empty). Fails after _POLL_TRIES x _POLL_SLEEP seconds.
wait_for_clipboard_token() {
  local old="$1" i=0 t
  while [[ "$i" -lt "$_POLL_TRIES" ]]; do
    if t="$(normalize_token "$(clip_get)")" && [[ "$t" != "$old" ]]; then printf '%s' "$t"; return 0; fi
    sleep "$_POLL_SLEEP"; i=$((i + 1))
  done
  return 1
}

main() {
  local token_file tok old="" rc=0
  token_file="${CC_TOKEN_FILE:-$HOME/.config/claude-code-dev-setup/oauth-token}"

  step "Authenticate the VM (host-side OAuth token)"
  has claude || die "Claude Code CLI not found on the host. Run ./01-setup.sh first (or open a new shell)."
  is_tty || die "Needs a terminal (it opens a browser for the login)."
  check_token_path "$token_file" \
    || die "Refusing to store the token in $token_file: ~/Projects is mounted into the VM. Pick a path outside it (CC_TOKEN_FILE)."

  if clip_available; then
    old="$(normalize_token "$(clip_get)" || true)"   # a token copied before this run is not "the new one"
    info "'claude setup-token' will open a browser. Approve it; it then prints an sk-ant-oat01-… token."
    info "Then just COPY the token (select it, Cmd+C): it is picked up from the clipboard — no paste, no Enter."
  else
    info "'claude setup-token' will open a browser. Approve it; it then prints an sk-ant-oat01-… token (copy it)."
  fi
  log ""
  if claude setup-token; then rc=0; else rc=$?; fi
  restore_tty
  log ""
  [[ "$rc" == 0 ]] || die "claude setup-token failed (needs a Claude Pro/Max/Team/Enterprise subscription)."

  if clip_available; then
    info "Waiting for the token in the clipboard: select it and press Cmd+C (up to $((_POLL_TRIES * _POLL_SLEEP / 60)) min; Ctrl+C cancels)..."
    tok="$(wait_for_clipboard_token "$old")" \
      || die "No new token appeared in the clipboard. Nothing saved — re-run ./04-vm-auth.sh."
    clip_clear   # don't leave the token in the clipboard
    info "Token picked up from the clipboard (clipboard now cleared)."
  else
    printf 'Paste the token, then press Enter (input hidden): '
    tok="$(normalize_token "$(read_token)")" \
      || { printf '\n'; die "That is not a token (expected one sk-ant-oat01-… string). Nothing saved — re-run ./04-vm-auth.sh."; }
    printf '\n'
  fi
  case "$tok" in
    sk-ant-oat01-*) ;;
    *) warn "Unexpected token prefix ${tok:0:13}… (expected sk-ant-oat01-) — saving it anyway." ;;
  esac
  ok "Token received: ${tok:0:13}… (${#tok} characters)."

  save_token "$tok" "$token_file" || die "Could not write $token_file — nothing saved."
  ok "Saved -> $token_file (chmod 600, host-only)."
  log ""
  log "  The token is still shown above in this terminal's scrollback: clear it (Cmd+K in iTerm2/Terminal)."
  log "  ccvm injects this token into each VM session (never stored in the VM)."
  log "  Test it:  ccvm <project>, then /status     Rotate: re-run ./04-vm-auth.sh     Revoke: https://console.anthropic.com"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then main "$@"; fi
