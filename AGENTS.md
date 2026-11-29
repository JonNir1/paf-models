# AGENTS.md

Shared project instructions for coding agents working in `paf-models` (auto-loaded by Antigravity and Codex; imported by `CLAUDE.md` and `GEMINI.md`). Deep technical reference material (complete file catalog, EMC2 3.5.0 object shapes, per-driver GoF/BF/PPC/model-recovery contracts, CI details, and S3 layout) lives in `.agents/references/pipeline-details.md` — read it on demand when touching those areas.

## What this is

Bayesian hierarchical cognitive modeling of the **PAF (Priority Accumulation Framework)** theory of visual attention, fit to saccade-latency data from two visual-search experiments. The full stack is **R + `EMC2`** (verified on EMC2 3.5.0; 3.4.1 fits also work unchanged): `R/helpers/data.R` ingests and reshapes the raw experimental CSVs, and a family of hierarchical LBA (Linear Ballistic Accumulator) models is fit and compared. (A legacy Python data pipeline was retired to branch `archive/legacy-python`.)

## Run from the repo root

Every R `source()` assumes the **repo root** as the working directory (e.g. `source("R/config.R")` appears inside scripts under `R/`). Never `cd` into a subdirectory before running anything. Note: `data/` and `outputs/` live in the main checkout, not git worktrees — to run eval scripts against real data using worktree code, run from the main-repo cwd with `PAF_REPO_ROOT` pointed at the worktree.

## Common commands

There is **no linter or build system**. A `testthat` suite lives in `__tests__/`. Verifying a change: run the relevant script AND the appropriate test tier below, ensuring `R_LIBS_USER` is set to the user library (`$HOME/R_library/4.5`, per global `AGENTS.md`; see `CLAUDE.md` / `GEMINI.md` for harness shell syntax).

R (modeling pipeline; from repo root):
```r
Rscript R/fit/fit_cloud.R --model-script R/fit/mymodel.R   # build fresh + fit to convergence
Rscript R/fit/fit_cloud.R --resume 260618_mymodel.rds      # resume a saved fit (called by scripts/run_fit.sh)
source("R/eval/convergence.R")                             # convergence table + verdict across discovered models
source("R/eval/goodness_of_fit.R")                         # GoF/model comparison (DIC/BPIC/LOO/WAIC)
source("R/eval/bayes_factors.R")                           # bridge-sampling MLL + log Bayes factors
source("R/eval/recovery.R")                                # parameter recovery analysis
source("R/eval/model_recovery.R")                          # model recovery confusion matrix
source("R/eval/ppc.R")                                     # posterior predictive checks
source("R/eval/examine_model.R")                           # inspect a single fitted model
```

R (tests — PowerShell vs. Bash):
```powershell
# Windows PowerShell:
$env:R_LIBS_USER = "$HOME/R_library/4.5"; Rscript __tests__/run_tests.R                       # L1: unit (<15 s, no EMC2)
$env:R_LIBS_USER = "$HOME/R_library/4.5"; $env:TEST_LEVEL = "2"; Rscript __tests__/run_tests.R # L2: + real EMC2, no MCMC (minutes)
```
```bash
# Bash / Linux / CI:
R_LIBS_USER="$HOME/R_library/4.5" Rscript __tests__/run_tests.R                 # L1
R_LIBS_USER="$HOME/R_library/4.5" TEST_LEVEL=2 Rscript __tests__/run_tests.R    # L2
TEST_LEVEL=3 Rscript __tests__/run_tests.R                                      # L3: + fit smoke tests (CI weekly, ~1 h)
```

| Tier | Dir | Scope | Cost | CI Schedule |
|---|---|---|---|---|
| L1 | `__tests__/helpers/` | Pure helpers + `load_data()` + fit/PPC/recovery orchestration with EMC2 mocked via `emc_*` wrappers (`R/helpers/emc2_api.R`, `local_mocks()` in `__tests__/fixtures/common.R`). | ~12 s | Every push/PR + manual (`.github/workflows/test.yml`). |
| L2 | `__tests__/models/` | Real EMC2, no MCMC. Builds synthetic `test_model` **once** (`EMC2::design()` is ~5 min/model) + checks shapes, LL, GoF/LOO, recovery, and PPC on `__tests__/fixtures/test_model_fitted.rds` (3.5.0) and `test_model_fitted_3.4.1.rds`. | minutes | Nightly 03:00 UTC + manual (`build.yml`). |
| L3 | `__tests__/fit/` | Tiny end-to-end MCMC (`n_chains=2`, `test_fit_smoke.R`): Smoke A/B (`fit_to_convergence` fresh + resume), Smoke C (recovery). | ~1 h | Weekly Sun 04:00 UTC + manual (`smoke.yml`). |

