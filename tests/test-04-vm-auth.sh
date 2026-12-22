#!/usr/bin/env bash
# Tests for 04-vm-auth.sh: token clean-up (bracketed paste, wrapped lines, whole copied line),
# validation (junk is never saved), atomic 600 write, symlink safety, and the refusal to store the
# token under ~/Projects (the VM's mount). Sourcing the script runs nothing (run-guard); `claude`
# and the tty check are stubbed, so no browser, no real token, nothing under the real HOME.
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
# shellcheck source=tests/lib-test.sh
. "$HERE/lib-test.sh"

unset CC_TOKEN_FILE CLAUDE_CODE_OAUTH_TOKEN
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export HOME="$T/home"; mkdir -p "$HOME/Projects"
export NO_COLOR=1
# shellcheck source=04-vm-auth.sh
. "$ROOT/04-vm-auth.sh"

TOK="sk-ant-oat01-AbCdEfGhIjKlMnOpQrStUvWxYz0123456789_-AbCdEfGhIjKlMnOpQrStUvWxYz0123456789-xyzAA"
ESC=$'\033'
norm() { normalize_token "$1" 2>/dev/null; }
mode() { stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1"; }
ino()  { stat -c '%i' "$1" 2>/dev/null || stat -f '%i' "$1"; }

# --- 1. clean-up -----------------------------------------------------------------------------------
assert_eq "plain token kept"                "$(norm "$TOK")" "$TOK"
assert_eq "bracketed-paste markers removed" "$(norm "${ESC}[200~${TOK}${ESC}[201~")" "$TOK"
assert_eq "wrapped lines joined"            "$(norm "${TOK:0:50}"$'\n'"   ${TOK:50}")" "$TOK"
assert_eq "whole copied line -> token"      "$(norm "Your OAuth token (valid for 1 year): $TOK")" "$TOK"
assert_eq "CR/stray control bytes removed"  "$(norm "$TOK"$'\r')" "$TOK"

# --- 2. validation: junk is refused, never saved ---------------------------------------------------
yn() { if "$@" >/dev/null 2>&1; then echo yes; else echo no; fi; }
assert_eq "empty -> refused"                "$(yn normalize_token "")" "no"
assert_eq "garbage -> refused"              "$(yn normalize_token "hello world")" "no"
assert_eq "too short -> refused"            "$(yn normalize_token "sk-ant-oat01-abc")" "no"
assert_eq "two different tokens -> refused" "$(yn normalize_token "$TOK ${TOK}B")" "no"
assert_eq "same token twice -> accepted"    "$(norm "$TOK $TOK")" "$TOK"
assert_eq "other sk-ant prefix -> accepted" "$(yn normalize_token "sk-ant-oat02-${TOK:13}")" "yes"

# --- 3. reading: a paste split over several lines is read whole ------------------------------------
GOT="$(printf '%s\n%s\n' "${TOK:0:40}" "${TOK:40}" | read_token)"
assert_eq "multi-line paste read whole"     "$(norm "$GOT")" "$TOK"
GOT="$(printf '%s' "$TOK" | read_token)"
assert_eq "paste without newline read"      "$(norm "$GOT")" "$TOK"

# --- 4. where the token may live -------------------------------------------------------------------
assert_eq "default path allowed"            "$(yn check_token_path "$HOME/.config/claude-code-dev-setup/oauth-token")" "yes"
assert_eq "under ~/Projects -> refused"     "$(yn check_token_path "$HOME/Projects/x/oauth-token")" "no"
assert_eq "lowercase projects -> refused" "$(yn check_token_path "$HOME/projects/oauth-token")" "no"
ln -s "$HOME/Projects" "$HOME/link"
assert_eq "symlinked into ~/Projects -> refused" "$(yn check_token_path "$HOME/link/sub/oauth-token")" "no"

# --- 5. saving: atomic, 600, private new dir, symlink-safe -----------------------------------------
F="$HOME/.config/ccds/oauth-token"
save_token "$TOK" "$F" >/dev/null 2>&1
assert_eq "saved content"                   "$(cat "$F")" "$TOK"
assert_eq "file mode 600"                   "$(mode "$F")" "600"
assert_eq "new dir mode 700"                "$(mode "$(dirname "$F")")" "700"
chmod 644 "$F"; BEFORE="$(ino "$F")"
save_token "${TOK}B" "$F" >/dev/null 2>&1
assert_eq "rewrite -> mode 600 again"       "$(mode "$F")" "600"
assert_eq "rewrite -> new file (rename)"    "$(yn test "$(ino "$F")" != "$BEFORE")" "yes"
echo "victim" > "$T/victim"; rm -f "$F"; ln -s "$T/victim" "$F"
save_token "$TOK" "$F" >/dev/null 2>&1
assert_eq "symlink target untouched"        "$(cat "$T/victim")" "victim"
assert_eq "symlink replaced by a file"      "$(yn test ! -L "$F")" "yes"
save_token "$TOK" "$HOME/tok" >/dev/null 2>&1
assert_eq "HOME not chmod'ed to 700"        "$(yn test "$(mode "$HOME")" != 700)" "yes"
assert_eq "no temp file left behind"        "$(find "$(dirname "$F")" -name '.oauth-token.*' | wc -l | tr -d ' ')" "0"

# --- 6. end to end (claude, tty and clipboard stubbed) ---------------------------------------------
# The clipboard is a queue file: each clip_get returns the next line, then keeps returning the last.
_POLL_TRIES=5; _POLL_SLEEP=0
clipq() { printf '%s\n' "$@" > "$T/clipq"; echo 0 > "$T/clipn"; rm -f "$T/cleared"; }
clip_get() {
  local n; n="$(cat "$T/clipn")"; n=$((n + 1)); echo "$n" > "$T/clipn"
  if [[ "$n" -gt "$(wc -l < "$T/clipq")" ]]; then n="$(wc -l < "$T/clipq")"; fi
  sed -n "${n}p" "$T/clipq"
}
clip_clear() { touch "$T/cleared"; }
clip_available() { return 0; }
is_tty() { return 0; }
claude() { echo "Your OAuth token (valid for 1 year): $TOK"; }
export CC_TOKEN_FILE="$HOME/.config/e2e/oauth-token"

# Mac flow: old token in the clipboard before the run, junk, then the new token appears.
OLD="sk-ant-oat01-OLDOLDOLDOLDOLDOLDOLDOLDOLDOLDOLDOLDOLDOLDOLDOLD"
clipq "$OLD" "$OLD" "some text" "$TOK"
OUT="$( (main </dev/null) 2>&1)"; RC=$?
assert_eq "mac -> exit 0"                   "$RC" "0"
assert_eq "mac -> new token saved"          "$(cat "$CC_TOKEN_FILE")" "$TOK"
assert_eq "mac -> old token ignored"        "$(yn grep -qF OLDOLD "$CC_TOKEN_FILE")" "no"
assert_eq "mac -> clipboard cleared"        "$(yn test -e "$T/cleared")" "yes"
assert_eq "mac -> no keyboard prompt"       "$(yn grep -q 'press Enter' <<<"$OUT")" "no"
assert_eq "mac -> token never echoed"       "$(yn grep -qF -- "${TOK:20}" <<<"$(printf '%s' "$OUT" | grep -v 'Your OAuth token')")" "no"

# Mac flow: the token never shows up -> gives up, saves nothing, leaves the clipboard alone.
rm -f "$CC_TOKEN_FILE"; clipq "$OLD"
(main </dev/null) >/dev/null 2>&1; RC=$?
assert_eq "mac timeout -> exit 1"           "$RC" "1"
assert_eq "mac timeout -> nothing saved"    "$(yn test -e "$CC_TOKEN_FILE")" "no"
assert_eq "mac timeout -> clipboard kept"   "$(yn test -e "$T/cleared")" "no"

# No clipboard (Linux host): hidden paste + Enter.
clip_available() { return 1; }
OUT="$( (printf '%s%s%s\n' "${ESC}[200~" "$TOK" "${ESC}[201~" | main) 2>&1)"; RC=$?
assert_eq "paste -> exit 0"                 "$RC" "0"
assert_eq "paste -> clean token saved"      "$(cat "$CC_TOKEN_FILE")" "$TOK"
assert_eq "paste -> says press Enter"       "$(yn grep -q 'press Enter' <<<"$OUT")" "yes"
rm -f "$CC_TOKEN_FILE"
(printf 'not a token\n' | main) >/dev/null 2>&1; RC=$?
assert_eq "paste junk -> exit 1"            "$RC" "1"
assert_eq "paste junk -> nothing saved"     "$(yn test -e "$CC_TOKEN_FILE")" "no"

# setup-token failing, or no terminal -> exit 1, nothing saved.
claude() { return 3; }
(main </dev/null) >/dev/null 2>&1; RC=$?
assert_eq "setup-token fails -> exit 1"     "$RC" "1"
is_tty() { return 1; }
(main </dev/null) >/dev/null 2>&1; RC=$?
assert_eq "no terminal -> exit 1"           "$RC" "1"
assert_eq "never saved on failures"         "$(yn test -e "$CC_TOKEN_FILE")" "no"

suite_summary "04-vm-auth"
