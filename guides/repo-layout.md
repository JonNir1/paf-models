# Repository layout

Directory map of `paf-models`. For a per-file description of the R code (what each function does, EMC2 wrappers, fixtures) see [`.agents/references/pipeline-details.md`](../.agents/references/pipeline-details.md), section 1.

```
paf-models/
|- R/
|   |- config.R                  # RNG, time bases and RT bounds, convergence thresholds, output paths
|   |- utils.R                   # source_root(), parse_int_arg, parse_str_arg, check_valid_string, find_model_script
|   |- helpers/                  # used by fit AND eval
|   |   |- logging.R             # timestamped logging, error reporting
|   |   |- data.R                # CSV loading, RT filtering, EMC2 factor closures
|   |   |- emc2_api.R            # emc_* wrappers around EMC2, shared check() parser
|   |- fit/
|   |   |- fit_config.R          # intercept priors, N_CHAINS, fit-loop defaults, default_convergence_criteria(), CONSTANTS
|   |   |- fit_cloud.R           # single-model runner (build fresh OR resume); syncs to S3/GCS
|   |   |- fit_recovery_cloud.R  # parameter and model recovery (one simulation per invocation)
|   |   |- fit_ppc_cloud.R       # posterior predictive simulation
|   |   |- fit_bf_cloud.R        # bridge-sampling marginal likelihood of one fit
|   |   |- helpers/              # build_model.R, fitting.R, recovery.R (fit-only)
|   |- eval/
|       |- eval_config.R         # eval params, discover_model_names(), model_colors(), thresholds
|       |- convergence.R, goodness_of_fit.R, bayes_factors.R, model_recovery.R,
|       |  recovery.R, ppc.R, review_convergence_and_recovery.R   # eval drivers
|       |- examine_model.R       # interactive: inspect a single fitted model
|       |- helpers/              # computations per driver, plot.R, io.R
|- scripts/                      # run_{fit,recovery,ppc,bf}.sh, helpers.sh, vm_setup.sh, batch_entrypoint.sh,
|                                #   paf-aws.ps1 (agent-facing AWS Batch wrapper), aws_cookbook.md
|- infra/                        # admin-applied cloud setup (CloudFormation, IAM, Docker image, agent rules)
|- __tests__/
|   |- run_tests.R               # entry point; TEST_LEVEL env var (1/2/3)
|   |- fixtures/                 # sample_data.csv (synthetic, 120 rows x 16 columns), test_model.R, fitted fixtures
|   |- helpers/  models/  fit/   # L1 / L2 / L3 tests (see testing.md)
|- .github/workflows/            # test.yml (L1), build.yml (L2), smoke.yml (L3), image.yml (Batch image)
|- .agents/  .claude/  .gemini/  # shared agent specs, references, hooks and harness adapters
|- AGENTS.md  CLAUDE.md  GEMINI.md  WORKFLOW.md  CHANGELOG.md  README.md
|- guides/                       # this folder: human-facing reference
|- data/                         # gitignored, supplied locally
|- outputs/                      # gitignored, everything the pipeline generates
|   |- models/fit/               #   YYMMDD_<name>.rds + log_fit_<name>.txt
|   |- models/fit_recovery/      #   recovery fits + true_alpha
|   |- models/fit_ppc/           #   posterior-predictive draws
|   |- models/fit_bf/            #   per-fit marginal-likelihood files
|   |- evaluation/               #   convergence / GoF / recovery / PPC / BF outputs
|- docs/                         # gitignored, local only: slides, articles, model specs, errata
```

Duplicated file names are always *driver in the layer directory, computations in its `helpers/`*: `R/eval/convergence.R` builds the table and verdict, `R/eval/helpers/convergence.R` holds the Rhat/ESS extraction it calls; likewise `recovery.R`. `R/fit/helpers/recovery.R` is unrelated to the eval one (fit side: `extract_group_params`, `simulate_recovery_data`).

## Archived code

Superseded code lives on the `archive/legacy-python` branch, not on `main`: the pre-cleanup legacy Python data pipeline and exploratory notebooks (one dependency chain rooted at `enum_types.py`). Retrieve a file with `git checkout archive/legacy-python -- <path>`. Do not import or pattern-match from it.
