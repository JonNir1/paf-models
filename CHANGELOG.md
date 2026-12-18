# Changelog

Breaking changes between repo versions, newest first. Tags: `v1.0` is `unified-pipeline-v1.0`; `v1.1`; `v1.2`.

## v1.2 (generic base 2026-11-24, time-base fix 2026-12-18)

The tag `v1.2` was moved on 2026-12-18 from b521db0 (the generic base) to c3334db (the merge of the time-base fix), so `v1.2` means both parts below. Only the commit with the fix has L1 and L2 verified (locally); CI is not verified. Fits made before the fix are invalid: all of `analysis1` (tag `analysis1-v1.0`, moved to the commit that adds its INVALID banner) and the `analysis2` step-1 fits.

### Breaking: time bases (2026-12-18)

The raw latency is cue-locked but was fed to the LBA as the race time, which must start at search-display onset (150 ms after the cue). Canonical description: README, "Time bases".

- `load_data()` returns `cue_rt` (cue-locked, for the early/late boundary only) and `rt = cue_rt - CUE_SEARCH_SOA` (search-locked race clock): 16 columns instead of 15.
- `MIN_SACCADE_CUTOFF` / `MAX_SACCADE_CUTOFF` are replaced by `LATE_SACCADE_MIN_CUE` (0.23 s, cue-locked), `RT_MAX_SEARCH` (1.0 s, now search-locked, so 3 more late trials than before, all exp2) and `SEARCH_LOCKED_WINDOW` = [0.08, 1.0].
- `filter_data()` / `load_data()` take `min_cue_rt` (on `cue_rt`, default `LATE_SACCADE_MIN_CUE`, so a bare call never yields a negative `rt`) and `max_rt` (on `rt`) instead of `min_rt` / `max_rt`. `MODEL_DATA_ARGS` may not set `min_cue_rt`.
- `T0_MU` is the log of the midpoint of EMC2's LBA floor on `t0` (`EMC2_LBA_MIN_T0` = 0.05 s) and the fastest kept race RT (0.08 s), about 65 ms, with `T0_SD` = 0.2 (about 76% of the prior mass inside the feasible range [0.05, 0.08) s).
- `SIM_RT_WINDOW` stays `NULL` by default; truncating analyses set it to `SEARCH_LOCKED_WINDOW`. PPC plot axes say "RT from search onset".
- `sync_cue_rt()` (`R/fit/helpers/recovery.R`) re-derives `cue_rt = rt + CUE_SEARCH_SOA` on simulated data in the recovery and PPC simulators, because `make_data()` keeps every template column.
- The cue-locked column is never named `rt_*`: EMC2 reads `da$rt`, and `$` partial-matches a unique `rt_*` column, which broke `EMC2::design()`.
- `sample_data.csv` gained `cue_rt`; `test_model_fitted.rds` was regenerated (it stored the old `t0` prior). L1/L2 tests cover the bounds, the 16-column contract, the `t0` prior inside [0.05, 0.08) s and the simulator sync.
- The source article defines no upper latency cutoff; the 1.0 s cap is a project choice.

### Breaking: generic base (2026-11-24)

`main` became analysis-agnostic: the model1-5 leftovers are gone.

- `fit_config.R` keeps only the intercept priors (`v`, `B`, `A`, `t0`) and `CONSTANTS`. A model passes every effect prior via `extra_mu`/`extra_sd`; a sampled parameter without a prior is an error.
- `build_lba_model()`: `sv_formula` is required; new `functions` argument selects the factor closures given to `design()` (default: all five).
- The PPC CLI (`fit_ppc_cloud.R`) needs the model's script in `R/fit/` (found by its declared `MODEL_NAME`) to load the model's data.
- `get_mll()` no longer runs bridge sampling locally unless `ALLOW_LOCAL_MLL <- TRUE` (default `FALSE`); a missing MLL is an error pointing to `scripts/run_bf.sh`. `read_mll()` gained a `reps` argument.

### Added (2026-11-24)

