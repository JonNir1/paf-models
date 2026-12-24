#' =============================================================================
#' Project-level config. Sourced by EVERY script (directly or via fit_config.R /
#' eval_config.R). Holds only cross-cutting constants:
#'   - RNG settings
#'   - Data filter cutoffs
#'   - Input/output directory paths
#'
#' Fitting-specific knobs (priors, N_CHAINS, convergence thresholds, recovery
#' params) live in R/fit/fit_config.R.
#' Evaluation-specific knobs (GoF thresholds, plot params) live in R/eval/eval_config.R.
#' =============================================================================


# --- Randomness ---
RNG_KIND <- "L'Ecuyer-CMRG"
RNG_SEED <- 42


# --- Time bases ---
# The raw saccade latency (fixation_offset_fix1) is CUE-locked: t = 0 is cue
# onset. The search display appears CUE_SEARCH_SOA later, when the search-driven
# LBA race starts. Two clocks are supported (selected via `time_base` in data.R):
#   cue_rt : cue-locked latency (t = 0 at cue onset).
#   rt     : active EMC2 clock; search-locked (`cue_rt - CUE_SEARCH_SOA`) under
#            the single-race default (`time_base = "search"`), or cue-locked
#            (`rt = cue_rt`) for Fast/Late Mixture-LBA models (`time_base = "cue"`).
# Never name the cue-locked column `rt_*`: EMC2 reads `da$rt`, and `$` partial-
# matches a unique `rt_*` column when `rt` is absent from its design data frame.
CUE_SEARCH_SOA <- 0.15   # cue-to-search-display onset asynchrony, s (exp1, exp2)


# --- Data Filtering ---
EARLY_SACCADE_MIN_CUE <- 0.08  # cue-locked: physiological minimum saccade latency (Toledano et al., 2024)
LATE_SACCADE_MIN_CUE  <- 0.23  # cue-locked: first saccades at or after this are "late" (SOA + 80 ms)
RT_MAX_SEARCH         <- 1.0   # search-locked: upper bound of the kept race RTs
ALLOW_TARGET_REPEAT   <- TRUE

# The kept race-time windows c(min, max), inclusive, on each clock.
SEARCH_LOCKED_WINDOW <- c(round(LATE_SACCADE_MIN_CUE - CUE_SEARCH_SOA, 3), RT_MAX_SEARCH)
CUE_LOCKED_WINDOW    <- c(EARLY_SACCADE_MIN_CUE, round(CUE_SEARCH_SOA + RT_MAX_SEARCH, 3))


# --- Convergence thresholds (asymmetric; mu tighter than alpha) ---
# Cross-cutting analysis decision, used by BOTH the fitting layer (extend_model
# stop criteria, R/fit/helpers/fitting.R) and the evaluation layer (the step-2.9
# convergence verdict, R/eval/helpers/convergence.R). Applied to the $mu and
# $alpha blocks only; $sigma2 and $correlation are descriptive (not enforced).
MAX_RHAT_MU    <- 1.05;  MIN_ESS_MU    <- 500   # population params reported with CIs
MAX_RHAT_ALPHA <- 1.10;  MIN_ESS_ALPHA <- 400   # subject params feed OOD simulation


# --- Paths ---
# Code paths resolve against the repo root; data/output dirs stay cwd-relative.
CODE_DIR    <- file.path(Sys.getenv("PAF_REPO_ROOT", getwd()), "R")
DATA_DIR    <- "data"

OUTPUTS_DIR <- "outputs"
MODELS_DIR  <- file.path(OUTPUTS_DIR, "models")
EVAL_DIR    <- file.path(OUTPUTS_DIR, "evaluation")

MODELS_FIT_DIR      <- file.path(MODELS_DIR, "fit")            # output of the unified fit pipeline (fit_cloud.R / fit_to_convergence)
MODELS_RECOVERY_DIR <- file.path(MODELS_DIR, "fit_recovery")   # output of fit_recovery_cloud.R

# Path to the fitting-config file, used by log_config_variables() to snapshot
# the fitting params into each run's log.
FIT_CONFIG_FILE <- file.path(CODE_DIR, "fit", "fit_config.R")
