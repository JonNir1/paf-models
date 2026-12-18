# Branch and worktree workflow

How code moves between `main`, an analysis branch and the agents' worktrees. It applies to every agent and
harness (one orchestrator session, step sessions and subagents).

## Branches

| Branch | Holds | Updated by | On `origin` |
|---|---|---|---|
| `main` | the generic pipeline (no model definitions) | merges of short-lived branches cut from `main` | yes, on the user's OK |
| analysis branch (`analysis2`, ...) | one analysis: its models, priors, plan, cookbook, briefs | fast-forwards from the orchestrator branch | yes, on the user's OK |
| orchestrator branch (`claude/analysis2-orchestrator`, ...) | the orchestrator session's work | the orchestrator session | **never** |
| step and subagent branches | one step session's or one subagent's work | that session or subagent | **never** |

Each branch sits on top of its parent: the step and subagent branches on top of the orchestrator branch, the
orchestrator branch on top of the analysis branch, and the analysis branch on top of (or ahead of) `main`.

## Rules

1. **Generic changes go to `main` first**, on a branch cut from `main` and merged into local `main`. They
   then reach the analysis branch through the orchestrator (rule 6). Analysis-only code never goes to `main`.
2. **The orchestrator works in its own worktree**, on a branch cut from the analysis branch, never with the
   analysis branch itself checked out. Git allows a branch in one worktree only, so this keeps the analysis
   branch free, and it keeps unfinished work out of the code that cloud jobs run.
3. **Step sessions branch from the orchestrator branch**, not from the analysis branch. A harness that
   creates the worktree must be given the orchestrator branch as its base. The orchestrator merges a step
   branch back into its own branch when the step's work is done.
4. **Subagents share their session's worktree.** In the code-test-review loop the Coder and Tester write in
   turn and the Reviewer only reads, so they need no worktree of their own. Give a subagent its own worktree
   (cut from its session's branch, merged back into it) only when two writers run in parallel on separate
   files.
5. **Small, atomic commits.** One logical unit per commit (one module or function together with its
   tests), standalone where possible; never bundle several modules into one commit. Commit freely on your
   own branch; the session that owns the worktree commits, not its subagents. Merge into the parent branch
   when a unit of progress is done (a feature finished, a step's code ready), not after every commit.
6. **Updating the analysis branch.** In the orchestrator worktree, first `git merge main` if `main` moved,
   then fast-forward the analysis branch to the orchestrator branch with `git fetch . HEAD:<analysis>`. That
   command refuses anything but a fast-forward, so the analysis branch never needs to be checked out.
7. **Remote.** Only `main` and the analysis branches are pushed, and only on the user's explicit OK, each
   time. Orchestrator, step and subagent branches are never pushed and never opened as pull requests.
   Cloud jobs run `origin/<analysis>` at a pinned commit, so anything a job needs must be on the analysis
   branch and pushed before the job is planned.
8. **No history rewrites** of a pushed branch: no rebase, no force-push. Bring `main` in with a merge.
9. **Data and outputs** live in the main checkout. Run local eval from there with `PAF_REPO_ROOT` pointing
   at the worktree whose code you want (AGENTS.md, "Run from the repo root").
10. **Cleanup.** Once a step or subagent branch is merged, delete the branch (`git branch -d`) and, with the
   user's OK, its worktree.

## Analyses, checkpoints and tags

- **One branch per analysis**, cut from `main`. Its plan and status are in that branch's `ANALYSIS.md` (the older `analysis1` and `analysis2` still hold them in their README until the convention in `guides/analyses.md` is applied). `main`'s README is the only primary README; the plan skeleton is in `guides/analyses.md`.
- **`X.9` steps are stop-and-review checkpoints.** Surface the diagnostics and prompt a discussion (with the PI where the plan says so). Do not pre-decide the outcome, and do not start the next step until the user signs the checkpoint off.
- **Tags:**
  - `analysis1-v1.0`: the archived `model1` to `model5` analysis (branch `analysis1`). **INVALID**: the race clock was cue-locked (README, "Time bases"). The tag was moved on 2026-12-18 to the commit that adds the INVALID banner.
  - `unified-pipeline-v1.0`: the first unified-pipeline `main`, CI-green on all tiers on real EMC2.
  - `v1.1`: EMC2 3.5.0 and the fail-loudly release.
  - `v1.2`: the clean-slate generic `main` (no model definitions, generic eval knobs) plus the time-base fix. The tag was moved on 2026-12-18 from b521db0 (CI-green on all tiers on 2026-11-24) to the time-base fix. L1, L2, L3 and the image workflow were all green on f1ce003 on 2026-12-18; the tag sits on the docs-only commit that records this.
  - Branch from a tag with `git switch -c <name> <tag>`. Version history: `CHANGELOG.md`.

## Commands

```powershell
# Orchestrator worktree, cut from the analysis branch
git worktree add .claude/worktrees/<name> -b claude/<analysis>-orchestrator <analysis>

# Step session worktree, cut from the orchestrator branch
git worktree add .claude/worktrees/<step-name> -b claude/<step-name> claude/<analysis>-orchestrator

# In the orchestrator worktree: take a finished step, bring in main, update the analysis branch
git merge --no-ff claude/<step-name>
git merge main
git fetch . HEAD:<analysis>

# Push, only on the user's OK
git push origin main <analysis>
```
