# Testing

```powershell
# Windows PowerShell, from the repo root
$env:R_LIBS_USER = "$HOME/R_library/4.5"; Rscript __tests__/run_tests.R                       # L1
$env:R_LIBS_USER = "$HOME/R_library/4.5"; $env:TEST_LEVEL = "2"; Rscript __tests__/run_tests.R # L1 + L2
```

```bash
# Bash / Linux / CI (L3 is CI only; a Windows local run hits flaky PSOCK socket errors on Smoke C)
R_LIBS_USER="$HOME/R_library/4.5" Rscript __tests__/run_tests.R
R_LIBS_USER="$HOME/R_library/4.5" TEST_LEVEL=2 Rscript __tests__/run_tests.R
TEST_LEVEL=3 Rscript __tests__/run_tests.R
```

Higher levels also run the lower ones.

| Tier | Dir | Scope | Cost | CI schedule |
|---|---|---|---|---|
| L1 | `__tests__/helpers/` | Pure helpers, `load_data()` on synthetic raw CSVs, config invariants, and the fit/PPC/recovery orchestration with EMC2 mocked through the `emc_*` wrappers (`R/helpers/emc2_api.R`, `local_mocks()` in `__tests__/fixtures/common.R`). No EMC2. | about 12 s | every push/PR (`test.yml`) + manual |
| L2 | `__tests__/models/` | Real EMC2, no MCMC. Builds the synthetic `test_model` once (`EMC2::design()` is about 5 min per model) and checks object shapes, per-trial log-likelihood vs EMC2's own, GoF/LOO, recovery statistics and PPC simulation on the committed fits `__tests__/fixtures/test_model_fitted.rds` (EMC2 3.5.0) and `test_model_fitted_3.4.1.rds` (legacy, shows old fits need no migration). | minutes | nightly 03:00 UTC (`build.yml`) + manual |
| L3 | `__tests__/fit/` | Tiny end-to-end MCMC (`n_chains = 2`, `test_fit_smoke.R`): Smoke A/B (`fit_to_convergence` fresh + resume), Smoke C (recovery). | about 1 h | weekly Sun 04:00 UTC (`smoke.yml`) + manual |

GitHub disables scheduled workflows after 60 days of inactivity (`gh workflow enable <file>.yml`).

When adding a pipeline, test the logic at L1 (call EMC2 only through the `emc_*` wrappers so L1 stays EMC2-free), real EMC2 calls at L2 on the fitted fixture (regenerate it with `__tests__/fixtures/generate_fitted_fixture.R` if the EMC2 major.minor drifts), and add L3 only if fresh MCMC is required.
