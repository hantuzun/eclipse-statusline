#!/bin/sh
# =============================================================================
# Claude Code statusLine — a muted, mostly-monochrome, two-line status bar.
# =============================================================================
# SPDX-License-Identifier: MIT
# Version: 1.0.0  ·  see the accompanying README.md and LICENSE.
#
# REQUIREMENTS
#   * POSIX sh (bash / dash / zsh-as-sh all work) ... the interpreter
#   * jq .......................................... REQUIRED (parses the JSON)
#   * git ......................................... optional (enables line 2)
#   * a Nerd Font v3  (https://www.nerdfonts.com) . REQUIRED to see the icons —
#       without one, every glyph renders as a missing-character box ("tofu").
#
# Claude Code runs this script on every status refresh: it pipes a JSON blob on
# STDIN and prints the rendered status to STDOUT. Configured in settings.json:
#
#     "statusLine": { "type": "command",
#                     "command": "sh ~/.claude/statusline-command.sh",
#                     "refreshInterval": 1 }
#
# refreshInterval:1 (1s, the minimum) is what lets the clock colon blink.
#
# -----------------------------------------------------------------------------
# LAYOUT
# -----------------------------------------------------------------------------
# Line 1 — machine / session / budgets. Left-aligned; Claude Code paints its own
#          token counter on the RIGHT edge of this row, which we cannot control.
#
#   <host> host | <repo> repo[/subpath] [| <usd> credits] | <cpu> model |
#       <effort> effort | <mem> size <bar> | <moon> 5h-left <bar> |
#       <moon> 7d-left <bar> | <clock> HH:MM [| <cig> crack-left]
#
#   host    apple (local mac) or server (ssh / non-mac).
#   repo    oct-repo in the main tree, oct-repo-clone in a worktree (the icon
#           itself is the worktree marker — no separate glyph). Outside any repo
#           it falls back to a folder glyph + the ~-collapsed path.
#   credits only when OPENROUTER_API_KEY is set — in the environment, or in a
#           .env at/above the session cwd (read, never sourced): a dollar glyph
#           + the OpenRouter balance left, refreshed by a detached background
#           curl at most every 5s (a render never waits on the network).
#           The value `keychain` is a non-secret sentinel: the real key is
#           read from the macOS keychain inside that background fetch.
#   model   display name with the trailing " (… context)" stripped.
#   effort  a glyph for high/xhigh/max/ultracode; low & medium are text-only.
#   mem     a memory glyph + context-window cap (e.g. 1M) + a usage bar.
#   moon    waxes new->full as a rate window's time runs out (full = reset near).
#           Each phase is one fifth (20%) of the window's length.
#   bar     5 cells on a dark track, filled to 1/8-cell precision; shows the %
#           REMAINING, and prints the number in the empty space only when <=20%
#           (so a nearly-empty bar still reads). Width scales with context size.
#   A window already PAST its reset shows an amber warning + full amber bar — the
#           snapshot is stale; send a message to refresh it.
#   clock   a clock face for the NEAREST hour + HH:MM, colon blinking by second.
#   crack   only while `crack` (the lid-closed no-sleep tool) is armed: an amber
#           cigarette + the time until auto-revert (minutes up to "Dd Hh" for a
#           very long arm), or an infinity sign when armed forever ("inf" in
#           the deadline file — no revert timer at all).
#           Driven by crack's world-readable deadline file; hidden when absent.
#
# Line 2 — git. Only when in a repo with at least one commit.
#
#   <branch> branch [<warn> STATE] | <commit> subject | <history> age ago |
#       <pencil> changed UPn DOWNn | <pr> #n
#
#   branch   git-logo on main/master, branch glyph otherwise.
#   STATE    amber REBASE/MERGE/CHERRY-PICK/REVERT/BISECT/DETACHED while the tree
#            is mid-operation — a "what state is this tree in?" safety cue.
#   subject  latest commit subject, ellipsis-truncated ONLY if the whole line
#            would otherwise exceed $COLUMNS.
#   changed  working-tree change count, then ahead/behind upstream arrows.
#   pr       PR number, with a check/cross when approved/changes-requested.
#
# -----------------------------------------------------------------------------
# DATA SOURCES (fields read from the STDIN JSON)
# -----------------------------------------------------------------------------
#   .session_id ............................ cache key
#   .cwd / .workspace.current_dir .......... working directory
#   .model.display_name .................... model label
#   .effort.level .......................... effort level
#   .context_window.remaining_percentage ... context bar fill
#   .context_window.context_window_size .... context cap + bar width
#   .rate_limits.{five_hour,seven_day}.{used_percentage,resets_at}
#   .pr.{number,review_state} .............. PR badge
# git (via `git -C "$cwd"`): branch, worktree layout, in-progress operation,
#   change count, last-commit subject + time, ahead/behind upstream.
# crack: /var/run/crack.deadline — the auto-revert epoch ("inf" = forever),
#   written world-readable by the `crack` tool while armed; absent when off.
# openrouter (only when OPENROUTER_API_KEY is set — in the environment or in a
#   .env at/above the cwd): GET /api/v1/credits — the balance left, cached as
#   integer cents and refreshed at most every 5s.
#
# -----------------------------------------------------------------------------
# PERFORMANCE & DETERMINISM
# -----------------------------------------------------------------------------
# The costly work (one jq parse of the input, a handful of git calls, and a small
# jq pass to @sh-quote the git fields into the cache) is cached per session — in a
# PER-USER PRIVATE directory ($XDG_CACHE_HOME or ~/.cache/claude-statusline, mode
# 0700), never world-writable /tmp, since the cache is shell-sourced — for ~10s.
# The cheap, time-varying parts (clock, bars, countdowns) recompute every render,
# so a 1s refresh is a little shell arithmetic, not a jq+git storm.
#
# -----------------------------------------------------------------------------
# GLYPHS (Nerd Font v3)
# -----------------------------------------------------------------------------
# Every glyph is emitted as printf OCTAL escapes, never a literal multibyte char:
# some editors/tools drop raw multibyte bytes on save, but octal escapes survive.
# Each is annotated with its U+codepoint and name. Hard-won coverage lesson: the
# FontAwesome range (~U+E000–F2FF) plus the Octicon block (~U+F400–F532, e.g. the
# F4xx repo/cpu glyphs here) render reliably in this font; the
# Material-Design range (U+F0000+, nf-md-*) is spotty and can fall back to the
# WRONG glyph — so only the moon/clock MD glyphs are used there, deliberately;
# everything else stays in FA/Octicon. To swap a glyph: get its codepoint, encode
# it to octal UTF-8 (e.g. python3 -c "import sys;sys.stdout.write(''.join('\\\\%03o'%b
# for b in chr(0xNNNN).encode()))"), and keep the comment in sync.
# =============================================================================

