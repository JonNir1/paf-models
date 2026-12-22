#' =============================================================================
#' PROBE (t0 floor, step 1r follow-up): pt_vAB with the search-locked RT lower
#' cut raised from 0.08 s to 0.12 s (drops about 2.3% of trials).
#'
#' Question: does t0 leave EMC2's 0.05 s floor once the thin early tail (0.08 to
#' 0.12 s) is removed? Fit only: not for recovery, PPC, BF or inference, and
#' hidden from the default eval set (MODEL_EXCLUDE_PATTERN "^probe_"). The model is
#' pt_vAB; only the data cut and the t0 prior differ. Feasible t0 is now
#' [0.05, 0.12), so the prior median is its midpoint (same recipe as T0_MU).
#' MODEL_NAME equals the file name, as the batch entrypoint expects.
#' =============================================================================

source(file.path(Sys.getenv("PAF_REPO_ROOT", getwd()), "R", "utils.R"))
source_root("R/fit/helpers/pt_family.R")

MODEL_NAME <- "probe_pt_vAB_cut"

# min_rt must equal PROBE_MIN_RT below (the declaration is read without executing the script).
MODEL_DATA_ARGS <- list(difficulties = c("EASY", "DIFFICULT"), min_rt = 0.12)

STRUCTURAL_UNIDENTIFIABLE_PATTERN <- NA_character_

PROBE_MIN_RT <- 0.12

build_model <- function(data, n_chains)
  build_pt_model(data, n_chains, pt_on = c("v", "A", "B"),
                 t0_mu = log(mean(c(EMC2_LBA_MIN_T0, PROBE_MIN_RT))))