- **Model data:** `MODEL_DATA_ARGS <- list(...)` in a model script (extra `load_data()` arguments, read without executing the script); all runners and `R/eval/ppc.R` load data through `load_model_data()`.
- **Simulation:** recovery and PPC can truncate simulated RTs to `SIM_RT_WINDOW` (inclusive; dropped fraction logged overall and per subject; likelihood unchanged). The PPC `.rds` carries an `rt_window` attribute. `log_truncation()` reports 0 of 0 instead of NaN%.
- **Bayes factors:** `R/eval/bayes_factors.R` (bridge sampling, `BF_REPS` repetitions, log BF against a reference model, cached), fed by per-fit MLL files from `R/fit/fit_bf_cloud.R` / `scripts/run_bf.sh`. MLL records carry `fit_md5`, the repetitions and `n_split_warnings`; a record is reused only if file name and md5 match and it holds at least `BF_REPS` repetitions. `get_mll()` errors name the cause (`mll_status()`).
- **Model recovery:** `fit_recovery_cloud.R --fit-model-script <path>` refits simulated data with another model (outputs `<gen>_recovery_sim<N>_fit_<model>`; same-model names and `R/eval/recovery.R` unchanged; the recovery log is now `log_<name>.txt`). `R/eval/model_recovery.R` builds the generating x selected (max MLL) confusion matrix and heatmap. `select_by_mll()` also returns `margin` and `spread`; candidates of a generating x sim group must share identical `true_alpha` files (with a `provenance` attribute), checked by `recovery_group_problem()`. `recovery_stem()` builds the file names; `N_SIMS` and `BF_REPS` are pre-settable.
- **Eval on a model subset:** every driver honours a pre-set `MODEL_NAMES` (validated by `check_model_names()`); `discover_model_names()` takes a pre-settable `MODEL_EXCLUDE_PATTERN`; `BF_DIR`, `GOF_DIR`, `LOO_DIR` are pre-settable output dirs (the cache follows).
- **PPC cells** follow `PPC_GROUP_VARS` (default `experiment`, `cue_size`, `search_difficulty`) instead of hard-coded `cue_size` keys, and the figure functions default their x variable to `ppc_x_var()`. Bug fix: the observed-RT line of `plot_ppc_cdf` is now grouped by every grouping variable (before, `ppc_cdf_difficulty.png` pooled it over cue sizes), so that figure changes. `.latest_ppc()` escapes the model name in its regex.
- **Docs and tests:** model1 examples and analysis1-only instructions removed (they remain on `analysis1`); the fixture model passes its effect priors explicitly, with the values the committed fitted fixtures were made with.

## v1.1 (2026-11-16)

- **EMC2:** moved from 3.4.1 to 3.5.0. Fits made under 3.4.1 work unchanged; never run `update2version()` on them. The EMC2 version is logged on every run and stamped on saved fits (`emc2_version`, `emc2_version_history`).
- **Model definition:** each model script must declare `STRUCTURAL_UNIDENTIFIABLE_PATTERN` (a regex, or `NA_character_`), replacing the single global pattern. Model scripts are located by their declared `MODEL_NAME`, not by file name.
- **Evaluation:** the DIC/BPIC table reports both EMC2 comparison types (`_conditional` and `_joint`); values differ from v1.0 because EMC2 3.4.1 had a bug in its DIC. LOO accounts for autocorrelated draws (`r_eff`); the comparison requires identical subjects and trial counts. Recovery eval adds EMC2's own statistics (`recovery_emc2_stats`) and `coverage95`. The old Bayes factor option was removed (a new one arrived in v1.2). Eval caches are invalidated by changes to model files, thresholds and package versions, not only file time.
- **Fail loudly:** non-finite Rhat/ESS never passes the convergence gate; CLIs exit with status 1 on error; a malformed or missing `--resume` file is an error (before, the model was silently refit); ambiguous fit files (same date), missing recovery pairs and missing PPC files are errors (partial runs need `ALLOW_PARTIAL_RECOVERY` / `ALLOW_PARTIAL_PPC`); subjects and parameters are matched by name.
- **Fixes:** `fit_cloud.R` no longer crashes while logging its configuration; `PAF_REPO_ROOT` is honoured for code paths; PPC helpers handle unused factor levels; `PPC_AD_ALPHA` renamed `PPC_KS_ALPHA` (the test is Kolmogorov-Smirnov).
- **Tests:** three tiers (L1 no EMC2 per push, L2 real EMC2 on a committed fit nightly, L3 MCMC smoke weekly); EMC2 is reached only through the `emc_*` wrappers so L1 can mock it; fitted fixture regenerated under 3.5.0, the 3.4.1 one kept for legacy tests.

## v1.0 (`unified-pipeline-v1.0`, 2026-06-22)

Baseline: unified fit pipeline (`fit_to_convergence`, `fit_cloud.R`), R-native data loading, CI green on all tiers.
