# PAF Pipeline Reference Details

On-demand technical reference supplementing root `AGENTS.md`. Consult it when modifying EMC2 integration (`R/helpers/emc2_api.R`), evaluation drivers (`R/eval/`), fixtures (`__tests__/fixtures/`), CI workflows (`.github/`), or Batch scripts (`scripts/`, `infra/`). The directory map is `guides/repo-layout.md`; usage is in `guides/pipeline.md`; the time-base statement is in the README.

---

## 1. Complete File Catalog

Project-level:
- `R/config.R`: RNG (`seed = 42`, `L'Ecuyer-CMRG`), time bases and RT bounds (`CUE_SEARCH_SOA`, `LATE_SACCADE_MIN_CUE`, `RT_MAX_SEARCH`, `SEARCH_LOCKED_WINDOW`; see README, "Time bases"), asymmetric convergence thresholds (`MAX_RHAT_MU`/`MIN_ESS_MU` + `MAX_RHAT_ALPHA`/`MIN_ESS_ALPHA`), paths (`OUTPUTS_DIR`, `MODELS_*_DIR`, `EVAL_DIR`, `DATA_DIR`). `CODE_DIR` and `FIT_CONFIG_FILE` resolve against `PAF_REPO_ROOT` (default: cwd); data and output dirs stay cwd-relative.
- `R/utils.R`: `source_root()`, `parse_int_arg`, `parse_str_arg`, `check_valid_string`, `read_top_level`, `find_model_script` (locate a model script by its declared `MODEL_NAME`). Sourced as the FIRST line of every R file via `source(file.path(Sys.getenv("PAF_REPO_ROOT", getwd()), "R", "utils.R"))`.
- `R/helpers/logging.R`: timestamped logging, error reporting, config serialisation.
- `R/helpers/data.R`: entry point `load_data()` reads raw CSVs end-to-end; `filter_data(min_cue_rt, max_rt)` for custom bounds on an already-loaded tibble (`min_cue_rt` on `cue_rt`, `max_rt` on `rt`; 16 columns); `model_data_args()` / `load_model_data()` (per-model `MODEL_DATA_ARGS`); `.encode_factors()` (canonical factor encoding, shared with test fixtures); EMC2 factor closures (`StimulusAtLoc`, `TargetAtLoc`, `CueAtLoc`, `PrevTargetAtLoc`, `SearchDifficulty`).
- `R/helpers/emc2_api.R`: thin `emc_*` wrappers (`emc_fit`, `emc_run`, `emc_check`, `emc_get_pars`, `emc_make_data`, `emc_design`, `emc_compare`, `emc_recovery`, `emc_bridge_sampling`, `emc_version`, ...), each a plain `EMC2::<fn>(...)`, plus `check_block_values()`, the single parser of `check()` blocks (Rhat/ESS) shared by the fit gate and eval convergence table. (Per-trial log-likelihood extraction in `R/eval/helpers/gof.R` still reaches into an unexported EMC2 function and is covered at L2.)

Fitting (`R/fit/`):
- `R/fit/fit_config.R`: intercept priors (`v`/`B`/`A`/`t0`), `SIM_RT_WINDOW`, `N_CHAINS = 3`, fit-loop defaults (`MAX_TRIES=20`, `STEP_SIZE=200`, `SAVE_EVERY=2`, `EXTENDED_FIT_SAMPLES=3000`), `default_convergence_criteria()`, recovery params, `CONSTANTS = c(sv = log(1))`.
- `R/fit/fit_cloud.R`: unified single-model runner: build-fresh (`--model-script`) OR resume (`--resume <rds>`); supplies the S3/GCS cloud hook (called by `scripts/run_fit.sh`).
- `R/fit/fit_recovery_cloud.R`: cloud single-sim parameter/model recovery via `fit_to_convergence()` (called by `scripts/run_recovery.sh`).
- `R/fit/fit_ppc_cloud.R`: cloud posterior predictive simulation (called by `scripts/run_ppc.sh`).
- `R/fit/fit_bf_cloud.R`: cloud bridge-sampling MLL of one fit (called by `scripts/run_bf.sh`).
- `R/fit/helpers/build_model.R`: `build_lba_model()` factory; sources `fit_config.R` and `R/helpers/data.R`.
- `R/fit/helpers/fitting.R`: `get_core_args` (auto-detects `cores_for_chains` / `cores_per_chain`; no manual core config), `save_model`, `check_convergence`, `fit_to_convergence`, `model_log_path`, `stamp_emc2_version`, validators, `run_summary_diagnostics` + `finish_run` (RUN SUMMARY block, then log-only upload); sources `build_model.R`.
  - **Fit log contract:** `fit_cloud.R` never truncates `log_fit_<name>.txt`. `write_run_header()` (`R/helpers/logging.R`) appends `===== RUN START <UTC> =====` + `key: value` lines (model, mode, job from `AWS_BATCH_JOB_ID` else `local`, attempt from `AWS_BATCH_JOB_ATTEMPT` else 1, `PAF_GIT_SHA` else NA, profile, criteria, fit-loop settings). On any normal end (converged, max_tries exhausted, caught error) `finish_run()` appends `format_run_summary()` (`===== RUN SUMMARY ... END SUMMARY =====`: status, runs_in_log, this_run, sample_iters_total, mu/alpha/sigma2/correlation Rhat/ESS with targets or "(descriptive)", worst_mu_params, output) BEFORE calling the hook with `rds_path = NULL` (log-only upload). SIGTERM writes no summary (the signal of an interrupted run). `scripts/run_fit.sh --resume` first downloads `results/fit/log_fit_<model><suffix>.txt` (best effort) so a retry appends to the S3 copy; a fresh `--model-script` run starts a new log.
