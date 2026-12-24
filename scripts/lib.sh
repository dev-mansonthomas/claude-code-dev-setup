#!/usr/bin/env bash
# lib.sh — shared helpers for the claude-code-dev-setup scripts.
# Sourced by 01-setup.sh, 02-doctor.sh and every scripts/NN-*.sh.
# Not meant to be executed directly.

# ---------------------------------------------------------------------------
# Homebrew: quiet + deterministic for scripted installs (export 0 to opt out).
#   NO_ENV_HINTS   — hide the "did you know / future default" hint blocks
#   NO_AUTO_UPDATE — don't re-index all formulae on every single install call
# ---------------------------------------------------------------------------
export HOMEBREW_NO_ENV_HINTS="${HOMEBREW_NO_ENV_HINTS:-1}"
export HOMEBREW_NO_AUTO_UPDATE="${HOMEBREW_NO_AUTO_UPDATE:-1}"

# ---------------------------------------------------------------------------
# Colours (disabled when not a TTY or when NO_COLOR is set). KIT_STDOUT_TTY carries "stdout was a
# terminal" into a script that kit_log_start re-runs with its output piped through tee.
# ---------------------------------------------------------------------------
if [[ ( -t 1 || -n "${KIT_STDOUT_TTY:-}" ) && -z "${NO_COLOR:-}" ]]; then
  C_RESET=$'\033[0m'; C_BOLD=$'\033[1m'
  C_RED=$'\033[31m'; C_GREEN=$'\033[32m'; C_YELLOW=$'\033[33m'
  C_BLUE=$'\033[34m'; C_CYAN=$'\033[36m'
else
  C_RESET=""; C_BOLD=""; C_RED=""; C_GREEN=""; C_YELLOW=""; C_BLUE=""; C_CYAN=""
fi

# ---------------------------------------------------------------------------
# Logging
# ---------------------------------------------------------------------------
KIT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# kit_log_start <name> "$@" — call near the top of an entry script, after sourcing this file. It runs
# the script again with stdout+stderr shown on screen AND appended to
#   $KIT_ROOT/debug/logs/<name>-<YYYYMMDD-HHMMSS>.log   (git-ignored; never deleted automatically)
# then prints that log's absolute path last and exits with the script's own exit code. Stdin stays
# the terminal, so prompts work. No-op with -h/--help, inside an already-logged run (a kit script
# calling another), or with KIT_LOG set to anything (tests set KIT_LOG=off). KIT_LOG_DIR overrides
# the directory (tests). Not for scripts that
# end in a full-screen program (ccvm, 04-vm-auth.sh, 05-new-project.sh's launch): a TUI can't run
# with its output piped.
kit_log_start() {
  local name="$1" a rc dir="${KIT_LOG_DIR:-$KIT_ROOT/debug/logs}"
  shift
  [[ -z "${KIT_LOG:-}" ]] || return 0
  for a in "$@"; do case "$a" in -h|--help) return 0 ;; esac; done
  mkdir -p "$dir" 2>/dev/null || return 0
  KIT_LOG="$(cd "$dir" && pwd)/$name-$(date +%Y%m%d-%H%M%S).log"
  if [[ -t 1 ]]; then KIT_STDOUT_TTY=1; else KIT_STDOUT_TTY=""; fi
  export KIT_LOG KIT_STDOUT_TTY
  set +e
  trap ':' INT TERM   # Ctrl+C stops the run (children keep default handlers); we still print the path
  "${BASH:-bash}" "$0" "$@" 2>&1 | tee -a "$KIT_LOG"
  rc="${PIPESTATUS[0]}"
  printf '\nlog: %s\n' "$KIT_LOG" | tee -a "$KIT_LOG"
  exit "$rc"
}
log()   { printf '%s\n' "$*"; }
info()  { printf '%s•%s %s\n' "$C_BLUE" "$C_RESET" "$*"; }
ok()    { printf '%s✓%s %s\n' "$C_GREEN" "$C_RESET" "$*"; }
warn()  { printf '%s!%s %s\n' "$C_YELLOW" "$C_RESET" "$*" >&2; }
err()   { printf '%s✗%s %s\n' "$C_RED" "$C_RESET" "$*" >&2; }
die()   { err "$*"; exit 1; }

