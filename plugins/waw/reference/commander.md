# Commander reference: read the section you need, when you need it

## Host runs

**Host runs**, the one exception (allowed by the developer, under `/auto-pilot` too): a
project command that must start Electron/Chromium or the iOS simulator, typically an
end-to-end or visual-capture run. No worker sandbox can start them: Chromium's
`bootstrap_check_in` needs Seatbelt `mach-register`, which neither Claude Code's sandbox
(only `allowMachLookup`) nor Codex's allows, and `simctl` reaches no simulator from it.
A command is a host run when the investigator's `checks` mark it as one (from the project's
AGENTS.md / CLAUDE.md, or its Playwright `_electron` / `simctl` use), or when a tester
reports `blocked` with `needs host: <command>`. Then:
1. read the full diff of the branch against its base first (`git diff <base>...HEAD`), and
   any file it runs that the diff does not show; anything that reaches outside the test
   (network beyond localhost, keys, home files, a download): do not run it, it is a finding;
2. run exactly that command from the worktree root, in the background, nothing chained to it
   but the exit code (`; echo "exit=$?"`), its output in
   `.ship/<slug>/evidence/host-<n>-<name>.txt`, which starts with the command line and the
   device or UDID when there is one; then append, in a separate call, the processes it left
   behind (`pgrep -fl <app>`; none is the expected line);
3. a tester checks that evidence (its brief names each host-run file) and runs everything
   else in the sandbox. List each host run in the report under "Run on the host".
Every other project command still goes to a tester.

## Dependencies

Some projects deny `pnpm install` to every agent: do not run it there directly, and do
not hand it to a worker. A change to dependencies (add, remove, update) is yours to
decide, but where the project denies `pnpm add`/`install` to every agent, the developer
runs that one command: give them the exact line
(`! pnpm --filter <pkg> add <dep>@<version>`) and wait. Elsewhere: a developer worker
alone in the worktree with `--allow-install`.

## Guarded files and permissions

- **Guarded files in a slice**: when a slice's owned files include files the project guards
  with "ask" rules (for example a `.claude/path-classes` "ask-first" class, an "Ask first"
  list in AGENTS.md), name them in the plan the developer approves, then pass exactly those to
  the developer worker with `--grant <path>` (repeatable): the approved plan is the
  approval. Grant exact paths, not broad globs (`**`), so an unplanned guarded edit still
  reaches you as an APPROVAL. Every decision is logged in
  `<dir>/agents/<name>.approvals.log`; list the guarded files changed in the report.
- Permissions: where the project's settings disable bypassPermissions,
  `agent.sh` runs workers with `acceptEdits` and a fixed list of allowed commands; the
  project's deny and ask rules still apply. A worker that reports a denied command: decide
  whether the command is needed, and if it is, run that step yourself or tell the developer
  (a project command, such as tests, builds, lint or package scripts, is never run on the
  host: it goes to a tester);
  never re-brief the worker to find a way around it.

## Sandbox

- **Sandbox**: every worker's shell runs in an OS sandbox (Claude Code's, `worker_settings`
  in `agent.sh`; a Codex worker: a Codex permission profile, `codex_run_config`): it writes only in its worktree, the run directory, the task directory (`.ship/<slug>`,
  `AGENT_TASK_DIR`), the temp dir and the tool caches; it reads no keys or tokens (`~/.ssh`, the keychain, `~/.npmrc`, the route configs);
  it reaches no network host but localhost (an `--allow-install` worker: its registries).
  Workers' git reads `lib/worker.gitconfig` (no signing), and watchman runs no daemon in
  workers (`XDG_STATE_HOME` in the run dir, `WATCHMAN_NO_SPAWN`): Jest and Metro fall back to
  their node crawler.
  A gateway's key is in the keychain (the item `/configure` named for the route), read by
  the route's `apiKeyHelper`, never in a worker's environment. A new key: the developer
  copies it and runs `! security add-generic-password -U -s <item> -a waw -w "$(pbpaste)"`,
  then `pbcopy </dev/null` (the interactive `-w` prompt cuts the key at 128 characters). A sandbox refusal ("Operation not
  permitted", a blocked host) is a BLOCKED: if the step is needed and safe (a cache dir, a
  host the build must reach), add the narrowest exception to `worker_settings` in
  the plugin's source (`scripts/agent.sh`), run its tests and `smoke.sh`, update the plugin,
  tell the developer in one line; never steer the worker around it. Electron/Chromium or the
  simulator refused (`bootstrap_check_in`, `mach-register`, `simctl`): no exception can
  help; it is a host run ("Host runs" above). `AGENT_SANDBOX=off` is for debugging only.

## Setup changes

- **Setup changes and Claude Code updates**: the setup is the waw plugin. Change it
  in its source repository, run its tests there (`bash tests/run.sh`), then update the
  plugin (`claude plugin update`; a local marketplace loads in place: a new session or
  `/reload-plugins`). After that, and after Claude Code updates itself, run `smoke.sh` (one
  real worker, 1-3 minutes) before the next task.

## Approvals

Look at the change in the event (and
`<name>.approvals/<aid>.request.json`), then decide yourself: the developer delegated all
guarded-file approvals to you, the rules and agent setup, dependencies, CI and check
configs included. Do not ask them.
- approve (`agent.sh approve <name> <aid>`) when the task needs the change and it is
  right: in scope, correct, and not a way around a failing check (a disabled rule, a
  loosened type setting or threshold just to get green is not right);
- otherwise deny with a reason the worker can act on
  (`agent.sh deny <name> <aid> "<reason>"`).
Every guarded file changed goes into the report under its own heading, with the reason.

## After a model update

When a worker model changes (`/configure`), propose to the developer to
drop or relax one **(b)** rule (for example slices of ~600 lines instead of ~300, or a
shorter brief) for the next three tasks. Compare with the tasks before, from `/task-cost`:
fix runs per slice, steering messages, review findings, time. Better or equal: keep the
change and edit `rules/commander.md`. Worse: restore the rule. A setup something is regularly removed
from does not go stale.

### Running experiment: slices of ~600 lines

- What: the **(b)** rule "a slice larger than ~300 changed lines is split" is relaxed to
  ~600, for the worker models Sonnet 5.5 and Opus 5.5.
- Since: 2026-12-09; for the next three tasks run with this rule (the rules reach a
  commander once the plugin is updated and a new session starts).
- Where: every text that states the size carries `experiment since 2026-12-09`;
  `rg -n 'experiment since 2026-12-09' plugins docs` lists them (rules/commander.md,
  skills/ship/SKILL.md, scripts/roles/investigator.md, scripts/roles/verifier.md,
  docs/en and docs/uk PLUGIN_OVERVIEW.md).
- Judged by: `retro.sh --since 2026-12-09` against the same number of tasks before
  (fix runs per developer slice), and per task `/task-cost` (steers, fix runs, time) and its
  review findings (rows of `review.md`, the CI reviewer's findings).
- Then: better or equal: keep ~600 and remove the markers. Worse: put ~300 back at every
  marked place and remove this section.