When adding a new pipeline, test logic at L1 (call EMC2 only through `R/helpers/emc2_api.R` wrappers so L1 stays EMC2-free), real EMC2 calls at L2 on the fitted fixture (`generate_fitted_fixture.R` if major.minor drifts), and add L3 only if fresh MCMC is required.

## Agent tooling (harness- and model-agnostic)

- **Shared single source of truth (`.agents/skills/code-test-review-loop/`)**: `SPEC.md` (looped Coder → Tester → Reviewer orchestration, shared working tree, persistent open-issues ledger, iteration cap) and `agents/{coder,tester,reviewer}.md` (EMC2-fluent role prompts, no hardcoded model pins).
- **Harness adapters**: `.claude/` (`agents/*.md`, `skills/code-test-review-loop/SKILL.md`, `settings.json`) and `.gemini/plugins/paf-dev/` (mounted via `.agents/plugins.json`) supply harness-specific frontmatter and tool wiring.
- **Third-party R skills**: `r-package-development` and `testing-r-packages` are locked in `skills-lock.json` and installed locally under `.agents/skills/` (gitignored; reinstallable via `npx skills experimental_install`).

## Data loading (R-native pipeline)

`R/helpers/data.R` `load_data()` reads gitignored `data/exp{1,2}/Exp{1,2}_clean.csv`, applies column transforms, enforces ordered factors (`search_difficulty` ∈ {EASY < MIXED < DIFFICULT}, `cue_size` ∈ {NONE < SMALL < MEDIUM < LARGE}), and applies RT cutoffs, returning a 15-column tibble. A fresh clone has no data; raw cleaned CSVs must be supplied locally.

## Architecture