input=$(cat)
now=$(date +%s)

# jq is a hard dependency (it parses the JSON). If it's missing, emit one clear
# line instead of a broken bar, and exit 0 so the harness doesn't flag an error.
command -v jq >/dev/null 2>&1 || { printf 'statusline: jq not found in PATH (required)\n'; exit 0; }

# --- palette (ANSI 256-colour) -------------------------------------------
ESC=$(printf '\033')
RESET="${ESC}[0m"
GREY="${ESC}[38;5;245m"      # muted text (most of the bar)
FAINT="${ESC}[38;5;237m"     # faded separators
WARN="${ESC}[38;5;214m"      # amber — the one intentional splash of colour (warnings)
SEP=" ${FAINT}|${RESET} "    # segment separator, used on both lines

# --- glyphs (printf-octal UTF-8; see GLYPHS note above) ------------------
I_DIR=$(printf '\357\201\273')    # U+F07B  folder         (dir — non-repo fallback)
I_REPO=$(printf '\357\220\201')   # U+F401  oct-repo        (repository, main tree)
I_WT=$(printf '\357\220\277')     # U+F43F  oct-repo-clone  (repository, worktree)
I_MODEL=$(printf '\357\222\274')  # U+F4BC  oct-cpu         (model — CPU die)
I_AGE=$(printf '\357\207\232')    # U+F1DA  history         (commit age)
I_COMMIT=$(printf '\357\220\227') # U+F417  git-commit      (commit subject)
I_CHANGED=$(printf '\357\201\200') # U+F040 pencil          (changed-file count)
I_PR=$(printf '\357\220\207')     # U+F407  pull-request    (PR badge)
I_GIT=$(printf '\356\202\240')    # U+E0A0  branch          (feature branches)
I_MAIN=$(printf '\356\234\202')   # U+E702  git-logo        (main / master)
I_WARN=$(printf '\357\201\261')   # U+F071  warning-triangle (stale window / abnormal git state)
I_AC_ON=$(printf '\357\210\205')  # U+F205  fa-toggle-on    (auto-compact enabled)
I_AC_OFF=$(printf '\357\210\204') # U+F204  fa-toggle-off   (auto-compact disabled)
I_CRACK=$(printf '\356\266\214')  # U+ED8C  fa-smoking      (crack: lid-close sleep disabled)
I_USD=$(printf '\357\205\225')    # U+F155  fa-dollar       (openrouter credits left)
FILL=$(printf '\342\226\210')     # U+2588  full block      (bar fill)
UP=$(printf '\342\206\221')       # U+2191  up arrow        (ahead of upstream)
DOWN=$(printf '\342\206\223')     # U+2193  down arrow      (behind upstream)
ELL=$(printf '\342\200\246')      # U+2026  ellipsis        (truncated subject)
INF=$(printf '\342\210\236')      # U+221E  infinity        (crack armed forever)
OK=$(printf '\342\234\223')       # U+2713  check           (PR approved)
BAD=$(printf '\342\234\227')      # U+2717  cross           (PR changes-requested)

