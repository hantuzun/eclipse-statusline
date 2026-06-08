# eclipse

A muted, mostly-monochrome, **two-line status bar** for [Claude Code](https://claude.com/claude-code) —
named for the eclipse, fitting its waxing-moon budget indicators and shadowed palette. One POSIX-sh
script, no daemon: it needs only `jq`, a standard POSIX userland (`awk`/`sed`/`git`/…), and a Nerd Font.
The expensive work is cached per session, so it stays cheap even at a 1-second refresh.

```
 host |  repo/subpath |  Opus 4.8 |  xhigh |  1M ▓▓▓▏  | 🌑 2h 30m ▓▓▓▓▌ | 🌑 3d 16h ▓▌ |  23:18
 main |  fix: tighten the bound … |  1h 43m ago |  3 ↑1
```
*(every icon above is a Nerd Font glyph; the moons/blocks are illustrative)*

## What it shows

**Line 1 — machine / session / budgets** (left-aligned; Claude Code draws its own token counter on the right edge):

| segment | meaning |
|---|---|
| host | hostname, with an Apple icon (local mac) or server icon (ssh / non-mac) |
| repo | the **repo name** + any subpath — a distinct icon when you're in a git **worktree**; outside a repo it falls back to a folder icon + the `~`-collapsed path |
| credits | *(optional)* only when `OPENROUTER_API_KEY` is set — in the environment, or in a `.env` at/above the project directory: a dollar glyph + the [OpenRouter](https://openrouter.ai) credit balance left, refreshed in the background at most every 5 seconds (the bar never waits on the network) |
| model | the model display name (the `(… context)` suffix is stripped) |
| effort | a glyph for high / xhigh / max / ultracode; low & medium are text-only |
| context | a memory icon + the context-window cap (e.g. `1M`) + a usage bar |
| 5h / 7d | the two rate-limit windows: a **moon** that waxes new→full as the window's time runs out, the time left, and a bar of the % remaining. Past its reset → an amber warning + full amber bar (the snapshot is stale; send a message to refresh) |
| clock | a clock face for the nearest hour + `HH:MM`, colon blinking each second |
| crack | *(optional)* only while a `crack` lid-closed no-sleep helper is armed — i.e. when `/var/run/crack.deadline` exists: an **amber** cigarette + the time until auto-revert, or `∞` when armed forever. Hidden on machines without it |

**Line 2 — git** (only inside a repo with a commit):

| segment | meaning |
|---|---|
| branch | git-logo on `main`/`master`, branch glyph otherwise |
| STATE | amber `REBASE` / `MERGE` / `CHERRY-PICK` / `REVERT` / `BISECT` / `DETACHED` when the tree is mid-operation |
| subject | the latest commit subject, ellipsis-truncated only if the line would exceed `$COLUMNS` |
| age | how long ago that commit was |
| changed ↑ ↓ | working-tree change count, then ahead/behind upstream |
| PR | PR number, with a check/cross when approved / changes-requested |

The bars fill to 1/8-cell precision on a dark track and print their percentage inside the bar only when ≤20%, so a nearly-empty bar still reads.

## Requirements

- **POSIX sh** — bash, dash, or zsh-in-sh-mode all work.
- **`jq`** — *required* (parses the JSON Claude Code pipes in). Missing → the bar shows a one-line notice instead.
- **`git`** — optional; enables line 2. Missing or outside a repo → line 2 is simply hidden.
- **A Nerd Font v3** — *required to see the icons.* Install one from <https://www.nerdfonts.com> and set it as your terminal font. **Without a Nerd Font every glyph renders as a missing-character box ("tofu").**

> **Font-coverage note.** Glyphs in the FontAwesome / Octicon range render reliably across Nerd Fonts;
> the Material-Design range (`U+F0000+`) is patchier and some fonts fall back to the wrong glyph. This
> script keeps everything in the FA/Octicon range **except** the moon and clock faces, which are the
> deliberate Material-Design exceptions. If those two don't render in your font, that's why.

## Install

1. Save the script as `~/.claude/statusline-command.sh`.
2. Add to `~/.claude/settings.json`:
   ```json
   {
     "statusLine": {
       "type": "command",
       "command": "sh ~/.claude/statusline-command.sh",
       "refreshInterval": 1
     }
   }
   ```
   `refreshInterval: 1` (the minimum, in seconds) is what makes the clock's colon blink; raise it if you
   prefer fewer updates.

## Customizing

Intentionally **opinionated — no config flags.** To adjust it, edit the clearly-commented blocks at the
top of the script: the **palette** (ANSI 256-colour codes) and the **glyphs** (each is a `printf` octal
escape annotated with its `U+`codepoint and name, plus a one-line recipe for swapping one).

## Performance & privacy

- One `jq` parse + a handful of `git` calls are **cached per session for ~10s**; the clock, bars, and
  countdowns recompute every render. A 1-second refresh is a little shell arithmetic, not a jq+git storm.
- The cache lives in a **per-user private directory** (`$XDG_CACHE_HOME` or `~/.cache/claude-statusline`,
  created mode `0700`) — never world-writable `/tmp`, because the cache file is shell-`source`d. If that
  directory can't be created, caching simply turns off (the bar still works, just recomputes each render).
- The session id used as the cache filename is sanitized to `[A-Za-z0-9_-]`, so a crafted `session_id`
  cannot traverse out of that directory.
- JSON fields are extracted with `jq`'s `@sh` quoting, so the sourced values can't inject shell.
- The OpenRouter balance is fetched by a **detached background `curl`** at most every 5 seconds and
  cached (as integer cents) in that same private directory — a render never waits on the network, and
  the API key itself is never written to disk. A project `.env` is **read, never sourced**, and the
  extracted key is charset-whitelisted before it can reach the `curl` header.
- Safest on a mac: store the key in the **Keychain** and set the non-secret sentinel
  `OPENROUTER_API_KEY=keychain` (in `~/.env` or your shell). The real key is then resolved
  **only inside the detached background fetch** — via the wrapper `~/.claude/bin/openrouter-key`,
  which scopes the keychain read to that one process — so it never appears in any process's
  environment (`ps -wwE`), in shell history, or in a plaintext file:
  ```sh
  security add-generic-password -a "$USER" -s OPENROUTER_API_KEY -w   # prompts for the key
  echo 'OPENROUTER_API_KEY=keychain' >> ~/.env
  ```
  The sentinel needs a `~/.claude/bin/openrouter-key` wrapper on the resolving machine that prints
  the key (e.g. `exec security find-generic-password -s OPENROUTER_API_KEY -w`); without it the
  `keychain` value is simply ignored.

## License

MIT — see [LICENSE](./LICENSE).