- **`R/` layout**: split into three layers.
  - `R/config.R` — project-level: RNG (`seed = 42`, `L'Ecuyer-CMRG`), saccade RT cutoffs (0.23 to 1.0 s), the asymmetric convergence thresholds (`MAX_RHAT_MU`/`MIN_ESS_MU` + `MAX_RHAT_ALPHA`/`MIN_ESS_ALPHA`; used by BOTH the fit and eval layers), and output dir paths (`OUTPUTS_DIR`, `MODELS_DIR`, `EVAL_DIR`, `MODELS_FIT_DIR`, `MODELS_RECOVERY_DIR`). `CODE_DIR` and `FIT_CONFIG_FILE` resolve against `PAF_REPO_ROOT` (default: cwd); the data and output dirs stay cwd-relative. Sourced (directly or transitively) by every script.
  - `R/utils.R` — `source_root(rel)`, `parse_int_arg`, `parse_str_arg`, `check_valid_string`, `read_top_level`, `find_model_script` (locate a model script by its declared `MODEL_NAME`). Sourced as the FIRST line of every R file via `source(file.path(Sys.getenv("PAF_REPO_ROOT", getwd()), "R", "utils.R"))`.
  - `R/fit/`: fitting code (`fit_cloud.R`, `fit_recovery_cloud.R`, `fit_ppc_cloud.R`, `fit_bf_cloud.R`) + `R/fit/fit_config.R` (the intercept priors `v`/`B`/`A`/`t0` only (effect priors belong to each model), `SIM_RT_WINDOW`, `N_CHAINS = 3`, fit-loop defaults `MAX_TRIES=20`/`STEP_SIZE=200`/`SAVE_EVERY=2`/`EXTENDED_FIT_SAMPLES=3000`, the `default_convergence_criteria()` builder, recovery params, and the `CONSTANTS = c(sv = log(1))` identifiability anchor). The asymmetric convergence thresholds live in `R/config.R` (shared with eval). Model definitions are NOT on `main` (the model1-5 family is archived on the `analysis1` branch); add a new model as a thin script defining `build_model()`/`MODEL_NAME` (see `__tests__/fixtures/test_model.R`).
  - `R/eval/` — evaluation code: `convergence.R` (convergence table + verdict), `goodness_of_fit.R` (GoF/DIC/BPIC/LOO/WAIC), `recovery.R` (parameter-recovery analysis), `ppc.R` (posterior predictive checks), `review_convergence_and_recovery.R` (convergence+recovery synthesis), `examine_model.R` (interactive) + `R/eval/eval_config.R` (incl. `discover_model_names()` and `model_colors()`).
  - `R/helpers/` — cross-cutting helpers used by both fit and eval: `logging.R`, `data.R`, `emc2_api.R` (the `emc_*` EMC2 seam and the shared `check_block_values()` parser).
  - `R/fit/helpers/` — fit-only helpers: `build_model.R`, `fitting.R`, `recovery.R`.
  - `R/eval/helpers/`: eval-only helpers: `convergence.R` (Rhat/ESS extraction + verdict), `recovery.R` (recovery-eval computations), `gof.R` (GoF computations), `ppc.R` (PPC computations), `bf.R` (marginal likelihoods / Bayes-factor table), `model_recovery.R` (model-selection + confusion matrix), `plot.R` (ggplot2 figures), `io.R` (`load_model`, `save_eval_table`, `eval_cache_fresh`, `latest_dated_file`).
  - **Duplicated filenames — driver vs. helper.** Several names appear in two places; the split is always *driver in the layer dir, computations in its `helpers/`*: `R/eval/convergence.R` is the runnable driver (builds the table + verdict, writes `convergence.{rds,csv}`) while `R/eval/helpers/convergence.R` holds the Rhat/ESS extraction it calls; likewise `R/eval/recovery.R` (driver) vs `R/eval/helpers/recovery.R` (computations). `recovery.R` also exists under `R/fit/helpers/` — that one is unrelated (fit-side: `extract_group_params`/`simulate_recovery_data`), not an eval file. When editing, confirm which layer you're in before assuming behavior.
  - Parallelism (`cores_for_chains`, `cores_per_chain`) is auto-detected at runtime by `get_core_args()` in `R/fit/helpers/fitting.R` — no manual core config is needed.
- **Output locations** (from `R/config.R`):
  - `MODELS_FIT_DIR      = "outputs/models/fit"`          — `.rds` files from the unified fit pipeline (`fit_cloud.R` / `fit_to_convergence`), named `YYMMDD_<MODEL_NAME>.rds`, + per-model logs `log_fit_<name>.txt`.
  - `MODELS_RECOVERY_DIR = "outputs/models/fit_recovery"` — `.rds` files from `fit_recovery_cloud.R`.
  - `MODELS_BF_DIR       = "outputs/models/fit_bf"`        - per-fit marginal-likelihood files + logs from `fit_bf_cloud.R` (`R/eval/eval_config.R`).
  - `EVAL_DIR            = "outputs/evaluation"`          — eval outputs (`convergence.{rds,csv}`, GoF tables, recovery analysis under `parameter_recovery/`, PPC under `ppc/`).
  - `LOG_FILE` is **not** in `config.R`; each fit derives its log via `model_log_path()` (e.g. `outputs/models/fit/log_fit_<name>.txt`).
