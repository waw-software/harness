---
name: ship
description: Take a task from the developer's words to a pull request, as the commander. Workers do the research, the code, the tests and the review (agent.sh, attack.sh); you ask only the questions that are the developer's, show a short plan, check every worker's result and deliver, without stopping in between. Use when the user types /ship.
disable-model-invocation: true
---

# ship

Argument: `$ARGUMENTS`: a task in the developer's words, an issue (`#N`, a Jira key or a
URL), nothing right after `/brainstorm` (its notes are the task), or
`resume <path of a handoff.md>` (step 0).

The developer gives the input and takes the decisions that matter; you command as the
commander rules say (`rules/waw/commander.md`); the developer reads the plan and the report,
and merges.

Run `stage.sh <step> --task <slug>` as the first thing of each step (`workspace`,
`understand`, `ask`, `plan`, `build`, `verify`, `deliver`; in step 1 right after the slug),
`stage.sh wait <reason> --task <slug>` before each wait for the developer and
`stage.sh resume --task <slug>` after the answer, and `stage.sh done --task <slug>` at the
end (step 7): `/task-cost` measures the steps from these marks.

Workers: `inv-1`, `plan-review-1`, `dev-<slice>`, `dev-<slice>-fix1`, `test-1`, `verify-1`;
briefs in `<dir>/briefs/<name>.md`, output `--out <dir>/agents`.

## 0. Resume

With `resume <file>`: run `stage.sh handoff-check <file>` first; anything but `handoff ok`:
stop and tell the developer. Then enter the worktree it prints with `EnterWorktree` and
`name` = the last folder of that path (never a name from the file); check
`git rev-parse --show-toplevel` and the branch against what it printed; `<dir>` is its
`.ship/<slug>/`; run `stage.sh follow-up --task <slug>`; read `task.md` and the handoff's
Open items only; continue with the developer's request, with §6 Triage and §7 for any
change.

## 1. Workspace

One task is one branch in one worktree, shared by all its workers.

1. Pick `<slug>`: kebab-case, at most 40 characters; after `/brainstorm`, or with a prompt
   naming `.ship/<slug>/`, that one. Pick `<branch>`: a project rule wins, else its recent
   branches' form, else with a Jira ticket `<type>/<KEY>_<2-6 lowercase words>` (`fix` for a
   bug or fix, else `feat`; the key in capitals; e.g. `feat/PROJ-123_status-label`), without
   one `<type>/<slug>`.
2. `<dir>` = the output of `task.sh dir <slug>` (never committed). Write `<dir>/prompt.md`:
   the line
   `Follow ${CLAUDE_PLUGIN_ROOT}/skills/ship/SKILL.md for this task. Run files: .ship/<slug>/ in this workspace.`
   then the task exactly as the developer gave it.
3. Run `task.sh clean`, then
   `task.sh open <slug> --branch <branch> --prompt-file <dir>/prompt.md`:
   - `handed-off <path>`: Orca opened a workspace with its own session. Name it to the
     developer and stop.
   - `path <path>`: enter it with `EnterWorktree` and `name` = the last folder of `<path>`,
     never with `path`.
   - `here <path>`: this session already is the workspace. Work here.

   From here `<dir>` is `.ship/<slug>/` of the workspace; create `briefs/`, `agents/`,
   `context/` in it.
4. Start `task.sh deps <path>` in the background now; it must finish before the first worker
   that builds, tests or lints. It fails: show the developer the tail of `.ship/deps.log`.

## 2. Understand

