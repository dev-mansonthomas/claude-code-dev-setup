#!/usr/bin/env bash
# Tests for kit_log_start (scripts/lib.sh): output goes to the screen AND a timestamped log, the
# log's absolute path is printed last, the script's exit code is kept, stdin still reaches the
# script, and it is a no-op for --help, nested runs and KIT_LOG=off. Logs go to a throwaway dir.
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
# shellcheck source=tests/lib-test.sh
. "$HERE/lib-test.sh"
yn() { if "$@"; then echo yes; else echo no; fi; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
cat > "$T/demo.sh" <<SH
#!/usr/bin/env bash
set -euo pipefail
source "$ROOT/scripts/lib.sh"
kit_log_start demo "\$@"
echo "out line"; echo "err line" >&2
IFS= read -r x || x=none; echo "stdin: \$x"
[ "\${1:-}" = fail ] && exit 3
echo "done"
SH
chmod +x "$T/demo.sh"
run() { OUT="$(env -u KIT_LOG KIT_LOG_DIR="$T/logs" "$T/demo.sh" "$@" <<<"hello" 2>&1)"; CODE=$?; }

run
LOG=""; for f in "$T"/logs/demo-*.log; do [ -f "$f" ] && LOG="$f"; done
assert_eq "log file created"                 "$(yn test -f "$LOG")" "yes"
assert_eq "name: demo-YYYYMMDD-HHMMSS.log"   "$(yn grep -qE '/demo-[0-9]{8}-[0-9]{6}\.log$' <<<"$LOG")" "yes"
assert_eq "stdout shown"                     "$(yn grep -q '^out line$' <<<"$OUT")" "yes"
assert_eq "stderr shown"                     "$(yn grep -q '^err line$' <<<"$OUT")" "yes"
assert_eq "stdin reaches the script"         "$(yn grep -q '^stdin: hello$' <<<"$OUT")" "yes"
assert_eq "last line = absolute log path"    "$(tail -1 <<<"$OUT")" "log: $LOG"
assert_eq "path is absolute"                 "$(yn grep -q '^log: /' <<<"$(tail -1 <<<"$OUT")")" "yes"
assert_eq "log holds stdout and stderr"      "$(yn grep -q 'err line' "$LOG")" "yes"
assert_eq "log ends with its own path"       "$(tail -1 "$LOG")" "log: $LOG"
assert_eq "exit 0 kept"                      "$CODE" "0"
rm -rf "$T/logs"

run fail
assert_eq "failing script -> exit 3 kept"    "$CODE" "3"
assert_eq "failing script -> path printed"   "$(yn grep -q '^log: /' <<<"$(tail -1 <<<"$OUT")")" "yes"
rm -rf "$T/logs"

run --help
assert_eq "--help -> no log"                 "$(yn test -d "$T/logs")" "no"
OUT="$(KIT_LOG=/some/parent.log KIT_LOG_DIR="$T/logs" "$T/demo.sh" <<<"x" 2>&1)"
assert_eq "nested run -> no new log"         "$(yn test -d "$T/logs")" "no"
assert_eq "nested run -> no path line"       "$(yn grep -q '^log:' <<<"$OUT")" "no"
OUT="$(KIT_LOG=off KIT_LOG_DIR="$T/logs" "$T/demo.sh" <<<"x" 2>&1)"
assert_eq "KIT_LOG=off -> no log"            "$(yn test -d "$T/logs")" "no"

suite_summary "lib-log"