step()  { printf '\n%s%s==>%s %s%s\n' "$C_BOLD" "$C_CYAN" "$C_RESET" "$C_BOLD" "$*$C_RESET"; }

# ---------------------------------------------------------------------------
# Predicates
# ---------------------------------------------------------------------------
# has CMD -> true if CMD is on PATH
has() { command -v "$1" >/dev/null 2>&1; }

# ---------------------------------------------------------------------------
# Confirmation prompt. Returns 0 (yes) / 1 (no).
# Honours AUTO_YES=1 (set by `01-setup.sh --yes`) to answer yes non-interactively.
# Defaults to "yes" when stdin is not a TTY (CI) unless overridden.
# ---------------------------------------------------------------------------
confirm() {
  local prompt="${1:-Continue?}" reply
  if [[ "${AUTO_YES:-0}" == "1" ]]; then
    return 0
  fi
  if [[ ! -t 0 ]]; then
    return 0
  fi
  printf '%s [Y/n] ' "$prompt"
  read -r reply
  [[ -z "$reply" || "$reply" =~ ^[Yy]([Ee][Ss])?$ ]]
}

# ---------------------------------------------------------------------------
# Back up a path that is a *real* file/dir (not a symlink we manage) so we
# never silently clobber the user's existing config. No-op if absent or if
# it is already a symlink.  Backups go under ~/.claude/backups/setup-<ts>/.
# ---------------------------------------------------------------------------
: "${BACKUP_DIR:=$HOME/.claude/backups/setup-$(date +%Y%m%d-%H%M%S)}"

backup_path() {
  local target="$1"
  [[ -e "$target" || -L "$target" ]] || return 0   # nothing there
  if [[ -L "$target" ]]; then
    return 0                                        # our symlink — safe to replace
  fi
  mkdir -p "$BACKUP_DIR"
  local base; base="$(basename "$target")"
  cp -R "$target" "$BACKUP_DIR/$base"
  warn "Backed up existing $target -> $BACKUP_DIR/$base"
}

# ---------------------------------------------------------------------------
# OS guard — this kit targets Apple Silicon macOS.
# ---------------------------------------------------------------------------
require_macos_arm() {
  [[ "$(uname -s)" == "Darwin" ]] || die "This kit targets macOS. Detected: $(uname -s)"
  if [[ "$(uname -m)" != "arm64" ]]; then
    warn "Detected $(uname -m) (expected arm64 / Apple Silicon). Continuing anyway."
  fi
}

# ---------------------------------------------------------------------------
# Ensure a Homebrew package (formula or --cask) is installed.
#   ensure_brew <formula>
#   ensure_brew_cask <cask>
# ---------------------------------------------------------------------------
ensure_brew() {
  local pkg="$1"
  if brew list --formula "$pkg" >/dev/null 2>&1; then
    ok "$pkg already installed"
  else
    info "Installing $pkg via brew..."
    # NONINTERACTIVE: auto-confirm brew's "Do you want to proceed?" prompt (scripted install).
    NONINTERACTIVE=1 HOMEBREW_NO_ENV_HINTS=1 brew install "$pkg"
  fi
}

ensure_brew_cask() {
  local pkg="$1"
  if brew list --cask "$pkg" >/dev/null 2>&1; then
    ok "$pkg (cask) already installed"
  else
    info "Installing $pkg (cask) via brew..."
    NONINTERACTIVE=1 HOMEBREW_NO_ENV_HINTS=1 brew install --cask "$pkg"
  fi
}

# ---------------------------------------------------------------------------
# Resolve the claude binary even when PATH isn't fully loaded (non-login shell).
# Echoes the path, or nothing if not found.
# ---------------------------------------------------------------------------
claude_bin() {
  if has claude; then command -v claude; return 0; fi
  local c
  for c in "$HOME/.local/bin/claude" "/opt/homebrew/bin/claude" "$HOME/.claude/local/claude"; do
    [[ -x "$c" ]] && { printf '%s\n' "$c"; return 0; }
  done
  return 1
}

# Repo root (directory that contains this lib.sh's parent). Callers can rely on it.
# shellcheck disable=SC2034
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
