# waw: commander + workers for Claude Code

The main session is the **commander**: it talks to you, decides, briefs workers, checks what
they deliver and opens the pull request. **Workers** are separate, sandboxed Claude Code or
Codex sessions, each role (investigator, developer, reviewer, tester, verifier) on the model and
route you pick. A model of another family reviews the code.

Documentation: [Skills](../../docs/en/SKILLS.md) (each command step by step) and the
[Plugin overview](../../docs/en/PLUGIN_OVERVIEW.md) (how it works in detail). Українською:
[Скіли](../../docs/uk/SKILLS.md), [Огляд плагіна](../../docs/uk/PLUGIN_OVERVIEW.md).

## What you get

| Part | What it does |
|------|--------------|
| `/configure` | Checks what is installed and logged in. Proposes models per role and finds the route for each, subscriptions first (Codex/ChatGPT, claude.ai, OpenCode Go), then pay per token (OpenRouter, nexos.ai, any Anthropic-compatible gateway). Writes the config, the worker routes, the rules and the settings. |
| `/ship <task>` | From the task to a pull request: investigate, ask once, plan, build in slices, test, cross-review, deliver. |
| `/auto-pilot <task>` | `/ship` without you: a decider model answers the questions, with a time limit. |
| `/brainstorm <idea>` | Talk an idea through before any code. |
| `/task-cost` | The time and cost of each stage, and what the workers used. |
| `/retro` | What past runs cost and where they went wrong, from the ledger in the waw home; then what is new in AI models for the worker roles (releases, retirements, prices) and what your routes already serve. |
| Hooks | A push guard (no merges, no force pushes, no pushes to the default branch), worktrees in `~/worktrees/<repo>/<name>`, and a short note at session start (models, routes). |
| `bin/` | `agent.sh`, `attack.sh`, `task.sh`, `deliver.sh`, `stage.sh`, `retro.sh`, `smoke.sh` and `configure.sh` on the PATH of the Bash tool. `agent.sh check <run dir> <name>` sums up what a finished worker delivered. The events watch (`agent.sh events`) ends after 15 minutes without a worker (`AGENT_EVENTS_IDLE`, in seconds). |
| Rules | The commander rules, git delivery for GitHub and GitLab, and optionally the decisions wizard and Jira tickets. `/configure` copies them into `<config>/rules/waw/` (a plugin cannot ship a CLAUDE.md, and Claude Code skips rule files that are links); the session-start hook keeps the copies current, so do not edit them there. Rarely needed commander rules are in `reference/commander.md`, which the commander reads on demand. |

## Install

```sh
claude plugin marketplace add waw-software/harness
claude plugin install waw@harness
```

Then, in a session: `/configure` (or `/waw:configure`). Start a new session
afterwards so that the rules load.

Requirements: macOS (Seatbelt) or Linux (bubblewrap) for the worker sandbox, plus `jq`,
`python3`, `node`, `git` and `uuidgen`. Optional: `gh` or `glab`, `codex` (review, and Codex workers), `opencode`.

## Where things live

`<config>` is `$CLAUDE_CONFIG_DIR`, by default `~/.claude`.

- `<config>/waw/config`: models and routes (`AGENT_<ROLE>_MODEL`,
  `AGENT_<ROLE>_ROUTE`, `PROVIDERS`, `<P>_MODEL`). Written by `/configure`.
- `<config>/waw/workers/<route>/`: the Claude Code config dir of a worker route.
  Its `settings.json` names the endpoint and an `apiKeyHelper` that reads the key from the
  macOS keychain. The key never enters a worker's environment. Route `codex` (or
  `codex-<name>`) is the `CODEX_HOME` of Codex workers instead: its own Codex login
  (`CODEX_HOME=<dir> codex login`), and the `config.toml` and `hooks.json` that `agent.sh`
  writes.
- `<config>/waw/prices.tsv`: gateway prices, for real-dollar budgets and reports.
- `<config>/waw/state/`: worker slots, session stages, status line figures.
- `<config>/waw/plugin`: a link to the installed plugin version. The session-start
  hook keeps it current.

## What changes when you install it

