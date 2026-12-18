# Running the pipeline

All commands run from the repo root, with `R_LIBS_USER` set to the user library (see the README quick start). Technical contracts (EMC2 object shapes, cache keys, MLL validation, CLI exit codes, S3 layout) are in [`.agents/references/pipeline-details.md`](../.agents/references/pipeline-details.md).

## Fitting

`fit_to_convergence()` (`R/fit/helpers/fitting.R`) fits any EMC2 object to convergence: a freshly built (unfitted) model is warmed up and sampled, a previously fitted one resumes sampling. It is driven by a `convergence_criteria` list: a `num_samples` floor (sample-stage iterations per chain) plus a per-group `list(max_rhat =, min_ess =)` for any of `mu` / `Sigma2` / `alpha` / `correlation`. Groups you omit are descriptive-only (not gated); `default_convergence_criteria()` gates `mu` and `alpha` with the thresholds in `R/config.R`.

```r
# Local, interactive
source("R/fit/helpers/fitting.R")     # transitively loads build_model + config
source("R/fit/mymodel.R")             # defines build_model() + MODEL_NAME
data <- load_data(min_cue_rt = LATE_SACCADE_MIN_CUE, max_rt = RT_MAX_SEARCH,
                  allow_target_repeats = ALLOW_TARGET_REPEAT)
res <- fit_to_convergence(
  build_model(data, n_chains = N_CHAINS),
  convergence_criteria = default_convergence_criteria(),
  max_tries  = MAX_TRIES,
  batch_size = STEP_SIZE,
  save_path  = file.path(MODELS_FIT_DIR, "260618_mymodel.rds"),
  save_every = 2                      # checkpoint cadence (NULL = end only)
)
```

```bash
# Cloud VM (one model per VM; syncs each checkpoint to S3/GCS)
./scripts/run_fit.sh --model-script R/fit/mymodel.R     # build fresh + fit to convergence
./scripts/run_fit.sh --resume 260618_mymodel.rds        # resume a saved fit
```

Agents run cloud jobs through the AWS Batch wrapper instead (`scripts/paf-aws.ps1`, policy in `AGENTS.md`; manual EC2 fallback in `scripts/aws_cookbook.md`).

## Simulation (recovery and PPC)

`fit_recovery_cloud.R` and `fit_ppc_cloud.R` truncate their simulated RTs to `SIM_RT_WINDOW` (`fit_config.R`; `NULL` = untruncated, otherwise `c(min, max)` in seconds, inclusive like `filter_data()`) and log the dropped fraction overall and per subject. Only the simulated data are truncated; the likelihood stays the untruncated LBA. An analysis that truncates sets `SIM_RT_WINDOW <- SEARCH_LOCKED_WINDOW`.

## Bayes factors and model recovery

```bash
./scripts/run_bf.sh 260618_mymodel.rds                  # bridge-sampling log marginal likelihood (MLL) of one fit
./scripts/run_recovery.sh 260618_mymodel.rds 1 --fit-model-script R/fit/other.R   # refit simulated data with another model
```

`R/eval/bayes_factors.R` tabulates each model's MLL (`BF_REPS` repetitions) and its log Bayes factor against a reference model, with the spread across repetitions. It prefers the MLL files that `run_bf.sh` wrote to `outputs/models/fit_bf/` and computes locally (slow, needs `ALLOW_LOCAL_MLL <- TRUE`) only for missing ones.

For model recovery, `--fit-model-script` refits the data simulated from one model with another. Cross-fit outputs are named `<gen>_recovery_sim<N>_fit_<fitted model>`; same-model files keep `<gen>_recovery_sim<N>`, which is all `R/eval/recovery.R` reads. `R/eval/model_recovery.R` selects, per generating model and simulation, the fitted model with the highest MLL and writes the generating x selected confusion matrix and a heatmap.

## Evaluation

```r
source("R/eval/convergence.R")                     # convergence table + verdict
source("R/eval/goodness_of_fit.R")                 # GoF/model comparison (DIC/BPIC/LOO/WAIC)
source("R/eval/bayes_factors.R")                   # marginal likelihoods + log Bayes factors
source("R/eval/model_recovery.R")                  # generating x selected confusion matrix
source("R/eval/recovery.R")                        # parameter-recovery analysis (after cloud runs)
source("R/eval/ppc.R")                             # posterior predictive checks
source("R/eval/review_convergence_and_recovery.R") # convergence + recovery synthesis
source("R/eval/examine_model.R")                   # inspect a single model
```

Eval drivers discover the active model set from `MODELS_FIT_DIR` (`discover_model_names()`), with no hardcoded model list. The PPC condition cells are the combinations of `PPC_GROUP_VARS` (`eval_config.R`; default `experiment`, `cue_size`, `search_difficulty`), pre-settable before sourcing `R/eval/ppc.R`; the figures' x variable is the first grouping variable other than `experiment`.

## Convergence target

Asymmetric, encoded in `default_convergence_criteria()` from `R/config.R` and used by both the fit and eval layers:

| Block | Rhat | ESS bulk | Notes |
|---|---|---|---|
| `$mu` | < 1.05 | > 500 | Population parameters, reported with CIs |
| `$alpha` | < 1.1 | > 400 | Subject-level parameters (feed out-of-distribution simulation) |
| `$sigma2` | descriptive | descriptive | Not gated |
| `$correlation` | descriptive | descriptive | Routinely non-convergent in hierarchical LBA; report as a known limitation |
