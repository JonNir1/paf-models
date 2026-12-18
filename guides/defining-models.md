# Defining a model

A model is a thin script that supplies only what differs between variants and delegates the rest to `build_lba_model()` (`R/fit/helpers/build_model.R`), which owns `design()`, `prior()` and `make_emc()`. `__tests__/fixtures/test_model.R` is a minimal working template; the retired `model1` to `model5` on the `analysis1` branch are fuller (but invalid, see the README) examples of the code structure.

A script must define:

- `MODEL_NAME`, and `build_model(data, n_chains)`. The script is found by its declared `MODEL_NAME` (`find_model_script()`), so the file may have any name, but names must be unique among the `*.R` files directly in `R/fit/` (`MODEL_SCRIPT_DIR`).
- `STRUCTURAL_UNIDENTIFIABLE_PATTERN`: one regex for the parameters the design cannot identify (excluded from the "core" recovery statistics), or `NA_character_` if all are identifiable. The recovery eval reads it without executing the script, so it must be a top-level assignment (`<-` or `=`) with a self-contained right-hand side (a literal or a base-R expression). It must be non-empty and valid and must not match every parameter. A missing or duplicated `MODEL_NAME`, a missing declaration, a non-character value, an invalid regex, or a non-NA pattern matching no parameter is fatal (no default, not downgraded by `ALLOW_PARTIAL_RECOVERY`).

## Formulas and priors

- `v_formula`, `B_formula` and `sv_formula` are required; `A_formula` defaults to `A ~ 1`; `t0 ~ 1` is fixed.
- `R/fit/fit_config.R` holds only the intercept priors (`v`, `B`, `A`, `t0`). The prior of every effect the design samples is passed by the model through `extra_mu` / `extra_sd`; a sampled parameter without a prior is an error.
- `functions =` selects the factor closures given to `design()` (default: all of `StimulusAtLoc`, `TargetAtLoc`, `CueAtLoc`, `PrevTargetAtLoc`, `SearchDifficulty`). Pass only those the formulas use: `design()` is slow (about 5 minutes per build) because it evaluates every closure over EMC2's design grid.
- `CONSTANTS = c(sv = log(1))` (`fit_config.R`) is the LBA identifiability anchor. Never remove or alter it.
- `t0` is measured on the search-locked `rt`; its prior must stay below the lower edge of `SEARCH_LOCKED_WINDOW` (see "Time bases" in the README).

## Per-model data subset

A script may declare a top-level `MODEL_DATA_ARGS <- list(...)` of extra `load_data()` arguments, e.g. `list(difficulties = c("EASY", "DIFFICULT"))`. It is read without executing the script, with the same contract as `STRUCTURAL_UNIDENTIFIABLE_PATTERN` (`model_data_args()` in `R/helpers/data.R`; absent means `list()`).

- Names must be formals of `load_data()`. The data location, RT cutoffs and target-repeat rule belong to the project config, so declaring `data_dir`, `min_cue_rt`, `max_rt` or `allow_target_repeats` is an error.
- Every runner loads a model's data through `load_model_data(<script>)`: `fit_cloud.R` (`--model-script`), `fit_recovery_cloud.R` and `fit_ppc_cloud.R` (script found by the fit's model name), and `R/eval/ppc.R` (per model, one load per distinct subset).
- A recovery refit model (`--fit-model-script`) must declare the same `MODEL_DATA_ARGS` as the generating model.