- `R/fit/helpers/recovery.R`: `extract_group_params`, `extract_design`, `simulate_recovery_data`, `truncate_to_window`; sources `fitting.R`.

Evaluation (`R/eval/`):
- `R/eval/eval_config.R`: eval params, `RECOVERY_EVAL_DIR`, `MODELS_BF_DIR`, `discover_model_names()`, `model_colors()`, `PPC_GROUP_VARS`, GoF/PPC thresholds.
- `R/eval/convergence.R` + `R/eval/helpers/convergence.R`: convergence table + verdict (`convergence.{rds,csv}`).
- `R/eval/goodness_of_fit.R` + `R/eval/helpers/gof.R`: GoF/model comparison (DIC/BPIC/LOO/WAIC).
- `R/eval/bayes_factors.R` + `R/eval/helpers/bf.R`: marginal likelihoods + log Bayes factors (bridge sampling).
- `R/eval/model_recovery.R` + `R/eval/helpers/model_recovery.R`: model recovery confusion matrix (generating x selected).
- `R/eval/recovery.R` + `R/eval/helpers/recovery.R`: parameter recovery (population table, subject scatter, z-score/contraction, `model_unidentifiable_pattern()`).
- `R/eval/ppc.R` + `R/eval/helpers/ppc.R`: posterior predictive checks (per-subject KS + theory contrasts).
- `R/eval/review_convergence_and_recovery.R`: convergence + recovery synthesis.
- `R/eval/examine_model.R`: interactive single-fit inspection.
- `R/eval/helpers/plot.R`: ggplot2 figure builders + `save_ggplot_png()` (PNG export via `ragg`).
- `R/eval/helpers/io.R`: `latest_dated_file()` (errors on same-date tie), `model_rds_pattern()` / `model_name_from_rds()` (`YYMMDD_<name>[_extended].rds`), `recovery_stem()`, `load_model()`, `save_eval_table()`, `newer_than_inputs()`, `eval_cache_fresh()`, `regex_escape()`.

Scripts, Cloud, Tests, and CI:
- `scripts/paf-aws.ps1` + `R/cloud/`: agent-facing AWS Batch wrapper (gated by `.agents/hooks/paf-aws-gate.ps1`).
- `scripts/helpers.sh`, `scripts/batch_entrypoint.sh`, `scripts/run_{fit,recovery,ppc,bf}.sh`, `scripts/vm_setup.sh`: Linux cloud execution scripts.
- `infra/`: admin-applied cloud setup (`cloudformation/paf-guardrails.yaml`, `cloudformation/paf-batch.yaml`, `iam/`, `docker/`, `agent-rules/`, `README.md`).
- `__tests__/run_tests.R`: test entry point (`TEST_LEVEL` = 1/2/3).
- `__tests__/fixtures/`: `sample_data.csv` (120 rows, 16 cols; `generate_fixture.R`), `test_model.R` (synthetic LBA template; `TEST_MODEL_PRIOR_MU`/`TEST_MODEL_PRIOR_SD` must not change without regenerating fitted fixtures), `common.R` (`local_mocks()`, mock EMC2 objects, `SMOKE_STOP_CRITERIA`/`TRIVIAL_CC`), `test_model_fitted.rds` (EMC2 3.5.0 fit; `generate_fitted_fixture.R`), `test_model_fitted_3.4.1.rds` (legacy 3.4.1 fit proving unmigrated compatibility).
- `.github/workflows/{test,build,smoke}.yml` + `.github/r-deps-level{1,2}.txt` (plus `image.yml`, which builds the Batch image): L1 per-push/PR, L2 nightly (03:00 UTC), L3 weekly (Sun 04:00 UTC). Note: GitHub disables scheduled workflows after 60 days of inactivity (`gh workflow enable <file>.yml`); `use-public-rspm: true` serves Linux binaries.