- **Defining a model**: a model is a thin script defining `MODEL_NAME` and `build_model(data, n_chains)`, which delegates to `build_lba_model()` in `R/fit/helpers/build_model.R`. `build_lba_model()` owns all shared boilerplate (`design()`, `prior()`, `make_emc()`); each model passes its `v_formula`, `B_formula`, `sv_formula` (all required; `A_formula` defaults to `A ~ 1`), the prior of every effect it samples via `extra_mu`/`extra_sd` (`fit_config.R` holds only the `v`/`B`/`A`/`t0` intercepts; a sampled parameter without a prior is an error), and optionally `functions =` (the factor closures given to `design()`; default all of `LBA_FUNCTIONS`, pass only those the formulas use to cut `design()` time). Each model script must also declare `STRUCTURAL_UNIDENTIFIABLE_PATTERN`: a single regex for the parameters its design cannot identify (excluded from the "core" recovery statistics), or `NA_character_` if every parameter is identifiable. The recovery eval reads it via `model_unidentifiable_pattern()` (`R/eval/helpers/recovery.R`), which finds the script by its declared `MODEL_NAME` via `find_model_script()` (`R/utils.R`; any file name, but names must be unique among the `*.R` files directly in `MODEL_SCRIPT_DIR`, default `R/fit/`, pre-settable before sourcing the driver) and reads the declaration by parsing the script WITHOUT executing it: it must be a top-level assignment (`<-` or `=`) with a self-contained right-hand side (a literal or base-R expression); the pattern must also be non-empty, valid, and must not match every parameter. A missing or duplicated `MODEL_NAME`, missing declaration, non-character value, invalid regex, or a non-NA pattern matching none of the model's parameters is a fatal error (no default, not downgraded by `ALLOW_PARTIAL_RECOVERY`). `__tests__/fixtures/test_model.R` is a minimal template; the archived `model1`–`model5` (branch `analysis1`) are fuller examples.
  - **Per-model data subset**: a script may declare a top-level `MODEL_DATA_ARGS <- list(...)` of extra `load_data()` arguments (e.g. `list(difficulties = c("EASY", "DIFFICULT"))`), read WITHOUT executing the script by `model_data_args()` (`R/helpers/data.R`, same contract as `STRUCTURAL_UNIDENTIFIABLE_PATTERN`; absent = `list()`). Names must be formals of `load_data()` and may not be `data_dir`/`min_rt`/`max_rt`/`allow_target_repeats` (the runners take those from `R/config.R`); otherwise fatal. Every runner loads a model's data via `load_model_data(<script>)`: `fit_cloud.R` (`--model-script`), `fit_recovery_cloud.R` and `fit_ppc_cloud.R` (script found by the fit's model name via `find_model_script()`), and `R/eval/ppc.R` (per model, one load per distinct subset). A recovery refit model (`--fit-model-script`) must declare the same `MODEL_DATA_ARGS` as the generating model.
- **Unified fitting** — `fit_to_convergence(emc, convergence_criteria, max_tries, batch_size, save_every=NULL, post_save_hook=NULL, save_path=NULL, ...)` in `R/fit/helpers/fitting.R` is the single entry point (replaces the retired `fit_initial` + `fit_extend_*`):
  - Takes an EMC2 object (not a path). A **fresh** (unfitted) model is warmed up via `EMC2::fit()` (preburn→burn→adapt→initial sample batch); a **pre-fitted** model skips straight to the extension loop. Detection is by the sample-stage iteration count (`.sample_iters()`).
  - The loop adds `batch_size` sampling iters per try (via `run_emc(stage="sample")`) until `convergence_criteria` is met or `max_tries` is exhausted. Convergence = every gated group meets its Rhat/ESS thresholds AND the sample-stage count reaches `num_samples`.
  - `convergence_criteria` is a list: `num_samples` (sample-stage floor) + per-group `list(max_rhat=, min_ess=)` for any of `mu`/`Sigma2`/`alpha`/`correlation`. **Omitted groups are descriptive-only (not gated)** — `default_convergence_criteria()` gates `mu`+`alpha`. Generic check via `check_convergence()`.
  - `save_path`/`save_every` control checkpointing; `post_save_hook(rds_path, log_path)` runs after each save (cloud S3/GCS sync). Inputs are validated up front (`.validate_convergence_criteria()`, `.validate_fit_args()`): reachability (`existing + batch_size*max_tries >= num_samples`), `1 <= save_every <= max_tries`, etc.
  - `fit_cloud.R` is the thin single-model runner (build-fresh via `--model-script` OR `--resume <rds>`) that supplies the cloud hook; `scripts/run_fit.sh` wraps it on a VM.
