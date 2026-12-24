#!/usr/bin/env bash
# Tests for ccvm: -h/--help works without Colima and documents every option + environment variable,
# and the documented behaviour (permission mode switches, argument forwarding and refusal, ~/Projects
# guard) is what the script actually does. A fake `colima` on PATH records the command that would run
# in the VM, so no VM is needed. HOME is a throwaway directory.
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
# shellcheck source=tests/lib-test.sh
. "$HERE/lib-test.sh"

contains() { printf '%s' "$1" | grep -q -- "$2"; }
yn()       { if "$@"; then echo yes; else echo no; fi; }
unset CCVM_SAFE CCVM_YOLO CCVM_MODEL CCVM_EFFORT CCVM_PROMPT_AUDIT CLAUDE_CODE_OAUTH_TOKEN CC_TOKEN_FILE

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home/Projects/app" "$T/bin" "$T/elsewhere"
cat > "$T/bin/colima" <<'EOF'
#!/bin/bash
case "$1" in
  status) exit 0 ;;
  ssh)    shift; [ "$1" = "--" ] && shift; printf '%s\n' "$*" >> "$FAKE_LOG"; exit 0 ;;
esac
EOF
chmod +x "$T/bin/colima"
CCVM="$ROOT/ccvm"
# run_ccvm <args...> — with the fake colima, no `code`, throwaway HOME; sets OUT, CODE, CMD (last VM command)
run_ccvm() {
  : > "$T/log"
  OUT="$(HOME="$T/home" PATH="$T/bin:/usr/bin:/bin" FAKE_LOG="$T/log" bash "$CCVM" "$@" 2>&1 </dev/null)"; CODE=$?
  CMD="$(tail -1 "$T/log")"
}

# --- 1. help: both spellings, no Colima needed -------------------------------------------------
for flag in -h --help; do
  HELP="$(HOME="$T/home" PATH=/usr/bin:/bin bash "$CCVM" "$flag" 2>&1)"; CODE=$?
  assert_eq "$flag exits 0 without colima"   "$CODE" "0"
  assert_eq "$flag prints the help"          "$(yn contains "$HELP" 'USAGE')" "yes"
done
for s in "USAGE" "NEW PROJECT" "05-new-project.sh" "<project>" "claude-args" "WHAT A SESSION DOES" \
         "PERMISSION MODE" "MODEL AND EFFORT" "ENVIRONMENT VARIABLES" "EXIT STATUS" "EXAMPLES" "--worktree"; do
  assert_eq "help covers: $s"                "$(yn contains "$HELP" "$s")" "yes"
done
# Drift guard: every ${VAR:-…} the script reads must be documented in the help.
while IFS= read -r n; do
  assert_eq "help documents $n"              "$(yn contains "$HELP" "$n")" "yes"
done < <(grep -ohE '\$\{[A-Z][A-Z0-9_]*(:-|:=|-|=)' "$CCVM" | sed -E 's/^\$\{//; s/(:-|:=|-|=)$//' | sort -u)

# --- 2. permission mode switches behave as documented ------------------------------------------
run_ccvm app
assert_eq "default -> auto"                  "$(yn contains "$CMD" 'claude --permission-mode auto')" "yes"
CCVM_SAFE=1 run_ccvm app
assert_eq "CCVM_SAFE=1 -> acceptEdits"       "$(yn contains "$CMD" '--permission-mode acceptEdits')" "yes"
CCVM_SAFE=0 run_ccvm app
assert_eq "CCVM_SAFE=0 -> off (auto)"        "$(yn contains "$CMD" '--permission-mode auto')" "yes"
CCVM_SAFE=1 CCVM_YOLO=1 run_ccvm app
assert_eq "CCVM_YOLO wins over CCVM_SAFE"    "$(yn contains "$CMD" '--dangerously-skip-permissions')" "yes"
CCVM_YOLO=0 run_ccvm app
assert_eq "CCVM_YOLO=0 -> off (auto)"        "$(yn contains "$CMD" '--permission-mode auto')" "yes"

# --- 3. arguments --------------------------------------------------------------------------------
run_ccvm app --worktree gps-live
assert_eq "safe args are forwarded"          "$(yn contains "$CMD" 'auto --worktree gps-live')" "yes"
run_ccvm app --help
assert_eq "<project> --help goes to claude"  "$(yn contains "$CMD" 'auto --help')" "yes"
run_ccvm app 'x y'
assert_eq "arg with a space -> exit 2"       "$CODE" "2"
assert_eq "refused arg never reaches the VM" "$CMD" ""
# shellcheck disable=SC2016  # the literal $(id) is the point: it must be refused, never expanded
run_ccvm app '$(id)'
assert_eq "shell metachar -> exit 2"         "$CODE" "2"
run_ccvm nope
assert_eq "unknown project -> exit 1"        "$CODE" "1"
run_ccvm "$T/elsewhere"
assert_eq "outside ~/Projects -> exit 1"     "$CODE" "1"
assert_eq "outside ~/Projects is explained"  "$(yn contains "$OUT" "isn't mounted")" "yes"

# --- 4. the token never appears on the VM command line -------------------------------------------
CLAUDE_CODE_OAUTH_TOKEN=sk-secret-123 run_ccvm app
assert_eq "token not in the VM command"      "$(yn contains "$(cat "$T/log")" 'sk-secret-123')" "no"

