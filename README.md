# paf-models

> **Analysis branch.** The primary README is `main`'s (this copy tracks it). Question, models, plan and status of this analysis are in [`ANALYSIS.md`](ANALYSIS.md); commands per step in [`scripts/analysis2_cookbook.md`](scripts/analysis2_cookbook.md); agent briefs in [`scripts/analysis2_agent_briefs.md`](scripts/analysis2_agent_briefs.md). **Status: in progress. The step-1 fits (2026-12-05) used the cue-locked latency as race time and are invalid; they will be refit on the time-base-fixed pipeline.**

Bayesian hierarchical modeling of the **Priority Accumulation Framework (PAF)** theory of visual attention. Saccade-latency data from two visual-search experiments (exp1, exp2) are fit with hierarchical Linear Ballistic Accumulator (LBA) models in R + `EMC2`; a third experiment (exp3) is held out for out-of-distribution tests.

This `main` branch is the generic pipeline (data loading, fitting, evaluation, cloud scripts, tests) with no model definitions. Each analysis lives on its own branch.

## Where things live

| Branch | What | State |
|---|---|---|
| `main` | generic pipeline; this README is the single primary README | current |
| `analysis2` | PrevTarget-locus model family (`pt_*`) | in progress; step-1 fits used the wrong clock (see Time bases) and will be refit |
| `analysis1` | `model1` to `model5` | archived, **INVALID** (race clock was cue-locked) |

Analysis branches keep only a short `ANALYSIS.md` (plan and status) and a banner pointing back here. Details: [guides/analyses.md](guides/analyses.md).

## Quick start

All commands run from the **repo root**, never from a subdirectory.

**1. Install.** R 4.5 with the packages below (EMC2 3.5.0 is the verified version; 3.4.1 fits also work unchanged, but never run `EMC2::update2version()` on them).

```r
install.packages(c("EMC2", "dplyr", "readr", "loo", "ggplot2", "jsonlite", "testthat"))
```

```powershell
$env:R_LIBS_USER = "$HOME/R_library/4.5"   # your R library; set it in every shell that runs R
```

**2. Supply the data.** `data/` is gitignored, so a fresh clone has none. Put the cleaned files at `data/exp1/Exp1_clean.csv` and `data/exp2/Exp2_clean.csv`, then check that they load:

```r
source("R/config.R"); source("R/helpers/data.R")
d <- load_data(max_rt = RT_MAX_SEARCH)   # 16-column tibble; see Time bases
```

**3. Fit a model.** A model is a thin script (template: `__tests__/fixtures/test_model.R`, how-to: [guides/defining-models.md](guides/defining-models.md)).

```powershell
Rscript R/fit/fit_cloud.R --model-script R/fit/mymodel.R   # build fresh and fit to convergence
Rscript R/fit/fit_cloud.R --resume 260618_mymodel.rds      # resume a saved fit
```

Fits are written to `outputs/models/fit/` as `YYMMDD_<MODEL_NAME>.rds`. Cloud runs, evaluation, Bayes factors and model recovery: [guides/pipeline.md](guides/pipeline.md).

**4. Run the tests.**

```powershell
Rscript __tests__/run_tests.R                          # L1: unit tests, about 12 s, no EMC2
$env:TEST_LEVEL = "2"; Rscript __tests__/run_tests.R   # L1 + L2: real EMC2, no MCMC, minutes
```

L3 (tiny end-to-end MCMC) runs in CI. Tiers: [guides/testing.md](guides/testing.md).

## Time bases (cue-locked vs search-locked)

The raw latency (`fixation_offset_fix1`) is **cue-locked**: t = 0 is cue onset, and the search display appears `CUE_SEARCH_SOA` = 150 ms later (`R/config.R`). The LBA race can only start at the search display, so `load_data()` returns two columns that must not be mixed:

| Column | Clock | Used for |
|---|---|---|
| `cue_rt` | cue onset = 0 | the early/late saccade boundary only (`LATE_SACCADE_MIN_CUE` = 0.23 s, i.e. 80 ms after search onset) |
| `rt` | search onset = 0 (`cue_rt - 0.15`) | the race clock: fit, simulation, PPC, recovery; `t0` is measured on it; upper bound `RT_MAX_SEARCH` = 1.0 s |

The kept race window is `SEARCH_LOCKED_WINDOW` = [0.08, 1.0] s. An analysis that truncates simulated RTs sets `SIM_RT_WINDOW <- SEARCH_LOCKED_WINDOW`, and the `t0` prior must stay below the window's lower edge. Fits made before 2026-12-18 used `cue_rt` as the race clock and are invalid (all of `analysis1`, the `analysis2` step-1 fits). History: [CHANGELOG](CHANGELOG.md), v1.2.

## More

- [guides/](guides/): [repo layout](guides/repo-layout.md), [defining models](guides/defining-models.md), [running the pipeline](guides/pipeline.md), [testing](guides/testing.md), [analyses and plan skeleton](guides/analyses.md)
- [CHANGELOG.md](CHANGELOG.md): breaking changes by version
- [WORKFLOW.md](WORKFLOW.md): branches, worktrees, tags, what gets pushed
- [AGENTS.md](AGENTS.md): rules and gotchas for coding agents; [.agents/references/pipeline-details.md](.agents/references/pipeline-details.md): technical reference (file catalog, EMC2 shapes, S3 layout, Batch)
- [infra/README.md](infra/README.md) and [scripts/aws_cookbook.md](scripts/aws_cookbook.md): AWS Batch setup and the manual EC2 fallback
