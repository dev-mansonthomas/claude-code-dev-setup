#!/usr/bin/env bash
# skills-update — review and apply upstream updates to the globally-installed Agent Skills.
#
# For every skill source in ~/.claude/skill-sources: fetch the latest upstream and scan what changed
# in the skills you actually link for risk signals: a new or changed script, a new executable, a
# binary, hook/settings/MCP/plugin config, an `allowed-tools` change, curl/wget, pipe-to-shell /
# eval / sudo / rm -rf, credential paths. An update with no signal (prose/docs only) is applied with
# a one-line summary. An update with signals is shown (signals, latest upstream commit, diffstat)
# and only applied if you answer y. Signals are heuristics: a SKILL.md's prose is itself
# instructions, so use --ask-all if you want to read every update.
#
# Usage: skills-update [--check | --ask-all | --yes] [-h | --help]
#   (no option)  auto-apply clean updates, ask [y/N] for those with risk signals; needs a terminal.
#   --ask-all    ask [y/N] for every update, even clean ones (the pre-signal behaviour).
#   --check      only report which sources have updates waiting (+ their signal count); change nothing.
#   --yes, -y    apply every update without asking or scanning (same effect as SKILLS_AUTO_APPLY=1).
#
# Exit status: 0 when every source was fetched/handled; 1 if any source failed (offline, deleted or
# private repo, unreadable clone) — so a script or a glance at $? can tell "nothing updated" from
# "already up to date".
#
# Environment variables: see `20-skills.sh --help` (SKILLS_AUTO_APPLY, SKILLS_SRC_DIR, NO_COLOR).
set -euo pipefail

# Resolve this script's real directory even when invoked via a PATH symlink (portable:
# BSD/macOS `readlink` has no -f, so follow the link chain by hand).
src="${BASH_SOURCE[0]}"
while [ -L "$src" ]; do
  dir="$(cd -P "$(dirname "$src")" && pwd)"
  src="$(readlink "$src")"
  case "$src" in /*) ;; *) src="$dir/$src" ;; esac
done
HERE="$(cd -P "$(dirname "$src")" && pwd)"

# Own help (the header above), not 20-skills.sh's.
case "${1:-}" in
  -h|--help) sed -n '2,/^set -/{/^set -/!p;}' "$src" | sed 's/^# \{0,1\}//'; exit 0 ;;
esac

# --review --strict are the defaults for this command; a later --check/--yes from the user overrides
# --review because 20-skills.sh applies options in order.
exec bash "$HERE/20-skills.sh" --review --strict "$@"
