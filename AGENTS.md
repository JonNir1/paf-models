# AGENTS.md

Shared project instructions for coding agents working in `paf-models` (auto-loaded by Antigravity and Codex; imported by `CLAUDE.md` and `GEMINI.md`). This file holds rules and gotchas. Elsewhere:

- `README.md`: what the project is, quick start, **time bases** (canonical statement).
- `guides/`: human-facing reference (repo layout, defining models, running the pipeline, testing tiers, analyses).
- `.agents/references/pipeline-details.md`: technical reference (file catalog, EMC2 3.5.0 object shapes, GoF/BF/PPC/model-recovery contracts, fit-loop contract, S3 layout, Batch). Read it on demand before touching EMC2 wrappers, eval drivers, caching, fixtures, CI or Batch scripts.
- `WORKFLOW.md`: branches, worktrees, tags, what gets pushed. `CHANGELOG.md`: breaking changes.

## What this is

Bayesian hierarchical LBA models of the PAF theory of visual attention, fit to saccade latencies from two visual-search experiments, in **R + `EMC2`** (verified on EMC2 3.5.0; 3.4.1 fits also work unchanged). `main` is the generic pipeline; each analysis lives on its own branch (see `WORKFLOW.md`). A legacy Python pipeline was retired to branch `archive/legacy-python`.

## Run from the repo root

Every R `source()` assumes the **repo root** as the working directory (e.g. `source("R/config.R")` appears inside scripts under `R/`). Never `cd` into a subdirectory before running anything; a wrong cwd fails silently on the first `source("R/config.R")`. `data/` and `outputs/` live in the main checkout, not in git worktrees: to run eval scripts against real data with worktree code, run from the main-repo cwd with `PAF_REPO_ROOT` pointed at the worktree.

## Verifying a change

There is no linter or build system. Run the relevant script AND the appropriate test tier, with `R_LIBS_USER` set to the user library (`$HOME/R_library/4.5`, per global `AGENTS.md`; see `CLAUDE.md` / `GEMINI.md` for harness shell syntax).

```powershell
$env:R_LIBS_USER = "$HOME/R_library/4.5"; Rscript __tests__/run_tests.R                       # L1: about 12 s, no EMC2
$env:R_LIBS_USER = "$HOME/R_library/4.5"; $env:TEST_LEVEL = "2"; Rscript __tests__/run_tests.R # L1 + L2: real EMC2, no MCMC, minutes
```

```bash
TEST_LEVEL=3 Rscript __tests__/run_tests.R   # L3: tiny end-to-end MCMC, about 1 h; CI weekly
```

Tiers and what each covers: `guides/testing.md`. When adding a pipeline, test the logic at L1 (call EMC2 only through the `emc_*` wrappers in `R/helpers/emc2_api.R` so L1 stays EMC2-free), real EMC2 calls at L2 on the fitted fixture (`generate_fitted_fixture.R` if major.minor drifts), and add L3 only if fresh MCMC is required.

Modeling pipeline entry points (from the repo root): `Rscript R/fit/fit_cloud.R --model-script R/fit/mymodel.R` (build fresh) or `--resume <rds>`, and `source()` of the `R/eval/*.R` drivers; see `guides/pipeline.md`.

## Agent tooling (harness- and model-agnostic)

- **Shared specs** in `.agents/skills/code-test-review-loop/`: `SPEC.md` (looped Coder, Tester, Reviewer orchestration, shared working tree, persistent open-issues ledger, iteration cap) and `agents/{coder,tester,reviewer}.md` (EMC2-fluent role prompts, no hardcoded model pins).
- **Harness adapters:** `.claude/` (`agents/*.md`, `skills/code-test-review-loop/SKILL.md`, `settings.json`) and `.gemini/plugins/paf-dev/` (mounted via `.agents/plugins.json`) supply harness-specific frontmatter and tool wiring.
- **Branches and worktrees:** `WORKFLOW.md` (agent branches are never pushed or opened as pull requests).
- **Third-party R skills:** `r-package-development` and `testing-r-packages` are locked in `skills-lock.json` and installed locally under `.agents/skills/` (gitignored; reinstall with `npx skills experimental_install`).

## Data and time bases