# --- 5. model + effort defaults and overrides ---------------------------------------------------
has_str() { printf '%s' "$1" | grep -qF -- "$2"; }   # fixed string: [1m] is not a bracket expression
run_ccvm app
assert_eq "default opusplan[1m] + high"      "$(yn has_str "$CMD" "auto --model 'opusplan[1m]' --effort high")" "yes"
# The VM shell must receive the model literally, even when a file matches the glob opusplan[1m].
: > "$T/home/Projects/app/opusplan1"
cat > "$T/bin/claude" <<'EOF'
#!/bin/sh
printf '%s\n' "$@"
EOF
chmod +x "$T/bin/claude"
ARGV="$(cd "$T/home/Projects/app" && PATH="$T/bin:/usr/bin:/bin" bash -c "${CMD#bash -lc }")"
assert_eq "VM shell gets opusplan[1m] literally" "$(yn grep -qxF 'opusplan[1m]' <<<"$ARGV")" "yes"
rm -f "$T/home/Projects/app/opusplan1" "$T/bin/claude"
run_ccvm app --worktree s1
assert_eq "defaults come after forwarded"    "$(yn has_str "$CMD" "auto --worktree s1 --model 'opusplan[1m]' --effort high")" "yes"
CCVM_MODEL=opus CCVM_EFFORT=xhigh run_ccvm app
assert_eq "CCVM_MODEL/CCVM_EFFORT override"  "$(yn has_str "$CMD" "--model 'opus' --effort xhigh")" "yes"
CCVM_MODEL='opus[1m]' run_ccvm app
assert_eq "CCVM_MODEL accepts [1m]"          "$(yn has_str "$CMD" "--model 'opus[1m]'")" "yes"
CCVM_EFFORT='high[1m]' run_ccvm app
assert_eq "CCVM_EFFORT refuses [ ] -> exit 2" "$CODE" "2"
CCVM_MODEL='' CCVM_EFFORT='' run_ccvm app
assert_eq "empty -> no --model"              "$(yn contains "$CMD" '--model')" "no"
assert_eq "empty -> no --effort"             "$(yn contains "$CMD" '--effort')" "no"
run_ccvm app --model sonnet
assert_eq "forwarded --model replaces ours"  "$(yn contains "$CMD" 'opusplan')" "no"
assert_eq "effort default kept"              "$(yn contains "$CMD" '--model sonnet --effort high')" "yes"
CCVM_MODEL="opus'x" run_ccvm app
assert_eq "quote in CCVM_MODEL -> exit 2"    "$CODE" "2"
run_ccvm app --effort=max
assert_eq "forwarded --effort= replaces ours" "$(yn contains "$CMD" '--effort high')" "no"
CCVM_MODEL='opus;id' run_ccvm app
assert_eq "unsafe CCVM_MODEL -> exit 2"      "$CODE" "2"
assert_eq "unsafe CCVM_MODEL never runs"     "$CMD" ""
unset CCVM_MODEL CCVM_EFFORT

# --- prompt audit: notice + system-prompt line when docs/prompt-audit.md lacks a current model ----
. "$ROOT/scripts/versions.env"
M1="${PROMPT_AUDIT_MODELS%% *}"; M2="${PROMPT_AUDIT_MODELS##* }"
rm -f "$T/home/Projects/app/docs/prompt-audit.md"
run_ccvm app
assert_eq "no audit file -> first message proposes" "$(yn has_str "$CMD" "-- '[ccvm] This project has no prompt audit")" "yes"
assert_eq "first message names the audit command"  "$(yn has_str "$CMD" "/claude-api prompt-audit")" "yes"
assert_eq "no audit file -> names the models"        "$(yn has_str "$CMD" "$M1")" "yes"
assert_eq "no audit file -> notice on the Mac"       "$(yn has_str "$OUT" "prompt audit:")" "yes"
assert_eq "no terminal -> no key prompt (no block)" "$(yn has_str "$OUT" "Press any key")" "no"
assert_eq "message is last, single-quoted, no quote" "$(yn grep -qE " -- '[^']*'\$" <<<"$CMD")" "yes"
mkdir -p "$T/home/Projects/app/docs"
printf '| 2026-12-24 | %s | CLAUDE.md | clean |\n' "$M1" > "$T/home/Projects/app/docs/prompt-audit.md"
run_ccvm app
assert_eq "one model missing -> still proposed"      "$(yn has_str "$CMD" "[ccvm]")" "yes"
assert_eq "one model missing -> names only that one" "$(yn has_str "$OUT" "no run for $M2")" "yes"
printf '| 2026-12-24 | %s %s | CLAUDE.md | clean |\n' "$M1" "$M2" > "$T/home/Projects/app/docs/prompt-audit.md"
run_ccvm app
assert_eq "all models audited -> nothing added"      "$(yn has_str "$CMD" "[ccvm]")" "no"
assert_eq "all models audited -> no notice"          "$(yn has_str "$OUT" "prompt audit:")" "no"
rm -f "$T/home/Projects/app/docs/prompt-audit.md"
run_ccvm app --resume
assert_eq "--resume -> no first message"           "$(yn has_str "$CMD" "[ccvm]")" "no"
run_ccvm app -c
assert_eq "-c -> no first message"                 "$(yn has_str "$CMD" "[ccvm]")" "no"
CCVM_PROMPT_AUDIT=0 run_ccvm app
assert_eq "CCVM_PROMPT_AUDIT=0 -> no check"          "$(yn has_str "$CMD" "[ccvm]")" "no"

suite_summary "ccvm"