---

## 2. EMC2 3.5.0 Object Shapes & API Contracts

Reference docs: https://r-packages.io/packages/EMC2 and https://www.rdocumentation.org/packages/EMC2/versions/3.3.0 (mirror is 3.3.0; pipeline is verified on **3.5.0**, and 3.4.1 fits also work unchanged).

- **NEVER call `EMC2::update2version()` on these fits.** It targets pre-3.2.0 objects and truncates `attr(dadm, "expand")`, leaving the likelihood covering only ~1/4 of trials.
- **Confirmed object shapes (3.4.1 & 3.5.0):**
  - `check()` returns per-block `chk[[g]][[g]]` as a 2-row matrix (row 1 Rhat, row 2 ESS), with `chk$alpha` a per-subject list of such matrices.
  - `get_pars(selection = "mu")` returns an `mcmc.list`.
  - `get_pars(selection = "alpha", return_mcmc = TRUE)` is **parameter-keyed** (list of length `n_pars`, each `[samples x subjects]`).
  - `model[[1]]$prior$theta_mu_var` holds the population-mean prior covariance (`sqrt(diag(.))` = prior SDs).
  - `recovery()` returns a per-parameter list with `$stats` (pearson/spearman/rmse/coverage) and `$quantiles`.
- **EMC2 3.5.0 changes handled by the codebase:**
  - `recovery()` has NO `do_plot` argument (always plots; `emc_recovery()` in `R/helpers/emc2_api.R` suppresses plotting with a null device).
  - Unexported `get_pars_matrix` became `get_pars_matrix_oo` (`.emc2_pars_matrix_fn()` in `R/eval/helpers/gof.R` resolves whichever exists).
  - `compare()` gained a `type` argument defaulting to `"conditional"` (pipeline always passes `type` explicitly).
  - EMC2 has no LOO/WAIC; `R/eval/helpers/gof.R` computes them via the `loo` package.
- **EMC2 version stamping:** `stamp_emc2_version()` (`R/fit/helpers/fitting.R`) sets `attr(, "emc2_version")` and `attr(, "emc2_version_history")`. Because `EMC2::run_emc()` strips custom attributes, `fit_to_convergence()` preserves and restores incoming history on every save.
- **Why `EMC2::design()` is slow (~5 min/build):** Dominated by evaluating custom `functions` closures (`SearchDifficulty`, `StimulusAtLoc`, `CueAtLoc`, `PrevTargetAtLoc`) over EMC2's design grid, independent of row count. Consequently, L2 builds `test_model` **once** (`test_recovery_build.R`), reuses `test_model_fitted.rds` everywhere else, and runs nightly rather than per-push. Pass only the `functions =` closures used by a model's formulas to cut `design()` time.

---

## 3. Evaluation, Simulation & CLI Contracts

- **Eval driver knobs (pre-settable before `source()`):**
  - `MODEL_NAMES` (overrides `discover_model_names()`; `check_model_names()` errors if a fit is missing).
  - `MODEL_EXCLUDE_PATTERN` (regex dropped by `discover_model_names()`; default `NA_character_`; explicit `MODEL_NAMES` still works).
  - Output overrides: `BF_DIR`, `GOF_DIR` (default `EVAL_DIR`), `LOO_DIR` (cache path follows automatically so subset comparisons never clobber main tables). `convergence.R`, `recovery.R`, `ppc.R`, and `model_recovery.R` write to fixed dirs.
  - Model names in file-matching regexes must always pass through `regex_escape()`.
