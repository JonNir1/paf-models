# analysis2: PrevTarget locus

Status: in progress. Steps 0 to 1.9 done on 2026-11-25 / 2026-12-05, but the step-1 fits are INVALID (race clock was
cue-locked, see the "Time bases" section of `main`'s README) and must be refit on `main` >= the time-base fix (tag
`v1.2`, c3334db). The step-1.9 observations below describe the invalid fits; re-check them after the refit.

Rationale and prior table: local notes `docs/analysis2/analysis2_prevtarget_locus_findings.md`,
`docs/analysis2/analysis2_literature_positioning.md`. Commands: `scripts/analysis2_cookbook.md`. Briefs: `scripts/analysis2_agent_briefs.md`.

## Plan, data and models

> This branch (`analysis2`, built on `main` v1.2) asks through which LBA parameter the previous target's
> location acts: drift `v` (online rate), threshold distance `B` (head start, equivalently lower caution;
> PAF predicts `B_PrevTargetAtLocTRUE < 0`) or start-point variability `A` (exploratory), any combination,
> or none. Rationale, decisions and the prior table live in the local (untracked) notes
> `docs/analysis2/analysis2_prevtarget_locus_findings.md` and `docs/analysis2/analysis2_literature_positioning.md`.
> Commands for every step: [`scripts/analysis2_cookbook.md`](scripts/analysis2_cookbook.md).
> Steps marked **STOP** are checkpoints requiring human judgment; *(PI)* marks PI sign-off.

**Data:** exp1 + exp2 pooled, MIXED search trials dropped (`MODEL_DATA_ARGS`), RT window 0.23 s cue-locked to 1.0 s search-locked (`rt` in [0.08, 1.0] s),
target repeats kept: 11,974 trials, 42 subjects. `CueAtLoc` is not modeled.

**Models** (`R/fit/pt_*.R`, built by `build_pt_model()` in `R/fit/helpers/pt_family.R`): the 2^3 family
over `PrevTargetAtLoc` on {`v`, `A`, `B`}. All share `sv ~ TargetAtLoc`, `t0 ~ 1` and `sv = log(1)`.

| Model | `v` | `A` | `B` | Params |
|---|---|---|---|---|
| `pt_null` | `TargetAtLoc * SearchDifficulty` | `~ 1` | `~ 1` | 8 |
| `pt_v` | `TargetAtLoc * SearchDifficulty * PrevTargetAtLoc` | `~ 1` | `~ 1` | 12 |
| `pt_A` | `TargetAtLoc * SearchDifficulty` | `~ PrevTargetAtLoc` | `~ 1` | 9 |
| `pt_B` | `TargetAtLoc * SearchDifficulty` | `~ 1` | `~ PrevTargetAtLoc` | 9 |
| `pt_vA` | `TargetAtLoc * SearchDifficulty * PrevTargetAtLoc` | `~ PrevTargetAtLoc` | `~ 1` | 13 |
| `pt_vB` | `TargetAtLoc * SearchDifficulty * PrevTargetAtLoc` | `~ 1` | `~ PrevTargetAtLoc` | 13 |
| `pt_AB` | `TargetAtLoc * SearchDifficulty` | `~ PrevTargetAtLoc` | `~ PrevTargetAtLoc` | 10 |
| `pt_vAB` | `TargetAtLoc * SearchDifficulty * PrevTargetAtLoc` | `~ PrevTargetAtLoc` | `~ PrevTargetAtLoc` | 14 |

**Selection:** Bayes factor (bridge sampling) primary; PSIS-LOO-CV with Pareto-k secondary; DIC and BPIC
reported. Priors are directional and hand-set (`PT_INTERCEPT_MU`/`SD`, `PT_PRIOR_MU`/`PT_PRIOR_SD`; intercepts and main effects SD 0.5, interactions SD 0.25, `t0` SD 0.2; table re-confirmed at step 1r, 2026-12-18).

| Step | Description | Where | Status |
|------|-------------|-------|--------|
| 0 | **Prior predictive check** per model (`R/eval/prior_predictive.R`) | local | done 2026-11-25 (3 runs) |
| 0.9 | **STOP**: confirm the prior table | | done 2026-11-25: SDs halved, `t0` mean updated |
| 1 | **Fit** the 8 models to convergence (`$mu`: Rhat < 1.05, ESS > 500; `$alpha`: Rhat < 1.1, ESS > 400) | cloud | INVALID (cue-locked race clock), refit; was: done 2026-12-05: all 8 converged (pt_vAB after a resume), about $11.40 |
| 1.9 | *Sanity check*: flag severe non-convergence | local | INVALID (observations below describe the invalid fits), recheck after refit; was: done 2026-12-05: none severe; borderline pt_vAB `A_PrevTar` (mu Rhat 1.046, slow same-direction drift), pt_AB mu ESS 515, pt_v alpha ESS 405; `v_PrevTar` and `B_PrevTar` trade off (r = 0.73-0.78), with `B_PrevTar` > 0 when `v` is in the model: test in step 2 |
| 1r | **Refit** the 8 models on the time-base-fixed pipeline (`main` >= tag `v1.2`, c3334db) with the revised priors, then redo 1.9. Prior table signed off 2026-12-18 after a new prior predictive check (50 draws per model, 152 of 400 kept; median `rt` 0.249 s vs 0.192 s observed): `t0` median 0.065 s with SD 0.2 (was 0.150, 0.5), `B` median 0.5 (was 1), `A` median 0.25 (was 0.5), the rest unchanged. `B` and `A` were rescaled to the observed latencies, identically in all 8 models; say so in the write-up | cloud + local | priors confirmed; fits pending |
| 2 | **Parameter recovery** from each fit's posterior, simulations truncated to the RT window; includes the truncation bias on `B`, `A`, `t0` and the PrevTar effects | cloud + local | |
| 2.9 | **STOP *(PI)***: is the `B` locus recoverable; is the truncation bias material (then a custom truncated likelihood); simulation count for step 3 | | |
| 3 | **Model recovery** 8 x 8 with BF selection (`R/eval/model_recovery.R`) | cloud + local | |
| 3.9 | **STOP**: confusion matrix; can the BF separate `v`, `B` and `A`? | | |
| 4 | **Model comparison**: BF (repeated bridge sampling) + prior sensitivity (effect SDs x0.5 and x2, top models); LOO + Pareto-k; DIC/BPIC | cloud + local | |
| 4.9 | **STOP *(PI)***: model ranking (co-winners allowed) | | |
| 5 | **Posterior predictive checks** (truncated): per-subject KS + PrevTar x difficulty cells | cloud + local | |
| 5.9 | **STOP**: interpretation; Phase 2 (cue as a second priority source) decision | | |

**Open:** Phase 2 design (decided when it starts). exp3 / out-of-distribution testing is not planned.

**No forced single winner**: the analysis may end with co-winners or different best models per criterion.
