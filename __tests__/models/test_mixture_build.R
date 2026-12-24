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


test_that("real EMC2 3.5.0: rebuilds Mixture-LBA on truncated simulated recovery data and builds full share = c('t0', 'A', 'B') with custom par_groups", {
  design_obj <- extract_design(mix_emc)
  sp_names   <- names(emc_sampled_pars(design_obj))
  all_mu     <- c(.mixture_default_priors("t0")$mu, MIX_EFFECT_MU)
  mu_vec     <- all_mu[sp_names]
  Sigma_mat  <- diag(0.01, length(mu_vec))
  dimnames(Sigma_mat) <- list(sp_names, sp_names)

  # Simulate truncated recovery data (carries mixture_component) and rebuild via build_mixture_lba_model()
  sim_trunc <- simulate_recovery_data(
    mix_emc,
    group_params  = list(mu = mu_vec, Sigma = Sigma_mat),
    template_data = mix_fixture_data,
    seed          = 2027L,
    rt_window     = CUE_LOCKED_WINDOW
  )
  expect_true("mixture_component" %in% names(sim_trunc$data))
  expect_true(all(sim_trunc$data$rt >= CUE_LOCKED_WINDOW[1] & sim_trunc$data$rt <= CUE_LOCKED_WINDOW[2]))

  rebuilt <- build_mixture_lba_model(
    data            = sim_trunc$data,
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
  expect_valid_emc(rebuilt, 2L)
  expect_identical(names(emc_sampled_pars(extract_design(rebuilt))), sp_names)
  expect_identical(rebuilt[[1L]]$par_group, mix_emc[[1L]]$par_group)
  expect_false("mixture_component" %in% names(extract_design(rebuilt)$Ffactors))

  calc_mgr <- get("calc_ll_manager", envir = asNamespace("EMC2"))
  ll_reb   <- calc_mgr(rbind(mu_vec), dadm = rebuilt[[1L]]$data[[1L]], model = rebuilt[[1L]]$model)
  expect_true(is.finite(ll_reb[[1L]]))

  # Full share = c("t0", "A", "B") with ordered search_difficulty on B and custom list par_groups
  sh_mu <- c(v_late_TargetAtLocTRUE = 1.4, B_search_difficultyMIXED = 0.1, B_search_difficultyDIFFICULT = 0.2)
  sh_sd <- setNames(rep(0.5, length(sh_mu)), names(sh_mu))
  full_shared <- build_mixture_lba_model(
    data            = mix_fixture_data,
    v_fast_formula  = v_fast ~ 1,
    sv_fast_formula = sv_fast ~ 1,
    v_late_formula  = v_late ~ TargetAtLoc,
    sv_late_formula = sv_late ~ 1,
    B_formula       = B ~ search_difficulty,
    pi_formula      = pi ~ 1,
    share           = c("t0", "A", "B"),
    par_groups      = list(c("v_fast"), c("v_late", "v_late_TargetAtLocTRUE"),
                           c("B", "B_search_difficultyMIXED", "B_search_difficultyDIFFICULT", "A", "t0", "pi")),
    extra_mu        = sh_mu,
    extra_sd        = sh_sd,
    n_chains        = 2L,
    functions       = list(TargetAtLoc = TargetAtLoc)
  )
  expect_valid_emc(full_shared, 2L)
  expect_equal(length(unique(full_shared[[1L]]$par_group)), 3L)
  sp_sh <- names(emc_sampled_pars(extract_design(full_shared)))
  mu_sh <- c(.mixture_default_priors(c("t0", "A", "B"))$mu, sh_mu)[sp_sh]
  ll_sh <- calc_mgr(rbind(mu_sh), dadm = full_shared[[1L]]$data[[1L]], model = full_shared[[1L]]$model)
  expect_true(is.finite(ll_sh[[1L]]))
})


test_that("R/eval/ppc.R driver: fails fast on mixed clocks before I/O and writes bimodal rt_density outputs for a cue-locked mixture model", {
  script_dir   <- withr::local_tempdir()
  ppc_rds_dir  <- withr::local_tempdir()
  eval_out_bad <- file.path(withr::local_tempdir(), "should_not_exist")
  eval_out_ok  <- withr::local_tempdir()

  writeLines(c("MODEL_NAME <- 'm_search'"), file.path(script_dir, "m_search.R"))
  writeLines(c("MODEL_NAME <- 'm_cue'", "MODEL_DATA_ARGS <- list(time_base = 'cue')"),
             file.path(script_dir, "m_cue.R"))

  # Mixed search + cue MODEL_NAMES fails fast before creating PPC_EVAL_DIR or reading .rds draws.
  # Bindings placed on bad_env / ok_env shadow globalenv(), surviving source_root() calls inside ppc.R.
  bad_env <- new.env(parent = globalenv())
  bad_env$MODEL_NAMES       <- c("m_search", "m_cue")
  bad_env$MODEL_SCRIPT_DIR  <- script_dir
  bad_env$PPC_MODELS_DIR    <- ppc_rds_dir
  bad_env$PPC_EVAL_DIR      <- eval_out_bad
  bad_env$check_model_names <- function(...) invisible(TRUE)
  expect_error(
    suppressMessages(sys.source(file.path(ROOT, "R", "eval", "ppc.R"), envir = bad_env)),
    "different time_base clocks"
  )
  expect_false(dir.exists(eval_out_bad))

  # End-to-end cue-locked Mixture-LBA PPC driver run
  design_obj <- extract_design(mix_emc)
  sp_names   <- names(emc_sampled_pars(design_obj))
  mu_vec     <- c(.mixture_default_priors("t0")$mu, MIX_EFFECT_MU)[sp_names]
  Sigma_mat  <- diag(0.01, length(mu_vec))
  dimnames(Sigma_mat) <- list(sp_names, sp_names)

  draws <- lapply(1:4, function(k) {
    simulate_recovery_data(
      mix_emc,
      group_params  = list(mu = mu_vec, Sigma = Sigma_mat),
      template_data = mix_fixture_data,
      seed          = 3100L + k
    )$data
  })
  saveRDS(draws, file.path(ppc_rds_dir, "261223_m_cue_ppc.rds"))

  ok_env <- new.env(parent = globalenv())
  ok_env$MODEL_NAMES       <- "m_cue"
  ok_env$MODEL_SCRIPT_DIR  <- script_dir
  ok_env$PPC_MODELS_DIR    <- ppc_rds_dir
  ok_env$PPC_EVAL_DIR      <- eval_out_ok
  ok_env$check_model_names <- function(...) invisible(TRUE)
  ok_env$load_model_data   <- function(script) mix_fixture_data

  has_gg <- requireNamespace("ggplot2", quietly = TRUE)
  if (!has_gg) {
    noop <- function(...) NULL
    ok_env$plot_ppc_dist_stats      <- noop
    ok_env$plot_ppc_choice          <- noop
    ok_env$plot_ppc_qpf             <- noop
    ok_env$plot_ppc_qpf_by_response <- noop
    ok_env$plot_ppc_cdf             <- noop
    ok_env$plot_ppc_rt_density      <- noop
    ok_env$save_ggplot_png          <- noop
  }

  suppressWarnings(suppressMessages(sys.source(file.path(ROOT, "R", "eval", "ppc.R"), envir = ok_env)))

  expect_true(file.exists(file.path(eval_out_ok, "ppc_rt_density.csv")))
  expect_true(file.exists(file.path(eval_out_ok, "ppc_rt_density.rds")))
  dens_rds <- readRDS(file.path(eval_out_ok, "ppc_rt_density.rds"))
  expect_setequal(unique(dens_rds$component), c("total", "fast", "late"))
  for (ex in unique(dens_rds$experiment)) {
    tot <- dens_rds[dens_rds$experiment == ex & dens_rds$component == "total", ]
    expect_equal(sum(tot$obs_density * (tot$bin_hi - tot$bin_lo)), 1.0)
  }
  if (has_gg) {
    expect_true(file.exists(file.path(eval_out_ok, "ppc_rt_density.png")))
    expect_gt(file.info(file.path(eval_out_ok, "ppc_rt_density.png"))$size, 0)
  }
})
