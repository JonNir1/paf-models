#' =============================================================================
#' Level-2 test: real EMC2 3.5.0 build, simulation, and likelihood evaluation
#' for the Fast/Late Mixture-LBA framework (`build_mixture_lba_model`).
#'
#' Uses only two design closures (`CueAtLoc`, `TargetAtLoc`) so `EMC2::design()`
#' finishes quickly while exercising:
#'   1. `build_mixture_lba_model()` with `share = "t0"` and `hierarchy = "blocked"`
#'   2. `simulate_recovery_data()` -> `EMC2::make_data()` with `mixture_component`
#'      and `cue_rt == rt` on the cue-locked clock
#'   3. `EMC2:::calc_ll_manager` and `log_lik_per_trial()` on pre-search (< 0.15 s)
#'      and post-search (> 0.23 s) trials
#' =============================================================================

library(testthat)
library(EMC2)

ROOT <- Sys.getenv("PAF_REPO_ROOT", unset = getwd())
source(file.path(ROOT, "R", "fit", "helpers", "recovery.R"))
source(file.path(ROOT, "R", "eval", "helpers", "gof.R"))
source(file.path(ROOT, "__tests__", "models", "shared_assertions.R"))
source(file.path(ROOT, "__tests__", "fixtures", "common.R"))

raw_fx <- load_fixture_raw()
# Place two trials per experiment into the pre-search window (100 and 130 ms post-cue)
# so real EMC2 design_model / calc_ll_manager evaluate dt_late < 0 alongside late trials.
for (ex in unique(as.character(raw_fx$experiment))) {
  idx <- which(as.character(raw_fx$experiment) == ex)[1:2]
  raw_fx$cue_rt[idx] <- c(0.10, 0.13)
  raw_fx$rt[idx]     <- raw_fx$cue_rt[idx] - CUE_SEARCH_SOA
}
mix_fixture_data <- suppressMessages(filter_data(raw_fx, max_rt = RT_MAX_SEARCH, time_base = "cue"))
# Attach a synthetic `mixture_component` column (as present on simulated recovery data) to
# verify `build_mixture_lba_model()` strips it before `EMC2::design()` builds `Ffactors`.
mix_input_with_comp <- mix_fixture_data
mix_input_with_comp$mixture_component <- factor(
  rep(c("fast", "late"), length.out = nrow(mix_input_with_comp)),
  levels = c("fast", "late")
)
attr(mix_input_with_comp, "time_base") <- "cue"

MIX_EFFECT_MU <- c(
  v_fast_CueAtLocSMALL    = 0.3,
  v_fast_CueAtLocMEDIUM   = 0.6,
  v_fast_CueAtLocLARGE    = 1.0,
  v_late_TargetAtLocTRUE  = 1.5,
  pi_cue_sizeMEDIUM       = 0.0,
  pi_cue_sizeLARGE        = 0.1
)
MIX_EFFECT_SD <- setNames(rep(0.5, length(MIX_EFFECT_MU)), names(MIX_EFFECT_MU))

mix_emc <- build_mixture_lba_model(
  data            = mix_input_with_comp,
  v_fast_formula  = v_fast ~ CueAtLoc,
  sv_fast_formula = sv_fast ~ 1,
  B_fast_formula  = B_fast ~ 1,
  v_late_formula  = v_late ~ TargetAtLoc,
  sv_late_formula = sv_late ~ 1,
  B_late_formula  = B_late ~ 1,
  pi_formula      = pi ~ cue_size,
  share           = "t0",
  hierarchy       = "blocked",
  extra_mu        = MIX_EFFECT_MU,
  extra_sd        = MIX_EFFECT_SD,
  n_chains        = 2L,
  functions       = list(CueAtLoc = CueAtLoc, TargetAtLoc = TargetAtLoc)
)


test_that("real EMC2 3.5.0 builds, simulates, and evaluates likelihoods for a blocked Mixture-LBA model", {
  expect_valid_emc(mix_emc, 2L)
  expect_prior_mean(mix_emc, "pi", PI_MU)
  expect_prior_mean(mix_emc, "t0", T0_MU)
  expect_prior_mean(mix_emc, "v_fast", V_BASELINE_MU)
  expect_prior_mean(mix_emc, "v_late", V_BASELINE_MU)
  expect_equal(length(unique(mix_emc[[1L]]$par_group)), 3L)

  design_obj <- extract_design(mix_emc)
  expect_false("mixture_component" %in% names(design_obj$Ffactors))
  expect_false("mixture_component" %in% names(mix_emc[[1L]]$data[[1L]]))
  sp_names   <- names(emc_sampled_pars(design_obj))
  defaults   <- .mixture_default_priors("t0")$mu
  all_mu     <- c(defaults, MIX_EFFECT_MU)
  mu_vec     <- all_mu[sp_names]
  Sigma_mat  <- diag(0.05, length(mu_vec))
  dimnames(Sigma_mat) <- list(sp_names, sp_names)

  sim_res <- simulate_recovery_data(
    mix_emc,
    group_params  = list(mu = mu_vec, Sigma = Sigma_mat),
    template_data = mix_fixture_data,
    seed          = 2026L
  )
  expect_equal(nrow(sim_res$data), nrow(mix_fixture_data))
  expect_true(all(is.finite(sim_res$data$rt) & sim_res$data$rt >= EMC2_LBA_MIN_T0))
  expect_identical(sim_res$data$cue_rt, sim_res$data$rt)
  expect_true("mixture_component" %in% names(sim_res$data))
  expect_setequal(as.character(unique(sim_res$data$mixture_component)), c("fast", "late"))

  # Evaluate EMC2's internal proposal likelihood manager on subject 1's compressed dadm
  dadm1     <- mix_emc[[1L]]$data[[1L]]
  model_fn  <- mix_emc[[1L]]$model
  model_obj <- model_fn()
  proposals <- rbind(mu_vec, mu_vec + 0.05)
  calc_mgr  <- get("calc_ll_manager", envir = asNamespace("EMC2"))
  lls       <- calc_mgr(proposals, dadm = dadm1, model = model_fn)
  expect_length(lls, 2L)
  expect_true(all(is.finite(lls)))

  pars_mat <- .emc2_pars_matrix_fn()(mu_vec, dadm1, model_obj)
  per_tr   <- log_lik_per_trial(pars_mat, dadm1, model_obj)
  expect_equal(length(per_tr), length(attr(dadm1, "expand")))
  expect_equal(sum(per_tr), lls[[1L]])
})
