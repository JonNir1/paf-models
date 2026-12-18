# Analyses, branches and the plan skeleton

`main` is the generic, analysis-agnostic pipeline (no model definitions). Each analysis lives on its own branch cut from `main`. Branch, worktree and tag mechanics are in [`WORKFLOW.md`](../WORKFLOW.md).

## Convention

- **`main`'s README is the single primary README.** Analysis branches do not carry their own full README.
- Each analysis branch keeps a short `ANALYSIS.md` (question, data, models, step-by-step plan with status, pointers to its cookbook and briefs) and a small banner at the top of its `README.md` pointing to `main`'s README and to `ANALYSIS.md`.
- Steps marked **STOP & REVIEW** are checkpoints requiring human judgment; *(PI)* marks PI sign-off.

## Status

| Branch | State | Notes |
|---|---|---|
| `analysis1` | archived, **INVALID** | `model1` to `model5`, evaluated through step 4.9. The race clock was cue-locked instead of search-locked, so no numeric result may be cited. Erratum: `docs/analysis1/ERRATUM_time_zero.md` in the main checkout (local only). |
| `analysis2` | in progress | PrevTarget-locus family (`pt_*`), 8 models. Steps 0 to 1.9 done, but the step-1 fits used the wrong clock and must be refit. |

## Archived analysis (`analysis1`)

- **Branch `analysis1`**: a complete, runnable snapshot (its own CI guards the old models), including the old two-phase fitting pipeline (`fit_initial.R` + `fit_extend_{local,cloud}.R`, superseded by `fit_to_convergence()`), the five model definitions and their build/smoke tests. `git checkout analysis1` to inspect it.
- **Tag `analysis1-v1.0`**: marks that state (moved on 2026-12-18 to the commit that adds the INVALID banner).
- **S3 `s3://jon-nir/paf-models/archive/analysis1/`**: its fits, evaluation outputs and documents (index in `manifest.csv`). They are no longer kept in the local `outputs/`.

## Baseline tags on `main`

`unified-pipeline-v1.0` is the first state with the unified pipeline passing all tiers (L1, L2, L3 smoke A/B/C/D) on real EMC2. `v1.1` and `v1.2` are described in the [CHANGELOG](../CHANGELOG.md). Branch from a tag with `git switch -c <name> <tag>`.

## Plan skeleton

Starting point for a new analysis's `ANALYSIS.md`; fill in once the model specifications exist.

| Step | Description | Status |
|------|-------------|--------|
| 0 | Pre-register predictions; define pre-hoc exclusions (RT bounds: 0.23 s cue-locked to 1.0 s search-locked) | |
| 1 | **Fit** each model to convergence via `fit_to_convergence()` (convergence target in [pipeline.md](pipeline.md)) | |
| 1.9 | *Sanity check*: flag severe non-convergence before proceeding | |
| 2 | **Parameter recovery**: extract (mu_hat, Sigma_hat); simulate on the real trial structure; refit; evaluate (RMSE + correlation, z-scores + contraction) | |
| 2.9 | **STOP & REVIEW *(PI)***: convergence + recovery review; decide which models survive | |
| 3 | **Goodness of fit**: BPIC (screening), DIC (reporting only), PSIS-LOO-CV (primary), WAIC (confirmatory); Bayes factors (bridge sampling) where the comparison calls for them | |
| 3.9 | **STOP & REVIEW *(PI)***: Pareto-k diagnostics, LOO/WAIC agreement, candidate winner(s) | |
| 4 | **Posterior predictive checks**: per-subject KS + theory-relevant contrasts on exp1+2 | |
| 4.9 | **STOP & REVIEW**: PPC quality + exp1+2 vs exp3 population-shift check | |
| 5 | **Out-of-distribution test**: predict exp3 from trained `$alpha` | |
| 5.9 | **STOP & REVIEW *(PI)***: define the pass/fail rule, interpret OOD results | |
| ... | final synthesis; write-up | |

**No forced single winner**: GoF and out-of-distribution rankings are reported jointly. The analysis may end with co-winners or different best models per criterion.