`load_data()` (`R/helpers/data.R`) reads the gitignored `data/exp{1,2}/Exp{1,2}_clean.csv`, applies column transforms, enforces ordered factors (`search_difficulty` in {EASY < MIXED < DIFFICULT}, `cue_size` in {NONE < SMALL < MEDIUM < LARGE}) and the RT bounds, and returns a 16-column tibble. A fresh clone has no data. `R/helpers/data.R` is the single source of truth for the canonical factor level orderings, encoded through the closures `StimulusAtLoc`, `TargetAtLoc`, `CueAtLoc`, `PrevTargetAtLoc`, `SearchDifficulty` that EMC2's `design()` calls.

**Time bases** (full statement and table in `README.md`): the raw latency is cue-locked. Everything EMC2 fits, simulates or plots uses the search-locked `rt`; the cue-locked `cue_rt` is used only for the early/late boundary (`LATE_SACCADE_MIN_CUE`). Never feed `cue_rt` to the LBA, never name a cue-locked column `rt_*` (EMC2's `da$rt` partial-matches it), and keep the `t0` prior below the lower edge of `SEARCH_LOCKED_WINDOW`.

## Architecture rules

- **Layers.** `R/config.R` (project-level: RNG, time bases, RT bounds, asymmetric convergence thresholds shared by fit and eval, output dirs; `CODE_DIR` and `FIT_CONFIG_FILE` follow `PAF_REPO_ROOT`, data and output dirs stay cwd-relative). `R/utils.R` is sourced as the FIRST line of every R file via `source(file.path(Sys.getenv("PAF_REPO_ROOT", getwd()), "R", "utils.R"))`. `R/helpers/` is shared by fit and eval; `R/fit/` and `R/eval/` each have their own `helpers/`. Directory map: `guides/repo-layout.md`; per-file catalog: `pipeline-details.md`.
- **Driver vs. helper.** Duplicated file names are always the runnable driver in the layer directory and its computations in `helpers/` (`R/eval/convergence.R` vs `R/eval/helpers/convergence.R`; `recovery.R` likewise). `R/fit/helpers/recovery.R` is fit-side and unrelated to the eval one. Confirm which layer you are in before assuming behavior.
- **Defining a model.** A model is a thin script (`MODEL_NAME`, `build_model(data, n_chains)`, `STRUCTURAL_UNIDENTIFIABLE_PATTERN`, optional `MODEL_DATA_ARGS`) that delegates to `build_lba_model()`. Model definitions are NOT on `main` (the `model1`-`model5` family is archived and invalid on `analysis1`); `__tests__/fixtures/test_model.R` is the template. Declaration contracts, prior rules and fatal errors: `guides/defining-models.md`. A missing or duplicated `MODEL_NAME`, a missing declaration or an invalid pattern is fatal and is not downgraded by `ALLOW_PARTIAL_RECOVERY`.
- **Fitting.** `fit_to_convergence(emc, convergence_criteria, max_tries, batch_size, save_every, post_save_hook, save_path, ...)` in `R/fit/helpers/fitting.R` is the single entry point (it replaced the retired `fit_initial` + `fit_extend_*`). It takes an EMC2 object, warms up a fresh one via `EMC2::fit()` and skips straight to the extension loop for a pre-fitted one (detected by `.sample_iters()`), then adds `batch_size` sampling iterations per try until `check_convergence()` passes and the sample stage reaches `num_samples`, or `max_tries` is exhausted. Groups absent from `convergence_criteria` are not gated. Inputs are validated up front (reachability `existing + batch_size * max_tries >= num_samples`, `1 <= save_every <= max_tries`). `fit_cloud.R` is the thin runner that supplies the cloud hook; `scripts/run_fit.sh` wraps it on a VM.
- **Convergence target** (production default, `R/config.R`): `$mu` Rhat < 1.05 and ESS > 500; `$alpha` Rhat < 1.1 and ESS > 400; `$sigma2` and `$correlation` descriptive only (see `guides/pipeline.md`).
- **Outputs** (`R/config.R`): `MODELS_FIT_DIR = outputs/models/fit` (`YYMMDD_<MODEL_NAME>.rds` + `log_fit_<name>.txt`), `MODELS_RECOVERY_DIR = outputs/models/fit_recovery`, `MODELS_BF_DIR = outputs/models/fit_bf` (in `eval_config.R`), `EVAL_DIR = outputs/evaluation`. There is no global `LOG_FILE`; each fit derives its log via `model_log_path()`. `load_model()` returns the most recent `.rds` per model name by its `YYMMDD_` prefix, and `latest_dated_file()` stops with "Ambiguous latest file" when several share the latest date.
- **Eval knobs and CLIs.** `MODEL_NAMES`, `MODEL_EXCLUDE_PATTERN`, `BF_DIR`/`GOF_DIR`/`LOO_DIR` are pre-settable before `source()`ing eval drivers; `eval_cache_fresh()` invalidates on mtime, model set, thresholds or `EMC2`/`loo` versions; `stamp_emc2_version()` preserves `emc2_version_history` across `run_emc()`; all `fit_*_cloud.R` CLIs exit with status 1 on error and validate `--resume` objects up front (contracts in `pipeline-details.md`).
- **No forced single winner.** GoF and out-of-distribution rankings are reported jointly; co-winners or different best models per criterion are legitimate outcomes.

## Critical gotchas

- **Check fit logs, not stdout.** `fit_cloud.R` wraps fits in `tryCatch`; `outputs/models/fit/log_fit_<name>.txt` is authoritative for run status. It is append-only across runs (spot retries, `--resume`): each run starts with a `===== RUN START =====` header and ends with a `===== RUN SUMMARY =====` block, so read the bottom. A header with no summary after it means the run was killed (e.g. spot reclaim).
- **`CONSTANTS = c(sv = log(1))`** in `R/fit/fit_config.R` is the LBA identifiability anchor. Never remove or alter it.
- **NEVER call `EMC2::update2version()` on these fits.** It targets pre-3.2.0 objects and truncates `attr(dadm, "expand")` to about 1/4 of the trials. Fits from 3.4.1 work under 3.5.0 unchanged.
- **Local R library.** Rely on `R_LIBS_USER` (`$HOME/R_library/4.5`); never add `.libPaths(file.path(Sys.getenv("USERPROFILE"), "R", "library"))` to test or script files. Eval, build and checks can run locally; heavy MCMC belongs on AWS Batch.
- **L3 Smoke C on Windows.** EMC2 PSOCK worker sockets intermittently fail with "creation of server socket failed"; treat local socket errors on Smoke C as this Windows flake (Linux CI forks cleanly).
- **`docs/` and `_deckbuild/` are LOCAL-ONLY** and must NEVER be git-tracked or pushed (gitignored). Do not `git add`, commit or un-ignore them, even if asked to "merge into main", without explicit confirmation. Save user-facing reports and decks under the **main checkout's** `docs/`, not a worktree's. Tracked human-facing reference goes in `guides/`.

## PAF cloud wrapper policy (AWS Batch, `us-east-1`)

This project defines an explicit, gated exception to the global no-AWS rule:

- **Wrapper-only access.** Agents reach AWS **only** through `scripts/paf-aws.ps1` (R driver `R/cloud/paf_aws.R`, SSO profile `paf-agent`, gated by `.agents/hooks/paf-aws-gate.ps1`). Never run raw `aws` CLI, AWS SDK calls (`boto3`, `paws`, `aws.s3`, etc.) or `aws sso login` yourself, in commands or in scripts, and never read `~/.aws` credentials or configs, SSO caches or `AWS_*` variables. If the wrapper reports an expired SSO session, ask the user to run `aws sso login --profile paf-agent`. For any admin or non-wrapper AWS task, write the change or commands and let the user apply them (in AWS CloudShell).
- **Subcommand approvals.** Read-only subcommands (`whoami`, `plan`, `status`, `logs`, `cost`, `sync`, `ls`, `get`) run without approval when invoked alone on one line. Mutating subcommands (`launch`, `terminate`, `promote`) need the user's explicit approval in chat, per action, of the printed plan (jobs, instance type, spot or on-demand, count, estimated cost and wall time, teardown rule). Spot (`paf-spot`, `c6a.4xlarge`) is the default; propose `paf-ondemand` only for long runs. Never raise caps, timeouts or budgets yourself.
- **Wrapper and pin integrity.** Do not edit the wrapper (`scripts/paf-aws.ps1`, `R/cloud/`) and use it in the same task; any wrapper change needs user review and re-pinning (`.paf-aws/paf-aws.sha256`) first. Agents must never edit `.agents/hooks/`, `.agents/hooks.json`, `.claude/settings.json` or `.paf-aws/paf-aws.sha256`.
- **Polling and PowerShell JSON args.** While Batch jobs run, check `status` at most every 20-30 minutes (`status` is free; `cost` calls Cost Explorer and costs money, so use it sparingly). In PowerShell, never pass inline JSON strings on the command line; write JSON with `-Encoding ascii` (no UTF-8 BOM) and pass it via `file://`.
