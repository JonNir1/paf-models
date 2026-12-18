# Analysis 2: agent session briefs (steps 1-5)

One session per step, started in order: each step needs the previous step's STOP checkpoint signed off.
Steps and science: `ANALYSIS.md` ("Plan, data and models"); manual commands: `scripts/analysis2_cookbook.md`.
This file covers how an agent runs each step on AWS Batch through the wrapper.

## Rules for every step session

- **Branches and worktrees** (`WORKFLOW.md`). Work in a worktree on a branch cut from the orchestrator
  branch `claude/analysis2-orchestrator`, never from `analysis2` itself, and never with `analysis2` checked
  out. When the step's code is done, the orchestrator merges your branch into its own and fast-forwards
  `analysis2`. Subagents share your worktree unless two of them write in parallel on separate files. Never
  push your branch and never open a pull request; only `main` and `analysis2` go to `origin`, and only on
  the user's OK.
- **Code the jobs run.** Jobs run `origin/analysis2` at a pinned commit (`--ref analysis2`), so anything a
  job needs must reach `analysis2` through the orchestrator and be pushed before you plan the job.
- **Data and outputs** live in the main checkout
  `C:\Users\nirjo\Documents\University\PhD\Projects\paf-models`: run local eval with that as the cwd and
  `PAF_REPO_ROOT` pointing at your worktree (AGENTS.md, "Run from the repo root"), for example
  `cd <main checkout>; $env:PAF_REPO_ROOT = '<your worktree>'; $env:R_LIBS_USER = 'C:\Users\nirjo\R_library\4.5'; Rscript -e "source(file.path(Sys.getenv('PAF_REPO_ROOT'), 'R/eval/convergence.R'))"`.
- **Cloud access** only through `scripts/paf-aws.ps1`. Start with `whoami`; if the SSO session has
  expired, ask the user to run `aws sso login --profile paf-agent` (never run it yourself).
- **Approval.** For every `launch`, `terminate` and `promote`: run `plan` first (or say what promote will
  copy), paste the whole printed block into chat, and wait for the user's explicit yes for THAT plan id.
  The hook then shows a prompt as well. A plan expires after 30 min; re-plan if it does.
- **Budget.** Never launch a plan that says OVER BUDGET. Show the step's envelope (below) and ask the
  user to raise the budget, which they do themselves in CloudShell (`infra/README.md`, section 2,
  "Raising the budget"). Never raise caps, timeouts or budgets yourself.
- **Market.** Spot by default. Propose on-demand (queue `paf-ondemand`, max 16 vCPU = 1 instance) only if
  a job is long and keeps losing its spot instance; that needs its own approval.
- **Layout.** A real job takes a whole `c6a.4xlarge` (16 vCPU; the cap is 64, so 4 run at once, then the
  next wave). Several jobs go in ONE plan, separated by `+`. `--env NAME=VALUE` applies to every job in
  the plan, so jobs that need different env go in separate plans.
- **Monitoring.** `status <plan-id>` at most every 20-30 min (wait with a background `sleep 1500`, then
  check). `logs <job-id> --tail 50` for a stuck or failed job. `cost` calls Cost Explorer ($0.01 each):
  at most once per check-in day.
- **Results.** `sync <fit|recovery|bf|ppc|logs>` downloads new files to the main checkout and never
  overwrites. It downloads EVERYTHING under that prefix (S3 egress about $0.09/GB): sync once per stage,
  not per job.
- **Command-line text.** Write "A.W.S." instead of the bare word in commit messages and other command
  lines, or the hook blocks the command.
- **STOP checkpoints (X.9).** Report the diagnostics and stop. Do not pre-decide the outcome, do not start
  the next step, do not promote or launch anything past the checkpoint. *(PI)* marks a PI sign-off.
- **Never** edit the wrapper (`scripts/paf-aws.ps1`, `R/cloud/`), `infra/`, hooks or settings; never
  call the raw CLI or an SDK. Findings go to the local `docs/` of the main checkout (not tracked).

**Cost notation.** `p` = c6a.4xlarge spot $/h (the plan prints the live price; about $0.30); each job
also pays about 0.1 h of instance start-up and idle. `T` = hours of one fit to convergence, `B` = hours
of one bridge-sampling run, `P` = hours of one PPC run. None is known yet: step 1 measures `T`, step 3's
first job measures `B`, step 5's first job measures `P`. Each plan's estimate uses the ledger median once
one job of that kind has finished. Default timeouts per job: fit/resume/recovery 24 h, bf 12 h, ppc 6 h.

---

## Step 1: fit the 8 models

Prerequisite: the raw data is in `s3://jon-nir/paf-models/inputs/data/exp{1,2}/Exp{1,2}_clean.csv` (ask
the user to confirm, or to upload it: cookbook "Upload the raw data").

1. **Measure first (2 jobs, 1 wave).** The smallest and the largest model, so `T` is bracketed:
   `scripts/paf-aws.ps1 plan fit --model-script R/fit/pt_null.R + fit --model-script R/fit/pt_vAB.R --ref analysis2`.
   Worst case 2 x 24.1 h x p (about $15).