- **Eval caching:** `eval_cache_fresh(cache_path, input_paths, cache_key)` reuses a cache only when newer than all inputs (`newer_than_inputs()`, mtime) AND `cache_key` matches (model files + thresholds + `EMC2` version + `loo` version for LOO).
- **Convergence:** Non-finite or missing Rhat/ESS never passes the gate or verdict (tracked via `n_nonfinite_rhat`, `n_nonfinite_ess`; descriptive groups read `NA`).
- **GoF (`R/eval/goodness_of_fit.R`):** Wide DIC/BPIC table with `_conditional` and `_joint` suffixes. `mean_LL_joint` includes group-level density (not a pure data LL). EMC2 3.4.1 `IC()` had a min/max bug (issue 155), so 3.4.1 caches are incomparable on `minD` columns. LOO uses `r_eff` and per-chain draw striding; pairwise comparison requires identical subjects and trial counts and skips when `< 2` models exist.
- **Parameter recovery (`R/eval/recovery.R`):** Writes subject tables (`coverage95` in 0–100%) and `recovery_emc2_stats` (`pearson`, `spearman`, `rmse`, `coverage` in 0–100%). Set `ALLOW_PARTIAL_RECOVERY <- TRUE` (or `ALLOW_PARTIAL_PPC <- TRUE` for `ppc.R`) before sourcing to allow partial runs on missing/unreadable inputs.
- **PPC (`R/eval/ppc.R`):** Per-subject KS test with FDR threshold `PPC_KS_ALPHA`. Simulated RTs (recovery & PPC) are untruncated unless `SIM_RT_WINDOW <- c(min, max)` (inclusive, seconds) is set in `fit_config.R` (`truncate_to_window()` logs dropped fractions; `true_alpha` is saved pre-truncation; likelihood stays untruncated; recorded in `attr(, "rt_window")` and `true_alpha` `provenance`). Condition cells are `PPC_GROUP_VARS` (`experiment`, `cue_size`, `search_difficulty` by default); default figure x-axis is `ppc_x_var()` (`cue_size`). Missing model script in `ppc.R` is always fatal.
- **Bayes factors (`R/eval/bayes_factors.R`, `R/eval/helpers/bf.R`):** Bridge-sampling log MLL via `emc_bridge_sampling()`, stored per fit at `outputs/models/fit_bf/YYMMDD_<stem>_mll.rds` (`model, fit_file, fit_md5, emc2_version, reps, seed, mll, n_split_warnings`). `read_mll()` requires matching `fit_file`, `fit_md5`, and `reps >= BF_REPS`. `get_mll()` stops with `mll_status()` reason unless `ALLOW_LOCAL_MLL <- TRUE`. `compute_mll()` muffles and counts EMC2's split-estimate warnings (`n_split_warnings`). Writes `outputs/evaluation/bayes_factors/bayes_factors.{rds,csv}` (`BF_REPS`, `BF_REFERENCE`).
- **Model recovery (`R/eval/model_recovery.R`):** `fit_recovery_cloud.R --fit-model-script <path>` refits simulated data with another candidate model (must share identical `MODEL_DATA_ARGS`). `recovery_stem()` names cross-fits `<gen>_recovery_sim<N>_fit_<MODEL_NAME>` so same-model `recovery.R` ignores them. `model_recovery.R` selects max-median-MLL (`select_by_mll()`: `margin` vs. `spread`), verifies candidate groups share identical `true_alpha` + `provenance` (`data_fingerprint()` = nrow + md5; mismatch/missing is fatal unless `ALLOW_PARTIAL_MODEL_RECOVERY <- TRUE`), and writes `model_recovery_{mll,selection,confusion}.{rds,csv}` + `model_recovery_confusion.png` (`N_SIMS = 3` default).
- **CLI exit codes:** `fit_cloud.R`, `fit_recovery_cloud.R`, `fit_ppc_cloud.R`, and `fit_bf_cloud.R` exit status 1 on error; `--resume` validates an EMC2 object with sample-stage iterations (`.validate_resume_model()`).

---

## 4. AWS Batch Infrastructure & S3 Layout (`us-east-1`)

See `infra/README.md` for admin CloudShell setup.