# effort_icon LEVEL -> a glyph for high/xhigh/max/ultracode, nothing otherwise.
# (low / medium / auto render as plain text — no glyph.)
effort_icon() { case "$1" in
  high)       printf '\357\201\255' ;;   # U+F06D  fire
  xhigh)      printf '\357\204\265' ;;   # U+F135  rocket
  max)        printf '\357\206\205' ;;   # U+F185  sun
  ultracode)  printf '\357\203\250' ;;   # U+F0E8  sitemap (orchestration)
  *)          ;;
esac; }

# moon REMAINING WINDOW -> a moon-phase glyph (md, U+F0F6x). The window is split
# into five equal bands by fraction of time left; the moon waxes new->full as the
# reset approaches (full = last 20%, reset imminent). Integer math, strict ">".
moon() {
  if   [ "$(( $1 * 5 ))" -gt "$(( $2 * 4 ))" ]; then printf '\363\260\275\244'   # F0F64 new            (>4/5 left)
  elif [ "$(( $1 * 5 ))" -gt "$(( $2 * 3 ))" ]; then printf '\363\260\275\247'   # F0F67 waxing-crescent (>3/5)
  elif [ "$(( $1 * 5 ))" -gt "$(( $2 * 2 ))" ]; then printf '\363\260\275\241'   # F0F61 first-quarter   (>2/5)
  elif [ "$(( $1 * 5 ))" -gt "$2" ];            then printf '\363\260\275\250'   # F0F68 waxing-gibbous  (>1/5)
  else printf '\363\260\275\242'; fi                                            # F0F62 full            (<=1/5)
}

# --- host + clock (recomputed every render) ------------------------------
host=$(hostname -s 2>/dev/null || hostname 2>/dev/null)
hms=$(date +%H:%M:%S); hm=${hms%:*}                            # HH:MM
case "${hms##*:}" in *[02468]) sep=':' ;; *) sep=' ' ;; esac   # blink the colon by second parity (needs refreshInterval:1)
clock="${hm%:*}${sep}${hm#*:}"
ch=$(date +%I); ch=${ch#0}; mn=$(date +%M); mn=${mn#0}; mn=${mn:-0}  # hour 1..12, minutes
[ "$mn" -ge 30 ] && { ch=$((ch + 1)); [ "$ch" -gt 12 ] && ch=1; }    # round to the NEAREST hour (7:40 -> 8 o'clock)
clockicon=$(printf '\363\261\221\'"$(printf '%o' $((138 + ch)))")    # md clock-time-{hour}-outline (U+F144B + hour-1)
if [ -n "$SSH_CONNECTION" ] || [ -n "$SSH_TTY" ] || [ "$(uname -s)" != "Darwin" ]; then
  hosticon=$(printf '\357\210\263')   # U+F233 server (remote / non-mac)
else
  hosticon=$(printf '\357\205\271')   # U+F179 apple  (local mac)
fi

# --- duration / size / bar helpers ---------------------------------------
# fmt_hm SECS  -> "Hh Mm" / "Hh" / "Mm"               (the 5-hour countdown)
fmt_hm()  { s=$1; [ "$s" -lt 0 ] && s=0; h=$((s / 3600)); m=$(((s % 3600) / 60))
  if [ "$h" -gt 0 ]; then [ "$m" -gt 0 ] && printf '%dh %dm' "$h" "$m" || printf '%dh' "$h"; else printf '%dm' "$m"; fi; }
# fmt_dh SECS  -> "Dd Hh" / "Dd" / "Hh" / "Hh Mm" / "Mm"   (the 7-day countdown
#   and the crack segment; below 5h it adds minutes, matching fmt_hm's
#   resolution as a window winds down)
fmt_dh()  { s=$1; [ "$s" -lt 0 ] && s=0; d=$((s / 86400)); h=$(((s % 86400) / 3600)); m=$(((s % 3600) / 60))
  if   [ "$d" -gt 0 ];     then [ "$h" -gt 0 ] && printf '%dd %dh' "$d" "$h" || printf '%dd' "$d"
  elif [ "$s" -ge 18000 ]; then printf '%dh' "$h"
  elif [ "$h" -gt 0 ];     then [ "$m" -gt 0 ] && printf '%dh %dm' "$h" "$m" || printf '%dh' "$h"
  else printf '%dm' "$m"; fi; }
# fmt_age SECS -> commit age: "Mm" (<1h) / "Hh Mm" (<1d) / "Dd Hh"
fmt_age() { s=$1; [ "$s" -lt 0 ] && s=0
  if   [ "$s" -lt 3600 ];  then printf '%dm' "$((s / 60))"
  elif [ "$s" -lt 86400 ]; then h=$((s / 3600)); m=$(((s % 3600) / 60)); [ "$m" -gt 0 ] && printf '%dh %dm' "$h" "$m" || printf '%dh' "$h"
  else d=$((s / 86400)); h=$(((s % 86400) / 3600)); [ "$h" -gt 0 ] && printf '%dd %dh' "$d" "$h" || printf '%dd' "$d"; fi; }
# fmt_size TOKENS -> the context cap rounded to 0.1M, e.g. 1000000 -> "1M", 200000 -> "0.2M"
fmt_size() { t=$(( ($1 + 50000) / 100000 )); w=$((t / 10)); f=$((t % 10))
  [ "$f" -eq 0 ] && printf '%dM' "$w" || printf '%d.%dM' "$w" "$f"; }

# eighth N -> a partial left-block glyph filling N/8 of a cell (U+2589..U+258F)
eighth() { case "$1" in
  1) printf '\342\226\217';; 2) printf '\342\226\216';; 3) printf '\342\226\215';;
  4) printf '\342\226\214';; 5) printf '\342\226\213';; 6) printf '\342\226\212';;
  7) printf '\342\226\211';; esac; }

