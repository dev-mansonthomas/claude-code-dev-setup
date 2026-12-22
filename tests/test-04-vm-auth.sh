#!/usr/bin/env bash
# Tests for 04-vm-auth.sh: the token file is prepared private (600 file, 700 new dir, symlink
# refused, existing content kept), never under ~/Projects (the VM's mount), and the script never
# reads the token from the keyboard. Sourcing the script runs nothing (run-guard); `claude` and the
# tty check are stubbed, so no browser, no real token, nothing under the real HOME.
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

yn()   { if "$@" >/dev/null 2>&1; then echo yes; else echo no; fi; }
mode() { stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1"; }

# --- 1. where the token may live -------------------------------------------------------------------
assert_eq "default path allowed"            "$(yn check_token_path "$HOME/.config/claude-code-dev-setup/oauth-token")" "yes"
assert_eq "under ~/Projects -> refused"     "$(yn check_token_path "$HOME/Projects/x/oauth-token")" "no"
assert_eq "lowercase projects -> refused"   "$(yn check_token_path "$HOME/projects/oauth-token")" "no"
ln -s "$HOME/Projects" "$HOME/link"
assert_eq "symlinked into ~/Projects -> refused" "$(yn check_token_path "$HOME/link/sub/oauth-token")" "no"

# --- 2. preparing the file -------------------------------------------------------------------------
F="$HOME/.config/ccds/oauth-token"
prepare_token_file "$F"
assert_eq "file created empty"              "$(yn test -f "$F" -a ! -s "$F")" "yes"
assert_eq "file mode 600"                   "$(mode "$F")" "600"
assert_eq "new dir mode 700"                "$(mode "$(dirname "$F")")" "700"
echo "sk-ant-oat01-existing" > "$F"; chmod 644 "$F"
prepare_token_file "$F"
assert_eq "existing content kept"           "$(cat "$F")" "sk-ant-oat01-existing"
assert_eq "existing mode tightened to 600"  "$(mode "$F")" "600"
echo "victim" > "$T/victim"; chmod 644 "$T/victim"; ln -s "$T/victim" "$HOME/.config/ccds/link"
assert_eq "symlink -> refused"              "$(yn prepare_token_file "$HOME/.config/ccds/link")" "no"
assert_eq "symlink target untouched"        "$(mode "$T/victim")" "644"
mkdir "$HOME/.config/ccds/adir"
assert_eq "directory -> refused"            "$(yn prepare_token_file "$HOME/.config/ccds/adir")" "no"
HMODE="$(mode "$HOME")"; prepare_token_file "$HOME/tok"
assert_eq "existing parent dir not chmod'ed" "$(mode "$HOME")" "$HMODE"

# --- 3. end to end (claude + tty stubbed) ----------------------------------------------------------
is_tty() { return 0; }
claude() { echo "Your OAuth token (valid for 1 year): sk-ant-oat01-FAKE"; }
export CC_TOKEN_FILE="$HOME/.config/e2e/oauth-token"
# stdin is a FIFO nobody writes to: any read from the keyboard would block -> caught as a hang.
mkfifo "$T/never"
( exec 3<>"$T/never"; main <&3 > "$T/out" 2>&1 ) & PID=$!
for _ in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$PID" 2>/dev/null || break; sleep 0.3; done
if kill -0 "$PID" 2>/dev/null; then kill "$PID"; RC=hang; else wait "$PID"; RC=$?; fi
OUT="$(cat "$T/out")"
assert_eq "e2e -> exit 0, never waits for input" "$RC" "0"
assert_eq "e2e -> file prepared 600"        "$(mode "$CC_TOKEN_FILE")" "600"
assert_eq "e2e -> file left empty"          "$(yn test ! -s "$CC_TOKEN_FILE")" "yes"
assert_eq "e2e -> shows the file path"      "$(yn grep -qF "vi $CC_TOKEN_FILE" <<<"$OUT")" "yes"
assert_eq "e2e -> no paste prompt"          "$(yn grep -qi 'paste' <<<"$OUT")" "no"

export CC_TOKEN_FILE="$HOME/Projects/oauth-token"
(main </dev/null) >/dev/null 2>&1; RC=$?
assert_eq "e2e under ~/Projects -> exit 1"  "$RC" "1"
assert_eq "e2e under ~/Projects -> no file" "$(yn test -e "$CC_TOKEN_FILE")" "no"
export CC_TOKEN_FILE="$HOME/.config/e2e/oauth-token"
claude() { return 3; }
(main </dev/null) >/dev/null 2>&1; RC=$?
assert_eq "setup-token fails -> exit 1"     "$RC" "1"
is_tty() { return 1; }
(main </dev/null) >/dev/null 2>&1; RC=$?
assert_eq "no terminal -> exit 1"           "$RC" "1"

suite_summary "04-vm-auth"