- **Batch stack (`infra/cloudformation/paf-batch.yaml`):** Queues `paf-spot` (default, max 64 vCPU = 4 x `c6a.4xlarge`, ~\$0.30/hr spot) and `paf-ondemand` (max 16 vCPU, approval only; smoke: `c5.xlarge`, 4 vCPU, ~\$0.17/hr); job definition `paf-job` (`ghcr.io/jonnir1/paf-r` pinned by digest, clones repo at pinned SHA and runs `scripts/batch_entrypoint.sh` -> `scripts/run_*.sh`). Scales to zero; retries on spot reclaim (resumes S3 checkpoint); 48 h timeout; reaper Lambda terminates >48 h jobs and >7 d instances; keyless (`paf-batch-job-role` S3 prefix get/put only, no deletes; `paf-batch-instance-role` ECS+SSM; `paf-batch-sg` HTTPS egress only; IMDSv2 hop 1).
- **Guardrails (`infra/cloudformation/paf-guardrails.yaml`):** CloudTrail `paf-audit`, monthly budget `paf-monthly` (\$50 default, alerts at 50/80/100%, 100% kill-switch Lambda disables queues/CEs and terminates jobs). Run ledger in `s3://jon-nir/paf-models/ledger/`, mirrored locally to gitignored `.paf-aws/ledger.jsonl`.
- **Legacy manual EC2 fallback (`scripts/aws_cookbook.md`):** SG `paf-sg`, profile `paf-ec2-profile` (`paf-ec2-role`), Ubuntu 22.04 AMI `ami-00403f401ee6a4b98` (`paf-cli` IAM user retired).
- **S3 layout (`BUCKET=jon-nir/paf-models` -> `s3://jon-nir/paf-models/`):**
  ```
  inputs/
    data/exp{1,2}/Exp{1,2}_clean.csv   <- raw inputs to load_data()
    fit/YYMMDD_<name>.rds              <- saved fits (resume, recovery, ppc, bf inputs)
  results/
    fit/ | recovery/ | ppc/ | bf/ | smoke/ | logs/
  ledger/                              <- wrapper event ledger
  archive/analysis1/                   <- frozen model1-5 fits, evaluation and docs (see its README.md, manifest.csv)
  ```
  Agents may write only `inputs/fit/` (`promote`) and `ledger/`; Batch jobs write `results/`.
- **Wrapper subcommand details (`R/cloud/paf_aws.R`):** `status` logs one `finished` ledger event per terminal job, costing every Batch attempt (`attempts[]`, instance overhead per attempt; event has `n_attempts`, `attempt_hours`, `runtime_hours` = summed attempt hours, which is also what the wall-time median uses). `logs <job-id> [--tail N] [--attempt K]` shows the last attempt by default and prints a header listing all attempts (K is 1-based). `promote [--include-sensitivity] [--replace-newer]` copies the latest fit per model to `inputs/fit/` and never overwrites by default: a same-name copy whose `results/fit/` source has a strictly newer S3 `LastModified` is reported as `stale` (with both times). With `--replace-newer` it is replaced (`replaced`, a `promote_replaced` ledger event written right after each copy), unless the model has a launched `fit`/`resume` job with no `finished` event; the model is read from the plan file's args (`--resume <file>` name or the `--model-script`'s `MODEL_NAME` in the current checkout), and a job that cannot be resolved blocks all replacements (`blocked`; run `status` first). Needs only PutObject, no delete. `ls [prefix] [--recursive]` prints key, size and `LastModified` under `s3://jon-nir/paf-models/` (prefix matched like `aws s3 ls`, so end a folder with `/`; one level by default via `--delimiter /`, sub-folders shown as `DIR`; the root is listed as `paf-models/`, never the bare prefix, which would also match sibling prefixes). `get <key>` downloads one object into the main checkout: a key under a `sync` kind's prefix lands in that kind's folder (e.g. `results/fit/x.rds` -> `outputs/models/fit/x.rds`, so a later `sync` sees it), any other key under `outputs/s3/<key>`; an existing file is never overwritten (reported, exit 0). Both accept `results/fit/`, `paf-models/results/fit/` or `s3://jon-nir/paf-models/results/fit/`, and refuse any other bucket or prefix and any segment outside `CLOUD_ARG_TOKEN_REGEX` or equal to `.`/`..` before any AWS call (`s3_project_key()` in `R/cloud/helpers/sync.R`). IAM: `ListPafPrefix` (`s3:ListBucket` on `jon-nir`, `s3:prefix` `paf-models/*`) and `ReadPafPrefix` (`s3:GetObject` on `jon-nir/paf-models/*`). Ledger S3 mirror keys include the job id or file name and a counter, so same-second events do not collide.

---

## 5. Archived Code (`archive/legacy-python`)

Frozen pre-cleanup snapshot (`07a726c`, pushed to `origin`); **never** import or pattern-match from it (`git checkout archive/legacy-python -- <path>` to inspect):
- `__exploratory/__do_not_use/`: old raw loaders & ad-hoc notebooks.
- `__exploratory/LATER/`: LATER-model notebooks (`check_assumptions.ipynb`, `pooled_results.ipynb`).
- `__exploratory/hssm_models/`: PyMC/HSSM LBA models (superseded by `R::EMC2`).
- `enum_types.py`, `load_data.py`, `playground.py`: legacy Python data pipeline (superseded by `R/helpers/data.R`).