- **Factor level orderings**: `R/helpers/data.R` is the single source of truth for the canonical level orderings, encoded through closure functions (`StimulusAtLoc`, `TargetAtLoc`, `CueAtLoc`, `PrevTargetAtLoc`, `SearchDifficulty`) that EMC2's `design()` calls. (The original Python `enum_types.py` definitions are preserved on the `archive/legacy-python` branch but are no longer authoritative.)
- **Latest-version lookup**: `R/eval/helpers/io.R` `load_model()` parses the `YYMMDD_` prefix and always returns the most recent `.rds` for a given model name. `latest_dated_file()` stops with "Ambiguous latest file" if several files share the latest date, rather than picking by directory order.
- **Eval driver knobs (all pre-settable before sourcing a driver)**: `MODEL_NAMES` (every eval driver uses it if set instead of `discover_model_names()`, and `check_model_names()` fails clearly if a name has no fit; this is how to run a driver on a model subset), `MODEL_EXCLUDE_PATTERN` (regex of names `discover_model_names()` drops; default `NA_character_` = none; an explicit `MODEL_NAMES` may still name an excluded model), and the output locations `BF_DIR` (Bayes-factor table + cache), `GOF_DIR` (DIC/BPIC table, default `EVAL_DIR`) and `LOO_DIR` (LOO tables + cache), so a separate comparison (e.g. a sensitivity-fit subset) writes elsewhere and never overwrites the main tables; the cache path, and hence the cache, follows. `convergence.R`, `recovery.R`, `ppc.R` and `model_recovery.R` write to fixed dirs (only the model subset is configurable). The PPC figures' default x variable is `ppc_x_var()`: the first `PPC_GROUP_VARS` entry other than `experiment` (`cue_size` by default). Model names in file-matching regexes always go through `regex_escape()`.
- **Eval caching**: `eval_cache_fresh(cache_path, input_paths, cache_key)` reuses a cached table only if it is newer than every input file (`newer_than_inputs()`, mtime) AND its stored `cache_key` matches. Keys include the model files used, the convergence/GoF thresholds, and the EMC2 (and, for LOO, `loo`) versions, so a model-set, threshold or EMC2-version change invalidates the cache.
- **EMC2 version stamping**: saved fits carry `attr(, "emc2_version")` (current) and `attr(, "emc2_version_history")` (ordered unique versions it was saved under), set by `stamp_emc2_version()` in `R/fit/helpers/fitting.R`; each CLI run also logs the EMC2 version. `EMC2::run_emc()` strips custom attributes, so `fit_to_convergence()` remembers the incoming history and restores it before every save.
- **CLI exit codes**: `fit_cloud.R`, `fit_recovery_cloud.R` and `fit_ppc_cloud.R` exit with status 1 on error. `--resume` validates the loaded object (`.validate_resume_model()`: must be an EMC2 object with sample-stage iterations) and errors if the file is missing. The recovery CLI finds the model script by its declared `MODEL_NAME` (the fit file's model name) via `find_model_script()`, so the script may have any file name but must live in `R/fit/` (checked up front, before anything is computed or written).

## Analysis workflow

The new analysis (new model family) is being set up; the step-by-step plan is a **skeleton** in `README.md` ("Analysis plan") pending the new model specs. Steps marked `X.9` are **stop-and-review checkpoints**: surface diagnostics and prompt a discussion (PI where noted) rather than auto-proceeding. Do not pre-decide outcomes at these checkpoints.

The **completed** `model1`–`model5` analysis (through step 4.9: convergence, recovery, GoF, PPC) is archived on branch `analysis1` (tag `analysis1-v1.0`); consult it for the prior 16-step plan and findings.

**Baseline tags**: `analysis1-v1.0` marks the archived model1-5 world; `unified-pipeline-v1.0` marks the earlier unified-pipeline `main` baseline (the first state with the unified pipeline CI-green across all tiers (L1 + L2 build/recovery + L3 smoke A/B/C/D) on real EMC2); **`v1.2`** marks the current `main` baseline, the clean-slate generic pipeline (no model definitions, generic eval knobs), CI-green on all tiers on 2026-11-24. Revert/branch from any of them with `git switch -c <name> <tag>`.

**Asymmetric convergence target** (production default, encoded in `default_convergence_criteria()` reading `R/config.R`):

| Block | Rhat | ESS bulk | Notes |
|---|---|---|---|
| `$mu` | < 1.05 | > 500 | Population params reported with CIs; tighter Rhat than EMC2 default. |
| `$alpha` | < 1.1 | > 400 | EMC2-default-aligned; subject-level params feed OOD simulation. |
| `$sigma2` | descriptive only | descriptive only | Omitted from `convergence_criteria` => not gated; report descriptively. |
| `$correlation` | descriptive only | descriptive only | Routinely non-convergent in hierarchical LBA; report as known limitation. |

`fit_to_convergence()` gates only the groups present in `convergence_criteria`, evaluated by `check_convergence()` in `R/fit/helpers/fitting.R`.

**No forced single winner**: GoF and OOD rankings are reported jointly. The analysis may legitimately conclude with co-winners or with different "best" models for different criteria.

## Critical gotchas

- **Wrong cwd silently fails** on the first `source("R/config.R")`. Always run from repo root.
- **Check fit logs, not stdout**: `fit_cloud.R` wraps fits in `tryCatch`; `outputs/models/fit/log_fit_<name>.txt` is authoritative for run status.
- **`CONSTANTS = c(sv = log(1))`** in `R/fit/fit_config.R` is the LBA **identifiability anchor** — never remove or alter it.
- **NEVER call `EMC2::update2version()` on these fits**: it targets pre-3.2.0 objects and truncates `attr(dadm, "expand")` to ~1/4 of trials. Fits from 3.4.1 work under 3.5.0 unchanged.
- **Local R library**: rely on `R_LIBS_USER` (`$HOME/R_library/4.5`); never add `.libPaths(file.path(Sys.getenv("USERPROFILE"), "R", "library"))` to test or script files. Eval/build/checks can run locally; heavy MCMC belongs on AWS Batch.
- **L3 Smoke C on Windows**: EMC2 PSOCK worker sockets intermittently fail with `"creation of server socket failed"`; treat local socket errors on Smoke C as this Windows flake (Linux CI forks cleanly).
- **`docs/` and `_deckbuild/` are LOCAL-ONLY and must NEVER be git-tracked or pushed** (gitignored). Do not `git add`, commit, or un-ignore them even if asked to "merge into main" without explicit confirmation. Save user-facing reports/decks under the **main checkout's** `docs/` (`<main-checkout>/docs/`, not a worktree).
- **Deep reference**: before changing EMC2 wrappers, GoF/LOO/BF/PPC/model-recovery drivers, caching, or Batch scripts, read `.agents/references/pipeline-details.md` (covers EMC2 3.5.0 object shapes, `n_nonfinite_*` gates, MLL md5/rep validation, `SIM_RT_WINDOW` truncation, `true_alpha` provenance, and `EMC2::design()` cost).

## PAF cloud wrapper policy (AWS Batch, `us-east-1`)

This project defines an explicit, gated exception to the global no-AWS rule:

- **Wrapper-only access**: Agents reach AWS **only** through `scripts/paf-aws.ps1` (R driver `R/cloud/paf_aws.R`, SSO profile `paf-agent`, gated by `.agents/hooks/paf-aws-gate.ps1`). Never run raw `aws` CLI, AWS SDK calls (`boto3`, `paws`, `aws.s3`, etc.), or `aws sso login` yourself, in commands or in scripts, and never read `~/.aws` credentials/configs, SSO caches, or `AWS_*` variables. If the wrapper reports an expired SSO session, ask the user to run `aws sso login --profile paf-agent`. For any admin or non-wrapper AWS task, write the change/commands and let the user apply them (in AWS CloudShell).
- **Subcommand approvals**: Read-only subcommands (`whoami`, `plan`, `status`, `logs`, `cost`, `sync`) run without approval when invoked alone on one line. Mutating subcommands (`launch`, `terminate`, `promote`) require the user's explicit approval in chat, per action, of the printed plan (jobs, instance type, spot or on-demand, count, estimated cost and wall time, teardown rule). Spot (`paf-spot`, `c6a.4xlarge`) is the default; propose `paf-ondemand` only for long runs. Never raise caps, timeouts, or budgets yourself.
- **Wrapper & pin integrity**: Do not edit the wrapper (`scripts/paf-aws.ps1`, `R/cloud/`) and use it in the same task; any wrapper change requires user review and re-pinning (`.paf-aws/paf-aws.sha256`) first. Agents must never edit `.agents/hooks/`, `.agents/hooks.json`, `.claude/settings.json`, or `.paf-aws/paf-aws.sha256`.
- **Polling & PowerShell JSON args**: While Batch jobs run, check `status` at most every 20–30 minutes (`status` is free; `cost` calls Cost Explorer and costs money, so use sparingly). In PowerShell, never pass inline JSON strings on the command line; write JSON with `-Encoding ascii` (no UTF-8 BOM) and pass via `file://`.