2. **The other 6 (1 plan, waves of 4 + 2):** `plan fit --model-script R/fit/pt_v.R + fit --model-script R/fit/pt_A.R + ...`
   for `pt_v pt_A pt_B pt_vA pt_vB pt_AB`. Envelope 6 x (T + 0.1) x p; at T = 4 h, about $7.
3. A fit that hit its 24 h timeout or did not converge: `promote` (approval), then
   `plan resume <DATE>_<model>.rds --ref analysis2`.
4. `sync fit`, then locally `R/eval/convergence.R`.

**1.9 STOP (sanity check):** report the convergence table and verdict; flag severe non-convergence and
models that needed resumes, with the measured `T` per model and the step's actual cost (ledger). Then
ask whether to `promote` the latest fit of each model to `inputs/fit/` (steps 2-5 read from there).

## Step 2: parameter recovery

Prerequisite: 1.9 signed off and the fits promoted (`promote` prints the file names; use them below).

1. Per generating model, `N = 3` simulations (one job each; simulated RTs are truncated to the
   search-locked 0.08-1.0 s window, `SEARCH_LOCKED_WINDOW`, and the dropped share is logged):
   `plan recovery <DATE>_pt_null.rds 1 + recovery <DATE>_pt_null.rds 2 + recovery <DATE>_pt_null.rds 3 + ... --ref analysis2`.
   24 jobs in total; split into 2-3 plans if one plan's worst case is over budget.
   Envelope 24 x (T + 0.1) x p; at T = 4 h, about $30.
2. `sync recovery`, then locally `N_SIMS <- 3L; source(.../R/eval/recovery.R)` and
   `R/eval/review_convergence_and_recovery.R`.

**2.9 STOP *(PI)*:** is the `B` locus recoverable; is the truncation bias on `B`, `A`, `t0` and the
PrevTar effects material (if so, a custom truncated likelihood); and how many simulations step 3 uses.

## Step 3: model recovery, 8 x 8

Prerequisite: 2.9 signed off, including `N` (below, `N` is that number).

1. **Measure `B` first:** one BF job on a main fit, which step 4 reuses:
   `plan bf <DATE>_pt_vB.rds --ref analysis2`.
2. **Refits:** each generating model's `N` simulations refit with the 7 other candidates (the same-model
   fits from step 2 are reused): `plan recovery <DATE>_<gen>.rds <k> --fit-model-script R/fit/<cand>.R + ... --ref analysis2`.
   56N jobs, so several plans (for example one per generating model).
3. **Marginal likelihoods** of all 64N recovery fits, in plans that set the recovery location once:
   `plan bf <recovery-fit-file> + bf <...> --env FIT_PREFIX=results/recovery --env FIT_DIR=outputs/models/fit_recovery --ref analysis2`.
   File names follow `recovery_stem()` (`<DATE>_<gen>_recovery_sim<k>[_fit_<cand>].rds`, DATE = the
   refit's run date). The wrapper has no listing command, so take the names from `sync recovery` (large:
   about one fit file per job) or ask the user for a listing; do not guess dates.
4. `sync recovery` and `sync bf`, then locally `N_SIMS <- <N>; source(.../R/eval/model_recovery.R)`.

Envelope 56N x (T + 0.1) x p + 64N x (B + 0.1) x p: at N = 3, T = 4 h, B = 0.5 h, about $200 + $35.
This is well over $50/month: present it BEFORE launching anything past item 1, and ask the user to raise
the budget or to reduce `N` or the set of generating models.

**3.9 STOP:** the confusion matrix (`outputs/evaluation/model_recovery/`); can the BF separate `v`, `B`
and `A`? Report `margin` vs `spread` (near-ties) and `n_split_warnings`.

## Step 4: model comparison and prior sensitivity

Prerequisite: 3.9 signed off.

1. BF of the other 7 main fits (pt_vB was done in step 3): one plan, `bf <DATE>_<model>.rds + ...`.
   Envelope 7 x (B + 0.1) x p.
2. Locally `R/eval/bayes_factors.R` and `R/eval/goodness_of_fit.R` (LOO with Pareto-k, DIC, BPIC).
3. **Prior sensitivity** for the top models (agree with the user which ones; `k` of them): effect-prior
   SDs x0.5 and x2. One plan per scale, because `--env` covers the whole plan:
   `plan fit --model-script R/fit/<m>.R + ... --env PT_PRIOR_SD_SCALE=0.5 --ref analysis2`, and again
   with `PT_PRIOR_SD_SCALE=2`. Then `promote --include-sensitivity` (approval) and BF of the `_sd` fits.
   Envelope 2k x (T + 0.1) x p + 2k x (B + 0.1) x p; at k = 2, T = 4 h, about $10.
4. Locally the sensitivity comparison with a separate `BF_DIR` (cookbook, step 4 item 3).

**4.9 STOP *(PI)*:** the model ranking; co-winners allowed.

## Step 5: posterior predictive checks

Prerequisite: 4.9 signed off.

1. Measure `P` on one model, then the rest in one plan: `plan ppc <DATE>_<model>.rds + ... --ref analysis2`.
   Envelope 8 x (P + 0.1) x p. If `P` turns out short (minutes), propose running the rest locally instead.
2. `sync ppc`, then locally `R/eval/ppc.R` (cells: experiment x difficulty x target repeat).

**5.9 STOP:** interpretation, and the Phase 2 (cue as a second priority source) decision.