# bar PCT [WIDTH_TENTHS] [FG] -> a fixed 5-cell bar on a dark (238) track, filled
# to 1/8-cell precision to PCT%. WIDTH_TENTHS (default 5) is the effective filled
# width in cells, so sub-5 values render a narrower live bar inside the 5 cells
# (used to scale the context bar by window size). When PCT<=20 and there's room,
# the percentage is printed right-aligned in the empty space; otherwise the empty
# cells are blank. FG (default 250) is the fill colour.
bar() {
  p=$1; Wt=${2:-5}; W=5; fg=${3:-250}
  [ "$p" -lt 0 ] && p=0; [ "$p" -gt 100 ] && p=100
  t=$(( (p * Wt * 8 + 50) / 100 )); [ "$t" -gt $((Wt * 8)) ] && t=$((Wt * 8))   # eighths to fill (rounded)
  full=$(( t / 8 )); rem=$(( t % 8 ))
  b=""; i=0; while [ "$i" -lt "$full" ]; do b="${b}${FILL}"; i=$((i + 1)); done  # whole cells
  used=$full
  [ "$rem" -gt 0 ] && { b="${b}$(eighth "$rem")"; used=$((full + 1)); }          # the partial cell
  empty=$(( W - used ))
  nlen=$(( ${#p} + 1 ))                                                          # digits + '%'
  if [ "$p" -le 20 ] && [ "$((empty - 1))" -ge "$nlen" ]; then
    b="${b}$(printf "%$((empty - 1))s " "${p}%")"                               # label tucked in the gap
  else
    i=0; while [ "$i" -lt "$empty" ]; do b="${b} "; i=$((i + 1)); done
  fi
  printf '%s%s%s%s' "${ESC}[48;5;238m" "${ESC}[38;5;${fg}m" "$b" "$RESET"
}

# window PCT_LEFT RESET_EPOCH WINDOW_SECS FORMATTER -> one line-1 rate-window
# segment (the 5h and 7d windows share this). Prints nothing if data is absent;
# an amber warning + full amber bar if the window is already past its reset (the
# snapshot has gone stale); otherwise: moon + countdown + a bar of the % left.
# FORMATTER is invoked as a command ($4) — pass only a trusted name (fmt_hm/fmt_dh).
window() {
  { [ -z "$1" ] || [ -z "$2" ]; } && return
  if [ "$2" -le "$now" ]; then
    printf '%s' "${SEP}${WARN}${I_WARN}  ${RESET}$(bar 100 5 214)"
  else
    printf '%s' "${SEP}${GREY}$(moon $(($2 - now)) "$3") $($4 $(($2 - now))) ${RESET}$(bar "$1")"
  fi
}

# =============================================================================
# DATA GATHER — the input jq parse + the git calls (+ a jq pass that @sh-quotes
# the git fields into the cache), all cached per session for ~10s.
# The cache file is a snippet of `var='value'` assignments (jq @sh-quoted, so
# it's safe to `.`-source). On a hit we just source it; on a miss we recompute
# and atomically rewrite it.
# =============================================================================
sid=$(printf '%s' "$input" | sed -n 's/.*"session_id" *: *"\([^"]*\)".*/\1/p')
sid=$(printf '%s' "$sid" | tr -cd 'A-Za-z0-9_-')   # SECURITY: sid becomes part of the cache path
                                                   # AND the cache is sourced — a crafted session_id
                                                   # with `../` must NOT escape the private dir.
# The cache file is `.`-sourced, so it MUST live in a per-user private directory —
# never world-writable /tmp, where another user could pre-create a hostile file
# for us to source. If the private dir can't be created we just skip caching
# (the dir won't exist -> every render recomputes; correct, only slower).
cache_dir="${XDG_CACHE_HOME:-$HOME/.cache}/claude-statusline"
( umask 077; mkdir -p "$cache_dir" ) 2>/dev/null
[ -d "$cache_dir" ] && CACHE="$cache_dir/${sid:-x}.cache" || CACHE=""   # no private dir -> caching off
cage=99999
if [ -f "$CACHE" ]; then
  # GNU/busybox `stat -c %Y` first, THEN BSD `stat -f %m`: on Linux `stat -f`
  # SUCCEEDS but prints a non-numeric mount point, so trying it first would feed a
  # string into $(( )) and crash. The numeric guard backstops both implementations.
  mtime=$(stat -c %Y "$CACHE" 2>/dev/null || stat -f %m "$CACHE" 2>/dev/null || echo 0)
  case "$mtime" in ''|*[!0-9]*) mtime=0 ;; esac
  cage=$(( now - mtime ))
fi
if [ "$cage" -lt 10 ]; then
  . "$CACHE"
else
  # --- one jq pass extracts every JSON field as a shell assignment ---------
  # `numbers` keeps only numeric values, so a float / bool / stringified number can
  # never reach shell arithmetic (a float would crash $(( )) and blank the bar);
  # 2>/dev/null silences jq's diagnostics when STDIN isn't valid JSON (degrade).
  jqa=$(printf '%s' "$input" | jq -r '
    @sh "cwd=\(.cwd // .workspace.current_dir // "")",
    @sh "model=\((.model.display_name // "") | sub(" *\\([^)]*\\)$";""))",
    @sh "effort=\(.effort.level // "")",
    @sh "remaining=\((.context_window.remaining_percentage | numbers) // "")",
    @sh "ctxsize=\((.context_window.context_window_size | numbers | floor) // "")",
    @sh "fh_left=\((.rate_limits.five_hour.used_percentage | numbers | 100 - round) // "")",
    @sh "fh_reset=\((.rate_limits.five_hour.resets_at | numbers | floor) // "")",
    @sh "sd_left=\((.rate_limits.seven_day.used_percentage | numbers | 100 - round) // "")",
    @sh "sd_reset=\((.rate_limits.seven_day.resets_at | numbers | floor) // "")",
    @sh "pr_num=\(.pr.number // "")",
    @sh "pr_state=\(.pr.review_state // "")"' 2>/dev/null)
  eval "$jqa"
  case "$ctxsize"   in *[!0-9]*)     ctxsize=""   ;; esac   # belt-and-suspenders: never feed a
  case "$remaining" in ''|*[!0-9.]*) remaining="" ;; esac   # non-numeric into $(( )) or printf

  # --- git: branch (+ detached?), worktree layout, in-progress op, status --
  # Skipped cleanly if git is absent or cwd isn't a repo (line 2 then hides).
  branch=""; detached=0
  changed=0; ahead=0; behind=0; commit_subj=""; commit_ts=""; bicon=$I_GIT
  reponame=""; rel=""; wt=0; gitstate=""
  ac=1   # auto-compact: default ON (overridden below from the settings layers)
  if command -v git >/dev/null 2>&1; then
    branch=$(git -C "$cwd" --no-optional-locks symbolic-ref --short HEAD 2>/dev/null)
    [ -z "$branch" ] && { branch=$(git -C "$cwd" --no-optional-locks rev-parse --short HEAD 2>/dev/null); [ -n "$branch" ] && detached=1; }
  fi
  if [ -n "$branch" ]; then
    case "$branch" in main|master) bicon=$I_MAIN ;; esac
    # repo identity: name comes from the MAIN worktree (first `worktree list`
    # entry), so a linked worktree still shows the parent repo's name; `rel` is
    # the path within the current worktree; `wt` flags a linked worktree.
    top=$(git -C "$cwd" --no-optional-locks rev-parse --show-toplevel 2>/dev/null)
    mainroot=$(git -C "$cwd" --no-optional-locks worktree list --porcelain 2>/dev/null | sed -n 's/^worktree //p' | head -1)
    [ -z "$mainroot" ] && mainroot="$top"
    reponame=$(basename "$mainroot" 2>/dev/null)
    rel=$(git -C "$cwd" --no-optional-locks rev-parse --show-prefix 2>/dev/null); rel=${rel%/}  # symlink-safe in-repo subpath
    [ -n "$top" ] && [ "$top" != "$mainroot" ] && wt=1
    # in-progress operation, resolved against the per-worktree gitdir
    gitdir=$(git -C "$cwd" --no-optional-locks rev-parse --absolute-git-dir 2>/dev/null)
    if   [ -d "$gitdir/rebase-merge" ] || [ -d "$gitdir/rebase-apply" ]; then gitstate="REBASE"
    elif [ -f "$gitdir/MERGE_HEAD" ];       then gitstate="MERGE"
    elif [ -f "$gitdir/CHERRY_PICK_HEAD" ]; then gitstate="CHERRY-PICK"
    elif [ -f "$gitdir/REVERT_HEAD" ];      then gitstate="REVERT"
    elif [ -f "$gitdir/BISECT_LOG" ];       then gitstate="BISECT"
    elif [ "$detached" = "1" ];             then gitstate="DETACHED"     # a stopped op outranks plain detached
    fi
    changed=$(git -C "$cwd" --no-optional-locks status --porcelain 2>/dev/null | grep -c .)
    commit_subj=$(git -C "$cwd" --no-optional-locks log -1 --format='%s' 2>/dev/null)
    commit_ts=$(git -C "$cwd" --no-optional-locks log -1 --format='%ct' 2>/dev/null)
    ab=$(git -C "$cwd" --no-optional-locks rev-list --count --left-right '@{upstream}...HEAD' 2>/dev/null)
    [ -n "$ab" ] && { behind=$(printf '%s' "$ab" | cut -f1); ahead=$(printf '%s' "$ab" | cut -f2); }
  fi

  # --- auto-compact: effective autoCompactEnabled across the settings layers
  # Walk up from cwd to the nearest .claude/, read only files that exist, and take
  # the first non-null in precedence order (project-local > project > user);
  # default ON. Folded into the ~10s cache, so this costs one jq at most per window.
  acroot="$cwd"
  while [ -n "$acroot" ] && [ "$acroot" != "/" ]; do
    [ -d "$acroot/.claude" ] && break
    acroot=$(dirname "$acroot")
  done
  acfiles=""
  for f in "$acroot/.claude/settings.local.json" "$acroot/.claude/settings.json" "$HOME/.claude/settings.json"; do
    [ -f "$f" ] && acfiles="$acfiles $f"
  done
  if [ -n "$acfiles" ]; then
    # NB: jq's `//` treats `false` as absent, so never use it to pick the value —
    # filter nulls, then take the first element (or default true if none set).
    acval=$(jq -s '[ .[].autoCompactEnabled | select(. != null) ] | if length > 0 then .[0] else true end' $acfiles 2>/dev/null)
    [ "$acval" = "false" ] && ac=0 || ac=1
  fi

  # --- persist (only when the private cache dir exists): atomic write -------
  [ -n "$CACHE" ] && { printf '%s\n' "$jqa"
    jq -nr --arg branch "$branch" --arg changed "$changed" --arg ahead "$ahead" --arg behind "$behind" \
           --arg commit_ts "$commit_ts" --arg bicon "$bicon" --arg commit_subj "$commit_subj" \
           --arg reponame "$reponame" --arg rel "$rel" --arg wt "$wt" --arg gitstate "$gitstate" \
           --arg ac "$ac" '
      @sh "branch=\($branch)", @sh "changed=\($changed)", @sh "ahead=\($ahead)", @sh "behind=\($behind)",
      @sh "commit_ts=\($commit_ts)", @sh "bicon=\($bicon)", @sh "commit_subj=\($commit_subj)",
      @sh "reponame=\($reponame)", @sh "rel=\($rel)", @sh "wt=\($wt)", @sh "gitstate=\($gitstate)",
      @sh "ac=\($ac)"'
  } > "$CACHE.$$" 2>/dev/null && mv "$CACHE.$$" "$CACHE" 2>/dev/null