- **At install** (before `/configure`), in every session of this config: the push guard (no
  merges, force pushes or pushes to the default branch from Claude's Bash), worktrees in
  `~/worktrees/<repo>/<name>`, a short note at session start, the skills and `bin/` on the
  Bash tool's PATH.
- **After `/configure`**: the commander rules in `<config>/rules/waw/` (loaded in every
  session, next to your `CLAUDE.md`, which is not touched), the settings you picked in
  `<config>/settings.json` (status line, script permissions, no attribution, model and
  effort), and `<config>/waw/`. What it replaced is backed up in `<config>/waw/backups/`, and
  what it set is recorded in `<config>/waw/applied.json` for the uninstall.

## Update

The plugin has no fixed `version`: Claude Code takes the commit of `main` as the version, so
every push is an update.

- **Automatically** (recommended): `/plugin` → Marketplaces → `harness` → turn auto-update on.
  Claude Code then checks it in the background (a few minutes after your first message).
  Auto-update is off by default for marketplaces other than the official one.
- **By hand**: `claude plugin update waw@harness`.

The new version loads with the next session, or at once with `/reload-plugins`. On its first
session start, waw itself:
- points `<config>/waw/plugin` (used by the status line) at the new version;
- refreshes the rules in `<config>/rules/waw/`. Claude Code may read them before the hook
  runs, so a changed rule can take one more session;
- rewrites the Codex route's `config.toml` and `hooks.json` on the next Codex worker run.

Your choices, routes and logins in `<config>/waw/` stay. Run `/configure` again only when the
changes ask for it (new route types or settings).

### Pin a machine to a reviewed revision

Use this on a machine whose code must not change by itself (a work machine, for example):
the plugin's code runs on every machine that updates, so every push to `main` would otherwise
reach it. `claude plugin marketplace add` takes a URL, a path or a GitHub repo, so the pin is
made from a local checkout that you move on purpose.

```sh
git clone https://github.com/waw-software/harness.git ~/waw-pinned
git -C ~/waw-pinned checkout --detach <reviewed commit sha>
git -C ~/waw-pinned rev-parse HEAD        # must print the sha you reviewed
claude plugin uninstall waw@harness       # only when it was installed from GitHub
claude plugin marketplace remove harness
claude plugin marketplace add ~/waw-pinned
claude plugin install waw@harness
```

Then keep auto-update off for `harness` (`/plugin` → Marketplaces → `harness`), start a new
session, and check that `claude plugin list` shows waw from the local marketplace. Keep the
checkout outside any worker's worktree, and let nothing else write to it.

Upgrade: review the new commits, move the checkout, update.

```sh
git -C ~/waw-pinned fetch
git -C ~/waw-pinned log --oneline HEAD..origin/main
git -C ~/waw-pinned checkout --detach <new sha>
claude plugin update waw@harness
```

The new revision loads with the next session, or at once with `/reload-plugins`.

Roll back: `git -C ~/waw-pinned checkout --detach <previous sha>`, then
`claude plugin update waw@harness` and a new session (or `/reload-plugins`).

## Remove it

```sh
configure.sh uninstall            # rules, settings it set, the plugin and its marketplace
configure.sh uninstall --purge    # also logs the worker routes out and removes <config>/waw
```

Run it from a session with the plugin (`! configure.sh uninstall`), or ask Claude to remove
waw. It puts back the settings it changed, as they were before, unless you changed them
since (a backup goes to `<config>/backups/`). It never deletes keychain items (it prints the
commands) or worktrees. Without the plugin installed:
`rm -rf <config>/rules/waw`, and remove the status line and the `agent.sh`/`attack.sh`/...
permissions from `<config>/settings.json` by hand.

## Develop

```sh
bash tests/run.sh        # isolated tests of the scripts (no real model calls)
smoke.sh                 # one real worker: sandbox, guard, route (a few cents)
```

To test the plugin without touching your own `~/.claude`, use
`test-config/claude-setup-test` from the repository root. It runs Claude Code with
`CLAUDE_CONFIG_DIR=~/.claude-setup-test` and only this plugin installed.

## Worker runtimes

- **Claude Code** on `anthropic`, `opencode-go` (the OpenCode Go subscription through its
  Anthropic-compatible API, checked with GLM 5.3 and Kimi K3), or a paid gateway.
- **Codex** on route `codex`: GPT workers on the ChatGPT subscription. They get the same role
  prompt, report schema (a strict copy), guards (`hooks/codex-pre-tool.sh`), approvals and
  sandbox (a Codex permission profile: no secret reads, writes in the worktree, localhost
  only). The project's Claude Code permission rules go through `codex-policy.mjs`. A project
  whose rules it cannot follow sends the role to its fallback route. Skills: the project's
  (`.agents/skills`) and the route's (`<route dir>/skills`), not your own `~/.agents/skills`
  and not Codex's bundled ones. A Claude Code worker likewise gets its project's skills and
  its route dir's `skills/`.

The opencode CLI serves code review and decisions only.