0. **Size.** From the task, its context and a quick look with Explore, pick the size; the
   plan shows it and the developer may correct it:
   - **S**: at most 2 files and ~50 changed lines, no risky zone (step 6), every acceptance
     criterion provable by one command or one screen. No investigator: locate the code with
     Explore or read it yourself and write the plan. One developer. A tester always.
   - **M**: everything else. The flow below, without the plan review; an investigator when
     the area is unfamiliar to you, spans many files, or you want the slice briefs drafted;
     otherwise read the code yourself and write the plan and the slice briefs (see "When to
     delegate" in the commander rules).
   - **L**: more than two slices, or a risky zone. The full flow, with an investigator and
     the plan review.

   Bigger than its size (a third file, a risky zone): move it up and say so in one line.
1. **Context, yourself.** An issue: `gh issue view <ref> --comments` (GitLab: `glab`). A
   Jira ticket: everything `rules/jira-tickets.md` says. Linked pages, designs, Slack
   threads: through the connectors. Save what the workers need in `<dir>/context/`;
   `<dir>/notes.md` when it exists is part of it.
2. **Investigator** (`inv-1`, when the size calls for one). Brief: the task and context
   files; a draft plan with slice briefs (`<dir>/briefs/dev-<slice>.md`); the project's
   `AGENTS.md` / `CLAUDE.md` rules that bear on the task; what in the code
   the change builds on (earlier pull requests, shared modules) can make a criterion false,
   in `risks` with `file:line` and whether this task fixes it. In a risky zone (step 6) also
   the threats: each outside input, secret or permission touched: how it can be abused, what
   the plan does.
3. **Check it** as the commander rules say ("Checking what comes back", Investigator). A
   claim that does not hold: resume the investigator with the correction.

## 3. Ask, once

Ask only what is the developer's to decide (`rules/waw/decisions.md`), in one
`AskUserQuestion` call; never what the notes or the task already answer. Decide the rest
yourself, one line per decision.

## 4. Plan

1. When the answers change the draft, resume the investigator with them (`inv-1-plan`) for
   the final plan and its slice briefs; without an investigator, update the plan yourself.
2. Check the slices: no file in two slices; shared files owned by one slice; each slice owns
   the tests and shared components that import its changed modules; each slice at most ~600
   changed lines (experiment since 2026-12-09); interfaces where slices meet; every
   acceptance criterion has a proof. Size L: also a plan reviewer (`plan-review-1`, brief:
   the task, the plan file, "review this plan"); in a risky zone also a security review with
   the investigator's threats: what a hostile input can still do to the code the plan
   changes or builds on. What it finds is settled before the plan is shown: changed in the
   plan, or a question in it.
3. Show the plan in the chat, half a page at most: **Size** (S, M or L, and what that
   leaves out); **Will do** (the behaviour after the change, in the developer's terms);
   **Will not do** (what someone could expect and will not get); **Proof** (the acceptance
   criteria, each a check that can fail, and how each will be proven: the e2e spec or the
   tester's tool); **Slices** (one line each: what, owned files; which run in parallel);
   **Guarded files** (the ask-first files slices will change, and why; the developer's "ok"
   approves them, `--grant` in step 5); **Decided myself** (one line each); **Risk** (only in
   a risky zone: what can break, in plain words).

Work larger than one readable pull request (several independent parts, or far more than 400
changed lines): split it into pull requests that each ship by themselves, as a checklist in
one issue (`gh issue create`), and plan the first only. `/ship #N` takes the next one.

Then stop and wait for "ok" or corrections: the only planned stop.

## 5. Build

Write `<dir>/task.md`: the request, the plan as agreed, the acceptance criteria. Then, wave
by wave (a wave = the slices whose dependencies are committed, at most 5):

1. Read each slice's drafted brief `<dir>/briefs/dev-<slice>.md` and correct it (the wave's
   other files, the `--grant` paths); it is the brief you send. A slice without one: write
   it yourself. Start the wave's developers (`dev-<slice>`) in parallel, each with
   `--grant <path>` for its slice's planned guarded files.
2. As each one reports, check it as the commander rules say
   (`agent.sh check <dir>/agents <name>`, the diff). Wrong: a small exact fix yourself, or a
   fix brief (`dev-<slice>-fix1`). Right: commit exactly its files.
3. `out_of_scope_needs`: assign them to the slice that owns the file, or to a new slice.
4. After the last wave: `git diff <base>...HEAD --stat`: only the planned files changed.

## 6. Verify

Start the tester and the review together; they only read.

1. **Tester** (`test-1`, only when no developer is running). Brief: `<dir>/task.md`, the
   evidence directory `<dir>/evidence/`, the project's full check command, the e2e specs to
   run, and for each criterion how to prove it on the running product.
   **Host runs** (the investigator's `checks.host_runs`, or a tester `blocked` with
   `needs host: <command>`): before the tester, run each yourself as the commander rules say
   (evidence file `<dir>/evidence/host-<n>-<name>.txt`), and name each file in the tester's
   brief as a check it reads and does not run again. A tester `blocked` only on `needs host`
   is not a stop: run those, then the tester again.
2. **Review by another model.** In the worktree, in the background, stdout to
   `<dir>/review.md`: `attack.sh --role review --task <dir>/task.md`, and in a risky zone
   also `--role security` (to `<dir>/security.md`). A risky zone: authentication or
   authorization, secrets, money, input from outside the system, deleting or migrating data,
   or a path the project lists as risky. Exit 3 or 4: no reviewer answered; say so in the
   report. Exit 5: partial coverage: triage what it found, run it once more with
   `--max-bytes` raised, or with codex first; still partial: write
   "review: partial (<provider>)" in the report. The answer follows the line starting with
   `provider: `.
3. **Triage.** When the tester and the reviews are back:
   - Size S, or no finding and no bug: triage yourself as the commander rules say
     ("Checking what comes back", Reviewer).
   - Otherwise write `<dir>/handoff.md` (Next: verify) and run the verifier (`verify-1`) with
     a brief of: Goal (a verdict per finding and bug, the proof of each criterion, fix
     briefs); Context (the handoff, `task.md`, the review files, `test-1.result.json`,
     `<dir>/evidence/`, the base ref); You may write: `<dir>/briefs/fix-<slice>-<n>.md`,
     `<dir>/notes/verify-1.md`; Do not: run tests, change code, review again; Done when:
     report in the schema. Match its verdicts
     one-to-one with the inputs (every `blocker` or `non-blocker` row of `review.md` and
     `security.md`, every tester bug); triage a missing, duplicate or `unsure` one yourself.
     Then act on its verdicts, re-opening a location only where the commander rules'
     Verifier check says.
   - Act: `small-exact-fix` yourself; `fix-brief` to that slice's developer (`--resume
     <session> --name dev-<slice>-fix<n>`) after reading it; `ask-developer` with
     `AskUserQuestion` (under /auto-pilot: the decider); `new-item` and `decline` into the
     report. A real finding that makes a criterion false is fixed in this task. Then the
     tester again for the affected criteria and the full check. One review round per task.
4. **Proof is complete** only when every criterion is proven by an e2e spec that asserts it
   or by the tester on the running product (size S: the tester's command), with evidence
   you opened. Code reading or unit tests alone never prove one; what could not be run goes
   under "Not covered". A tester's `pass-with-exclusions` proves only what it proved; each
   exclusion goes under "Not covered". `blocked` is not a result: fix the cause and run the
   tester again; still blocked is a stop ("Stops"): no push, under `/auto-pilot` too.
5. **Documents**: statements in the project's documents that this change made false are
   fixed by a developer brief, once, now; a decision that changes what the product does or
   how it is built goes where the project keeps decisions.

## 7. Deliver

Write the report to `<dir>/mr.md`, then, unasked,
`deliver.sh mr --title "<title>" --description-file <dir>/mr.md` (it pushes and opens the
pull/merge request; later pushes: `deliver.sh push`). The title follows the commits, not the
branch name (`fix` when they fix), with the ticket as the scope when the branch names one:
`fix(PROJ-456): ...`; a project rule wins. Then watch it, unasked: `gh pr checks --watch` in
the background until every job has finished (GitLab: the pipeline, with `glab`). Then read:

- **CI.** Red: brief a developer with the failing job's log lines and files, check, commit,
  push, wait again; after two rounds report it as it is.
- **The AI reviewer's comments.** A CI reviewer posts when its job ends, so read them now
  (`gh pr view --comments`, `gh api repos/{owner}/{repo}/pulls/<number>/comments`; GitLab:
  the notes and discussions). Triage them as the commander rules say (Reviewer). Show the
  developer all of them at once, unasked: each with its verdict and reason in one line and,
  for a real one, your proposed fix; apply nothing silently. What they accept goes to a
  developer worker; check, push, watch the jobs again.

The report, in the pull request and in the chat:

1. **Try it**: how to see it work in a minute.
2. **Proof**: one line,
   `tests: pass | pass-with-exclusions (<check>: <short summary>; ...) | fail | blocked`
   (raw errors stay in `<dir>/evidence/`); then per criterion how it was proven and what it
   showed, with the key screenshots.
3. **E2E proposal**: from the tester, when there is one.
4. **Not covered**: what the proof does not show, and why.
5. **Deploy risk and rollback**: what the merge can break and how to undo it.
6. **Guarded files changed**: each ask-first file touched (`<dir>/agents/*.approvals.log`)
   and why.
7. **Edited by the commander**: each small exact fix (file, why); no heading when none.
8. **Run on the host**: each host run (command, why, evidence file, exit code); no heading
   when none.

Then `Decided myself`, `Review` (who reviewed, what was fixed, declined and why; CI
reviewer too), and `Workers` (`agent.sh report <dir>/agents`, chat only). A checklist
issue: tick the item and add `Part of #N`; the last one gets `Closes #N`.

Update `<dir>/handoff.md` (Next: follow-up; the pull request; the open items), then run
`stage.sh done --task <slug>` and pass its `done:` line on as the last line of the chat
report.

The developer merges. Never merge, never push to the default branch, never deploy.

## Stops

Between "ok" and the pull request you do not ask. Stop only when the task turns out to differ
from what was agreed, a check still fails after two different attempts, workers keep failing
on a slice after a rewritten brief, or the next step could do harm (data loss, production,
secrets, money). Say what happened and what you propose.