fi

# --- dir segment: repo name (+ subpath), not the absolute path -----------
if [ -n "$reponame" ]; then
  icon="$I_REPO"; [ "$wt" = "1" ] && icon="$I_WT"   # worktree -> repo-clone icon (single glyph, no separate marker)
  dir="${icon} ${reponame}"
  [ -n "$rel" ] && dir="${dir}/${rel}"
else
  home_path=$cwd                                             # not a repo: ~-collapsed path
  if [ -n "$HOME" ]; then case "$cwd" in                     # param-expansion (no sed): survives a
    "$HOME")   home_path="~" ;;                              # HOME containing regex/sed-delimiter chars
    "$HOME"/*) home_path="~${cwd#"$HOME"}" ;;
  esac; fi
  dir="${I_DIR} ${home_path}"
fi

# --- openrouter: dollar credits left (only when OPENROUTER_API_KEY is set) -
# An authenticated API call is far too slow for a 1s refresh, so the balance
# lives in a private cache file as INTEGER CENTS (jq writes it; integer math
# keeps render-side formatting POSIX-portable) and is re-fetched by a DETACHED
# background curl at most every 5 seconds — a render only ever reads the file,
# never the network, and the key is never written to disk. The pre-fetch touch
# claims the window, so 1s renders can't stack concurrent fetches. Hidden when
# the key is unset, the first fetch hasn't landed, or the response was junk.
# OPENROUTER_CREDITS_URL is a test seam (curl accepts file:// URLs).
#
# The key comes from the environment, or — since Claude Code only inherits the
# shell that LAUNCHED it, never a project's dotfiles — from the first
# OPENROUTER_API_KEY= line of a .env found walking UP from the session cwd (so
# a key in the project root works from any subdirectory). The .env is NEVER
# sourced: the one line is read, unquoted, and charset-whitelisted, so a
# hostile .env can't inject shell or smuggle CRLF headers into curl.
#
# Either source may hold the literal value `keychain` instead of a real key —
# a non-secret sentinel saying "the key is in the macOS keychain". The secret
# is then resolved inside the background fetch (see below) via the sanctioned
# wrapper ~/.claude/bin/openrouter-key, so nothing env-visible or on-disk ever
# holds it. Store it in the keychain under service OPENROUTER_API_KEY with
#   security add-generic-password -a "$USER" -s OPENROUTER_API_KEY -w
# (the trailing bare -w prompts for the value, keeping it out of shell history
# too), then set OPENROUTER_API_KEY=keychain wherever convenient.
orkey="$OPENROUTER_API_KEY"
if [ -z "$orkey" ]; then
  CR=$(printf '\r'); d="$cwd"
  while [ -n "$d" ]; do
    if [ -f "$d/.env" ] && [ -r "$d/.env" ]; then
      while IFS= read -r l || [ -n "$l" ]; do
        case "$l" in export\ OPENROUTER_API_KEY=*|OPENROUTER_API_KEY=*)
          orkey=${l#export }; orkey=${orkey#OPENROUTER_API_KEY=}
          orkey=${orkey%"$CR"}                       # a CRLF-saved .env must not leak \r
          case "$orkey" in
            \"*\") orkey=${orkey#\"}; orkey=${orkey%\"} ;;
            \'*\') orkey=${orkey#\'}; orkey=${orkey%\'} ;;
          esac
          break ;;
        esac
      done < "$d/.env"
      [ -n "$orkey" ] && break
    fi
    [ "$d" = "/" ] && break
    d=${d%/*}; [ -z "$d" ] && d=/
  done
fi
case "$orkey" in *[!A-Za-z0-9._-]*) orkey="" ;; esac   # key charset only — nothing else may reach the curl header
orbal=""
if [ -n "$orkey" ] && [ -d "$cache_dir" ]; then
  orfile="$cache_dir/openrouter.credits"
  orage=99999
  if [ -f "$orfile" ]; then
    ormt=$(stat -c %Y "$orfile" 2>/dev/null || stat -f %m "$orfile" 2>/dev/null || echo 0)
    case "$ormt" in ''|*[!0-9]*) ormt=0 ;; esac
    orage=$(( now - ormt ))
    orc=""; { IFS= read -r orc < "$orfile"; } 2>/dev/null
    case "$orc" in
      ''|*[!0-9]*) ;;                          # empty (fetch pending) / garbage -> hide
      *) orc=${orc#"${orc%%[!0]*}"}; orc=${orc:-0}   # strip leading zeros: "0042" would parse as octal in $(( ))
         orbal="${I_USD} $((orc / 100)).$(printf '%02d' $((orc % 100)))" ;;
    esac
  fi
  if [ "$orage" -ge 5 ] && command -v curl >/dev/null 2>&1; then
    touch "$orfile" 2>/dev/null                # claim this fetch window
    # -m 4 < the 5s window, so a hung fetch dies before the next one can arm:
    # at most ONE curl is ever in flight, no matter how slow the network is
    ( # "keychain" is a SENTINEL, not a key: the real secret stays in the macOS
      # keychain and is resolved only HERE, inside the detached fetch — it never
      # enters the statusline's environment (where `ps -wwE` or any child
      # process could read it), never touches disk, and never costs the 1s
      # render path a keychain fork. Resolution goes through the sanctioned
      # wrapper ~/.claude/bin/openrouter-key (the only audited keychain read),
      # not security(1) directly.
      if [ "$orkey" = "keychain" ]; then
        orkey=$("$HOME/.claude/bin/openrouter-key" 2>/dev/null)
        case "$orkey" in ''|*[!A-Za-z0-9._-]*) exit 0 ;; esac   # same whitelist as the .env path
      fi
      curl -m 4 -fsS -H "Authorization: Bearer $orkey" \
        "${OPENROUTER_CREDITS_URL:-https://openrouter.ai/api/v1/credits}" 2>/dev/null \
      | jq -r '.data | select(.total_credits != null)
               | (.total_credits - (.total_usage // 0)) * 100 | round
               | if . < 0 then 0 else . end' > "$orfile.$$" 2>/dev/null
      # only an actual number replaces the cache; an empty result (curl/jq/auth
      # failure) is dropped, keeping the last good value until the next window
      if [ -s "$orfile.$$" ]; then mv "$orfile.$$" "$orfile"; else rm -f "$orfile.$$"; fi
    ) </dev/null >/dev/null 2>&1 &
  fi
fi

# --- crack: lid-close no-sleep state (recomputed every render) ------------
# `crack` (the lid-closed no-sleep tool) leaves a world-readable deadline file
# while armed: the auto-revert epoch for a timed arm, "inf" for forever. Absent
# (every machine without crack) or already past (the detached revert timer
# deletes it moments later) -> the segment hides. The `read` builtin keeps the
# 1s countdown tick fork-free; CRACK_DEADLINE is a test seam, not a config knob.
crackfile="${CRACK_DEADLINE:-/var/run/crack.deadline}"
crack=""
if [ -r "$crackfile" ]; then
  cend=""; { IFS= read -r cend < "$crackfile"; } 2>/dev/null
  case "$cend" in
    inf)         crack="${I_CRACK}  ${INF}" ;;
    ''|*[!0-9]*) ;;                              # garbage / vanished mid-read -> hide
    *)           [ "$cend" -gt "$now" ] && crack="${I_CRACK}  $(fmt_dh $((cend - now)))" ;;
  esac
fi

# =============================================================================
# LINE 1 — host | dir | credits | model | effort | context | 5h | 7d | clock | crack
# Built by appending "${SEP}${GREY}…${RESET}" segments to $line. Plain string
# concatenation (no subshells) keeps the hot path fork-free.
# =============================================================================
line=""
[ -n "$host" ] && line="${GREY}${hosticon} ${host}${RESET}${SEP}"
line="${line}${dir}"
[ -n "$orbal" ] && line="${line}${SEP}${GREY}${orbal}${RESET}"   # openrouter credits left
line="${line}${SEP}${GREY}${I_MODEL} ${model}${RESET}"
if [ -n "$effort" ]; then
  ei=$(effort_icon "$effort")
  [ -n "$ei" ] && line="${line}${SEP}${GREY}${ei} ${effort}${RESET}" || line="${line}${SEP}${GREY}${effort}${RESET}"
fi
if [ -n "$remaining" ]; then
  r=$(printf '%.0f' "$remaining")
  # auto-compact toggle sits immediately right of the context (RAM) icon; OFF gets
  # the warn splash, then we return to grey for the rest of the label.
  # low remaining context -> amber (214) bar AND size label, matching the off toggle
  ctxfg=250; ctxcol="$GREY"; [ "$r" -le 20 ] && { ctxfg=214; ctxcol="$WARN"; }
  actog=$I_AC_ON; [ "$ac" = "0" ] && actog="${WARN}${I_AC_OFF}${GREY}"
  ctxlabel="$actog"; Wctx=5
  if [ -n "$ctxsize" ]; then
    ctxlabel="$actog ${ctxcol}$(fmt_size "$ctxsize")${GREY}"
    Wctx=$(( (ctxsize * 5 + 500000) / 1000000 )); [ "$Wctx" -lt 1 ] && Wctx=1; [ "$Wctx" -gt 5 ] && Wctx=5   # bar width tracks the cap
  fi
  line="${line}${SEP}${GREY}${ctxlabel} ${RESET}$(bar "$r" "$Wctx" "$ctxfg")"
fi
line="${line}$(window "$fh_left" "$fh_reset" 18000 fmt_hm)"      # 5-hour window
line="${line}$(window "$sd_left" "$sd_reset" 604800 fmt_dh)"     # 7-day window
line="${line}${SEP}${clockicon} ${clock}"
[ -n "$crack" ] && line="${line}${SEP}${WARN}${crack}${RESET}"   # always amber: lid closed, machine awake
printf '%s\n' "$line"

# =============================================================================
# LINE 2 — git: branch [STATE] | subject | age | changed/ahead/behind | PR
# Only rendered inside a repo with a commit. l2of() assembles the line so it can
# be re-run with a shortened subject when the full line would exceed $COLUMNS.
# =============================================================================
if [ -n "$branch" ] && [ -n "$commit_ts" ]; then
  state=""
  [ "$changed" -gt 0 ] && state="${I_CHANGED} ${changed}"
  [ "$ahead"   -gt 0 ] && state="${state:+$state }${UP}${ahead}"
  [ "$behind"  -gt 0 ] && state="${state:+$state }${DOWN}${behind}"
  prbadge=""
  if [ -n "$pr_num" ]; then
    case "$pr_state" in approved) prsym=" $OK" ;; changes_requested) prsym=" $BAD" ;; *) prsym="" ;; esac
    prbadge="${I_PR} #${pr_num}${prsym}"
  fi
  age="$(fmt_age $((now - commit_ts))) ago"
  # l2of SUBJECT -> the assembled line 2 (lets us measure, then re-render shorter)
  l2of() {
    _l="${GREY}${bicon} ${branch}${RESET}"
    [ -n "$gitstate" ] && _l="${_l} ${WARN}${I_WARN} ${gitstate}${RESET}"   # abnormal tree state, amber
    _l="${_l}${SEP}${GREY}${I_COMMIT} $1${RESET}${SEP}${GREY}${I_AGE} ${age}${RESET}"
    [ -n "$state" ]   && _l="${_l}${SEP}${GREY}${state}${RESET}"
    [ -n "$prbadge" ] && _l="${_l}${SEP}${GREY}${prbadge}${RESET}"
    printf '%s' "$_l"
  }
  l2=$(l2of "$commit_subj")
  # measure visible width (strip ANSI); if it overflows $COLUMNS, trim the subject.
  # NOTE: awk `length` counts BYTES on some awks (macOS one-true-awk) and CHARS on
  # others (gawk in a UTF-8 locale), so truncation width is approximate for subjects
  # with multibyte characters — it errs toward trimming a little early, never overflow.
  cols=${COLUMNS:-$(tput cols 2>/dev/null)}; cols=${cols:-80}
  vis=$(printf '%s' "$l2" | awk -v e="$ESC" '{ gsub(e "\\[[0-9;]*m", ""); print length }')
  if [ "$vis" -gt "$cols" ]; then
    subj=$(printf '%s' "$commit_subj" | awk -v n="$(( vis - cols + 1 ))" '{ k = length($0) - n; if (k < 1) k = 1; print substr($0, 1, k) }')
    l2=$(l2of "${subj}${ELL}")
  fi
  printf '%s\n' "$l2"
fi
