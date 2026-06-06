#!/bin/sh
# Smoke test for the eclipse status line.
#
# Runs statusline-command.sh under whatever /bin/sh invokes THIS file (busybox
# ash, dash, …) and asserts it executes cleanly — exit 0, empty stderr, non-empty
# output — across normal and hostile inputs. CI (.github/workflows/ci.yml) runs it
# under busybox (Alpine) and dash+gawk (Debian) to guard POSIX-shell portability.
#
# Run locally with:  sh test/smoke.sh

here=$(CDPATH= cd "$(dirname "$0")/.." && pwd)
SL="$here/statusline-command.sh"
TMP=$(mktemp -d)
HOME="$TMP/home"; XDG_CACHE_HOME="$TMP/cache"; export HOME XDG_CACHE_HOME
mkdir -p "$HOME"
fail=0
M='"model":{"display_name":"Opus 4.8 (1M context)","id":"x"}'

# check LABEL JSON [COLUMNS]
check() {
  printf '%s' "$2" | COLUMNS="${3:-160}" sh "$SL" >"$TMP/out" 2>"$TMP/err"
  rc=$?; ok=1
  [ "$rc" = 0 ]     || { echo "FAIL $1: exit $rc"; ok=0; }
  [ -s "$TMP/err" ] && { echo "FAIL $1: stderr -> $(cat "$TMP/err")"; ok=0; }
  [ -s "$TMP/out" ] || { echo "FAIL $1: empty output"; ok=0; }
  if [ "$ok" = 1 ]; then echo "ok   $1"; else fail=1; fi
}

# a small real repo so line 2 (git) renders, with a long subject for truncation
R="$TMP/repo"; mkdir -p "$R"
git -c init.defaultBranch=main init -q "$R"
git -C "$R" config user.email ci@example.com
git -C "$R" config user.name ci
echo x > "$R/f"; git -C "$R" add f
git -C "$R" commit -qm "initial commit with a deliberately long subject line for truncation"

check repo      "{\"session_id\":\"s1\",\"cwd\":\"$R\",$M,\"effort\":{\"level\":\"xhigh\"},\"context_window\":{\"remaining_percentage\":63,\"context_window_size\":1000000},\"rate_limits\":{\"five_hour\":{\"used_percentage\":11,\"resets_at\":9999999999}}}"
check repo-hit  "{\"session_id\":\"s1\",\"cwd\":\"$R\",$M}"
check nonrepo   "{\"session_id\":\"s2\",\"cwd\":\"/tmp\",$M}"
check minimal   "{\"session_id\":\"s3\",\"cwd\":\"/tmp\",$M}"
check float     "{\"session_id\":\"s4\",\"cwd\":\"/tmp\",$M,\"context_window\":{\"remaining_percentage\":63.4,\"context_window_size\":1000000.9}}"
check garbage   "not valid json {{{"
check traversal "{\"session_id\":\"../../pwn\",\"cwd\":\"/tmp\",$M}"
check narrow    "{\"session_id\":\"s5\",\"cwd\":\"$R\",$M}" 24

# crack: the lid-closed no-sleep segment, driven through its CRACK_DEADLINE test
# seam. ∞ when armed forever, cigarette + countdown when timed, hidden when the
# deadline is stale or garbage. (Glyphs: cigarette U+ED8C, infinity U+221E.)
CRACK_DEADLINE="$TMP/crack.deadline"; export CRACK_DEADLINE
CIG=$(printf '\356\266\214'); CINF=$(printf '\342\210\236')
J="{\"session_id\":\"s6\",\"cwd\":\"/tmp\",$M}"
printf 'inf\n' > "$CRACK_DEADLINE"
check crack-inf "$J"
grep -q "$CINF" "$TMP/out" || { echo "FAIL crack-inf: infinity glyph missing"; fail=1; }
printf '%s\n' "$(( $(date +%s) + 114*60 ))" > "$CRACK_DEADLINE"
check crack-timed "$J"
grep -q "$CIG" "$TMP/out" || { echo "FAIL crack-timed: cigarette glyph missing"; fail=1; }
# a very long arm must render in days ("3d 4h"); the +30s pads out clock drift
printf '%s\n' "$(( $(date +%s) + 3*86400 + 4*3600 + 30 ))" > "$CRACK_DEADLINE"
check crack-days "$J"
grep -q "3d 4h" "$TMP/out" || { echo "FAIL crack-days: expected a 3d 4h countdown"; fail=1; }
printf '1\n' > "$CRACK_DEADLINE"
check crack-stale "$J"
grep -q "$CIG" "$TMP/out" && { echo "FAIL crack-stale: segment should hide past the deadline"; fail=1; }
printf 'bogus junk\n' > "$CRACK_DEADLINE"
check crack-junk "$J"
grep -q "$CIG" "$TMP/out" && { echo "FAIL crack-junk: segment should hide on garbage"; fail=1; }
rm -f "$CRACK_DEADLINE"; unset CRACK_DEADLINE

# security: every cache filename must be sanitized and stay inside the private dir
cdir="$XDG_CACHE_HOME/claude-statusline"
if [ -d "$cdir" ]; then
  for f in "$cdir"/*; do
    [ -e "$f" ] || continue
    case "${f##*/}" in *[!A-Za-z0-9_.-]*) echo "FAIL: unsafe cache filename: ${f##*/}"; fail=1 ;; esac
  done
else
  echo "FAIL: cache dir was not created"; fail=1
fi
[ -e "$XDG_CACHE_HOME/pwn.cache" ] && { echo "FAIL: traversal escaped the private cache dir"; fail=1; }

rm -rf "$TMP"
if [ "$fail" = 0 ]; then echo "ALL SMOKE CHECKS PASSED"; else echo "SMOKE TEST FAILED"; exit 1; fi
