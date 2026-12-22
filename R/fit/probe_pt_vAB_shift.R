#' =============================================================================
#' PROBE (t0 floor, step 1r follow-up): pt_vAB with `rt' = rt + 0.05`.
#'
#' LBA depends on rt - t0 only, so the shift leaves the likelihood unchanged and
#' moves EMC2's `t0 >= 0.05` floor to `true t0 >= 0` (true t0 = fitted t0 - 0.05).
#' Fitted t0 is therefore 0.05 s above the search-locked t0 of the main fits.
#' Fit only: not for recovery, PPC, BF or inference (simulation windows are not
#' shifted), and hidden from the default eval set (MODEL_EXCLUDE_PATTERN "^probe_").
#' The model is pt_vAB; the fastest kept rt' is 0.13 s, so feasible fitted t0 is
#' [0.05, 0.13) and the prior median is its midpoint (same recipe as T0_MU).
#' MODEL_NAME equals the file name, as the batch entrypoint expects.
#' =============================================================================

source(file.path(Sys.getenv("PAF_REPO_ROOT", getwd()), "R", "utils.R"))
source_root("R/fit/helpers/pt_family.R")

MODEL_NAME <- "probe_pt_vAB_shift"

# rt_shift must equal PROBE_RT_SHIFT below (the declaration is read without executing the script).
MODEL_DATA_ARGS <- list(difficulties = c("EASY", "DIFFICULT"), rt_shift = 0.05)

STRUCTURAL_UNIDENTIFIABLE_PATTERN <- NA_character_

PROBE_RT_SHIFT <- 0.05

build_model <- function(data, n_chains)
  build_pt_model(data, n_chains, pt_on = c("v", "A", "B"),
                 t0_mu = log(mean(c(EMC2_LBA_MIN_T0, SEARCH_LOCKED_WINDOW[1] + PROBE_RT_SHIFT))))
