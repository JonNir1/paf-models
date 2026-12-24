#' =============================================================================
#' Level-1 unit tests for the Fast/Late Mixture LBA framework (no EMC2 required).
#' =============================================================================

library(testthat)

ROOT <- Sys.getenv("PAF_REPO_ROOT", unset = getwd())
source(file.path(ROOT, "R", "utils.R"))
source_root("R/fit/helpers/build_model.R")
source(file.path(ROOT, "__tests__", "fixtures", "common.R"))


# Synthetic closed-form LBA stand-ins for L1 tests:
# Density is positive only when rt > t0 and b >= A, scaling deterministically
# with (v, b, rt - t0) so analytical trial mixture likelihoods are exact.
.mock_dLBA <- function(rt, pars, posdrift = TRUE) {
  dt <- rt - pars[, "t0"]
  ok <- is.finite(dt) & dt > 0 & pars[, "b"] >= pars[, "A"]
  out <- numeric(length(dt))
  out[ok] <- pmax(0, 0.2 * pars[ok, "v"] * exp(-dt[ok] / pars[ok, "b"]))
  out
}

.mock_pLBA <- function(rt, pars, posdrift = TRUE) {
  dt <- rt - pars[, "t0"]
  ok <- is.finite(dt) & dt > 0 & pars[, "b"] >= pars[, "A"]
  out <- numeric(length(dt))
  out[ok] <- pmin(0.95, 1 - exp(-0.3 * pars[ok, "v"] * dt[ok] / pars[ok, "b"]))
  out
}

.mk_mix_dadm <- function(rts, winners, n_acc = 4L, expand = seq_along(rts)) {
  n_tr <- length(rts)
  lR   <- rep(seq_len(n_acc), n_tr)
  w_rep <- rep(winners, each = n_acc)
  df <- data.frame(
    rt     = rep(rts, each = n_acc),
    R      = factor(w_rep, levels = seq_len(n_acc)),
    lR     = factor(lR, levels = seq_len(n_acc)),
    winner = lR == w_rep
  )
  attr(df, "expand") <- expand
  df
}


test_that("make_mixture_lba: trial_log_likelihood matches analytical mixture, zeroes late race pre-search, and honours expand", {
  local_mocks(emc_dLBA = .mock_dLBA, emc_pLBA = .mock_pLBA)
  m <- make_mixture_lba(soa = 0.15)()

  expect_identical(m$type, "RACE")
  expect_null(m$c_name)
  expect_true(m$is_mixture)
  expect_identical(m$time_base, "cue")

  # Trial 1: pre-search (0.12 s -> dt_late = -0.03 <= t0_late, so L_late == 0).
  # Trial 2: post-search (0.40 s -> both fast and late races have positive density).
  dadm <- .mk_mix_dadm(rts = c(0.12, 0.40), winners = c(1L, 3L), expand = c(1L, 2L, 1L))
  raw_pars <- cbind(
    v_fast  = rep(c(3.0, 1.0, 1.0, 1.0), 2),
    sv_fast = 1.0,
    B_fast  = 0.8,
    A_fast  = 0.4,
    t0_fast = 0.06,
    v_late  = rep(c(0.8, 0.8, 3.5, 0.8), 2),
    sv_late = 1.0,
    B_late  = 1.1,
    A_late  = 0.5,
    t0_late = 0.07,
    pi      = rep(c(0.25, 0.30), each = 4)
  )
  pars <- m$Ttransform(raw_pars, dadm)

  # Independent manual calculation for each trial
  p_fast <- cbind(v = pars[, "v_fast"], sv = 1, b = 1.2, A = 0.4, t0 = 0.06)
  p_late <- cbind(v = pars[, "v_late"], sv = 1, b = 1.6, A = 0.5, t0 = 0.07)

  L_race <- function(idx, rt_val, pm) {
    w_row <- idx[dadm$winner[idx]]
    l_row <- idx[!dadm$winner[idx]]
    .mock_dLBA(rt_val, pm[w_row, , drop = FALSE]) *
      prod(1 - .mock_pLBA(rep(rt_val, length(l_row)), pm[l_row, , drop = FALSE]))
  }

  L1_fast <- L_race(1:4, 0.12, p_fast)
  L1_late <- L_race(1:4, 0.12 - 0.15, p_late)
  expect_equal(L1_late, 0)
  expected_ll1 <- log(0.25 * L1_fast)

  L2_fast <- L_race(5:8, 0.40, p_fast)
  L2_late <- L_race(5:8, 0.40 - 0.15, p_late)
  expect_gt(L2_late, 0)
  expected_ll2 <- log(0.30 * L2_fast + 0.70 * L2_late)

  got_trials <- m$trial_log_likelihood(pars, dadm)
  expect_equal(got_trials, c(expected_ll1, expected_ll2, expected_ll1))
  expect_equal(m$log_likelihood(pars, dadm, m), sum(got_trials))

  # Posterior fast responsibility is identically 1 on pre-search trial 1
  probs <- m$trial_fast_prob(pars, dadm)
  expect_equal(probs[1], 1)
  expect_equal(probs[2], (0.30 * L2_fast) / (0.30 * L2_fast + 0.70 * L2_late))

  # Boundary pi = 0 and pi = 1 evaluate without NaN warnings; pi = 0 clamps pre-search trial 1 to min_ll
  pars_zero <- pars; pars_zero[, "pi"] <- 0
  min_ll <- log(1e-10)
  expect_no_warning(ll_z <- m$trial_log_likelihood(pars_zero, dadm, min_ll = min_ll))
  expect_equal(ll_z, c(min_ll, log(L2_late), min_ll))

  # Uncompressed dadm (attr(dadm, "expand") == NULL) and extreme negative log-densities (-900) without underflow
  dadm_uncomp <- dadm; attr(dadm_uncomp, "expand") <- NULL
  expect_equal(m$trial_log_likelihood(pars, dadm_uncomp), c(expected_ll1, expected_ll2))
  lse <- .mix_log_sum_exp(-900, -902, 0.30, TRUE)
  expect_equal(lse$ll_mix, -900 + log(0.30 + 0.70 * exp(-2)))

  # Variable-accumulator RACE = 3 on a 4-accumulator dadm: out-of-race lR = 4 contributes log(1) = 0, not min_ll
  dadm_race3 <- .mk_mix_dadm(rts = 0.40, winners = 1L, expand = 1L)
  dadm_race3$RACE <- factor(rep(3L, 4))
  pars_r3 <- pars[5:8, , drop = FALSE]
  attr(pars_r3, "ok") <- c(TRUE, TRUE, TRUE, FALSE)   # out-of-race lR = 4 out-of-bounds must not invalidate trial
  L_r3 <- function(rt_val, pm) {
    .mock_dLBA(rt_val, pm[1, , drop = FALSE]) *
      prod(1 - .mock_pLBA(rep(rt_val, 2), pm[2:3, , drop = FALSE]))
  }
  exp_r3 <- log(0.30 * L_r3(0.40, p_fast[5:8, ]) + 0.70 * L_r3(0.40 - 0.15, p_late[5:8, ]))
  expect_equal(m$trial_log_likelihood(pars_r3, dadm_race3), exp_r3)

  # Varying pi across accumulators within a trial fails loudly
  pars_bad_pi <- pars; pars_bad_pi[1, "pi"] <- 0.9
  expect_error(m$trial_log_likelihood(pars_bad_pi, dadm), "varies across accumulators")

  # PSOCK / RDS isolation: unserialized factory works when globalenv() lacks mixture_lba.R helpers
  mix_fn_rt <- unserialize(serialize(make_mixture_lba(soa = 0.15), NULL))
  expect_identical(parent.env(parent.env(environment(mix_fn_rt))), baseenv())
  helper_nms <- c(".mix_col", ".component_pars", ".race_ll_unique", ".mix_log_sum_exp")
  saved_helpers <- mget(helper_nms, envir = globalenv(), ifnotfound = list(NULL))
  rm(list = intersect(helper_nms, ls(globalenv(), all.names = TRUE)), envir = globalenv())
  on.exit({
    for (nm in names(saved_helpers)) {
      if (!is.null(saved_helpers[[nm]])) assign(nm, saved_helpers[[nm]], envir = globalenv())
    }
  }, add = TRUE)
  m_isolated <- mix_fn_rt()
  pars_iso   <- m_isolated$Ttransform(raw_pars, dadm)
  expect_equal(m_isolated$trial_log_likelihood(pars_iso, dadm),
               c(expected_ll1, expected_ll2, expected_ll1))
  expect_equal(m_isolated$trial_fast_prob(pars_iso, dadm)[1], 1)
})


test_that("make_mixture_lba(share): ties shared t0/A/B parameters across races and rejects non-shareable names", {
  local_mocks(emc_dLBA = .mock_dLBA, emc_pLBA = .mock_pLBA)
  m_shared <- make_mixture_lba(share = c("t0", "A"))()

  expect_setequal(
    names(m_shared$p_types),
    c("v_fast", "sv_fast", "B_fast", "A", "t0", "v_late", "sv_late", "B_late", "pi")
  )
  expect_identical(names(m_shared$bound$exception), "A")

  dadm <- .mk_mix_dadm(rts = 0.35, winners = 2L)
  raw_shared <- cbind(
    v_fast = 1.5, sv_fast = 1, B_fast = 0.7,
    A = 0.3, t0 = 0.065,
    v_late = 2.5, sv_late = 1, B_late = 1.2,
    pi = rep(0.4, 4)
  )
  p_sh <- m_shared$Ttransform(raw_shared, dadm)
  expect_equal(unname(p_sh[, "b_fast"]), rep(1.0, 4))
  expect_equal(unname(p_sh[, "b_late"]), rep(1.5, 4))

  # Must match the unshared factory when *_fast and *_late equal the shared values
  m_sep <- make_mixture_lba()()
  raw_sep <- cbind(
    v_fast = 1.5, sv_fast = 1, B_fast = 0.7, A_fast = 0.3, t0_fast = 0.065,
    v_late = 2.5, sv_late = 1, B_late = 1.2, A_late = 0.3, t0_late = 0.065,
    pi = rep(0.4, 4)
  )
  expect_equal(
    m_shared$trial_log_likelihood(p_sh, dadm),
    m_sep$trial_log_likelihood(m_sep$Ttransform(raw_sep, dadm), dadm)
  )

  for (bad in list("v", "sv", "pi", "v_fast", c("t0", "t0"), NA_character_)) {
    expect_error(make_mixture_lba(share = bad), "make_mixture_lba")
  }
})


test_that("make_mixture_lba()$rfun: mixes fast (t = 0) and late (t = soa + rLBA) RTs and tags mixture_component", {
  # Deterministic stand-in: fast draws always pick loc 2 at 0.11 s; late draws pick loc 4 at 0.22 s (+0.15 = 0.37 s).
  local_mocks(emc_rLBA = function(lR, pars, posdrift = TRUE, ok = rep(TRUE, length(lR))) {
    n_tr <- length(lR) / length(levels(lR))
    is_fast_call <- all(abs(pars[, "v"] - 9) < 1e-9)
    data.frame(
      R  = factor(rep(if (is_fast_call) "2" else "4", n_tr), levels = levels(lR)),
      rt = rep(if (is_fast_call) 0.11 else 0.22, n_tr)
    )
  })

  m <- make_mixture_lba(soa = 0.15)()
  n_trials <- 200L
  data <- data.frame(lR = factor(rep(1:4, n_trials), levels = 1:4))
  raw_pars <- cbind(
    v_fast = 9, sv_fast = 1, B_fast = 0.8, A_fast = 0.2, t0_fast = 0.06,
    v_late = 2, sv_late = 1, B_late = 1.0, A_late = 0.2, t0_late = 0.06,
    pi     = rep(0.25, 4 * n_trials)
  )
  pars <- m$Ttransform(raw_pars, data)

  set.seed(42L)
  sim <- m$rfun(data, pars)
  expect_identical(nrow(sim), n_trials)
  expect_named(sim, c("R", "rt", "mixture_component"))
  expect_identical(levels(sim$mixture_component), c("fast", "late"))

  fast_mask <- sim$mixture_component == "fast"
  expect_true(all(sim$rt[fast_mask] == 0.11 & as.character(sim$R[fast_mask]) == "2"))
  expect_true(all(abs(sim$rt[!fast_mask] - 0.37) < 1e-12 & as.character(sim$R[!fast_mask]) == "4"))
  expect_gt(mean(fast_mask), 0.15)
  expect_lt(mean(fast_mask), 0.35)

  # Bound violation on accumulator 2 (not just accumulator 1) invalidates the trial: R, rt, and mixture_component all NA
  d1 <- data.frame(lR = factor(1:4, levels = 1:4))
  p1 <- pars[1:4, , drop = FALSE]
  attr(p1, "ok") <- c(TRUE, FALSE, TRUE, TRUE)
  sim_bad <- m$rfun(d1, p1)
  expect_true(is.na(sim_bad$R) && is.na(sim_bad$rt) && is.na(sim_bad$mixture_component))

  # Variable-accumulator RACE = 3 masks out-of-race lR = 4 (`ok[4] == FALSE` and `pars[4, ] == NA`)
  seen_ok   <- NULL
  seen_na4  <- NULL
  local_mocks(emc_rLBA = function(lR, pars, posdrift = TRUE, ok = rep(TRUE, length(lR))) {
    seen_ok  <<- ok
    seen_na4 <<- all(is.na(pars[4, ]))
    data.frame(R = factor("2", levels = levels(lR)), rt = 0.11)
  })
  d_r3 <- data.frame(lR = factor(1:4, levels = 1:4), RACE = factor(rep(3L, 4)))
  p_r3 <- pars[1:4, , drop = FALSE]; p_r3[, "pi"] <- 1
  attr(p_r3, "ok") <- c(TRUE, TRUE, TRUE, FALSE)
  sim_r3 <- m$rfun(d_r3, p_r3)
  expect_identical(seen_ok, c(TRUE, TRUE, TRUE, FALSE))
  expect_true(seen_na4)
  expect_identical(as.character(sim_r3$mixture_component), "fast")
})


test_that("build_mixture_lba_model: enforces trial-level pi_formula and cue clock, seeds priors + MIXTURE_CONSTANTS, and partitions blocked par_groups", {
  sampled <- c("v_fast", "v_fast_CueAtLocLARGE", "B_fast", "A", "t0",
               "v_late", "v_late_TargetAtLocTRUE", "B_late", "pi", "pi_cue_sizeLARGE")
  design_rec <- call_recorder(function(...) "mix_design")
  prior_rec  <- call_recorder(function(...) "mix_prior")
  emc_rec    <- call_recorder(function(...) "mix_emc")
  local_mocks(
    emc_design       = design_rec$fn,
    emc_sampled_pars = function(d) setNames(rep(0, length(sampled)), sampled),
    emc_prior        = prior_rec$fn,
    emc_make_emc     = emc_rec$fn
  )

  cue_data <- structure(data.frame(rt = c(0.10, 0.35)), time_base = "cue")
  eff_mu   <- c(v_fast_CueAtLocLARGE = 0.8, v_late_TargetAtLocTRUE = 1.4, pi_cue_sizeLARGE = 0.2)
  eff_sd   <- c(v_fast_CueAtLocLARGE = 1.0, v_late_TargetAtLocTRUE = 1.0, pi_cue_sizeLARGE = 0.5)

  out <- build_mixture_lba_model(
    data            = cue_data,
    v_fast_formula  = v_fast ~ CueAtLoc,
    sv_fast_formula = sv_fast ~ 1,
    B_fast_formula  = B_fast ~ 1,
    v_late_formula  = v_late ~ TargetAtLoc,
    sv_late_formula = sv_late ~ 1,
    B_late_formula  = B_late ~ 1,
    pi_formula      = pi ~ cue_size,
    share           = c("t0", "A"),
    extra_mu        = eff_mu,
    extra_sd        = eff_sd,
    n_chains        = 3L
  )
  expect_identical(out, "mix_emc")

  d_args <- design_rec$calls()[[1L]]
  expect_identical(d_args$constants, MIXTURE_CONSTANTS)
  expect_identical(d_args$model()$share, c("t0", "A"))

  p_args <- prior_rec$calls()[[1L]]
  expect_equal(p_args$mu_mean[["pi"]], PI_MU)
  expect_equal(p_args$mu_sd[["pi"]],   PI_SD)
  expect_equal(p_args$mu_mean[["t0"]], T0_MU)
  expect_equal(p_args$mu_mean[["v_late_TargetAtLocTRUE"]], 1.4)

  # Default hierarchy = "blocked": fast (1), shared/pi (2), late (3) in order of first appearance
  e_args <- emc_rec$calls()[[1L]]
  expect_identical(e_args$par_groups, c(1L, 1L, 1L, 2L, 2L, 3L, 3L, 3L, 2L, 2L))

  # hierarchy = "standard" omits par_groups
  build_mixture_lba_model(
    data = cue_data, v_fast_formula = v_fast ~ CueAtLoc, sv_fast_formula = sv_fast ~ 1,
    B_fast_formula = B_fast ~ 1, v_late_formula = v_late ~ TargetAtLoc,
    sv_late_formula = sv_late ~ 1, B_late_formula = B_late ~ 1,
    pi_formula = pi ~ cue_size, share = c("t0", "A"), hierarchy = "standard",
    extra_mu = eff_mu, extra_sd = eff_sd
  )
  expect_null(emc_rec$calls()[[2L]]$par_groups)

  # Guardrails: accumulator-level pi_formula (including transitive custom wrappers), missing/search time_base,
  # rt != cue_rt mismatch, simulated mixture_component stripping, and mismatched share args
  IndirectWrapper <- function(df) TargetAtLoc(df)
  custom_fns <- c(LBA_FUNCTIONS, list(IndirectWrapper = IndirectWrapper))
  for (bad_pi in list(pi ~ CueAtLoc, pi ~ lR, pi ~ PrevTargetAtLoc + cue_size, pi ~ IndirectWrapper)) {
    expect_error(
      build_mixture_lba_model(
        data = cue_data, v_fast_formula = v_fast ~ 1, sv_fast_formula = sv_fast ~ 1,
        B_fast_formula = B_fast ~ 1, v_late_formula = v_late ~ 1,
        sv_late_formula = sv_late ~ 1, B_late_formula = B_late ~ 1,
        pi_formula = bad_pi, functions = custom_fns
      ),
      "trial-level"
    )
  }

  # Rejects both explicit "search" and missing NULL time_base, plus rt != cue_rt
  for (bad_df in list(
    structure(data.frame(rt = c(0.10, 0.35)), time_base = "search"),
    data.frame(rt = c(0.10, 0.35)),
    structure(data.frame(rt = c(0.10, 0.20), cue_rt = c(0.25, 0.35)), time_base = "cue")
  )) {
    expect_error(
      build_mixture_lba_model(
        data = bad_df, v_fast_formula = v_fast ~ 1, sv_fast_formula = sv_fast ~ 1,
        B_fast_formula = B_fast ~ 1, v_late_formula = v_late ~ 1,
        sv_late_formula = sv_late ~ 1, B_late_formula = B_late ~ 1
      ),
      "time_base|cue_rt"
    )
  }

  # Simulated `mixture_component` is stripped before emc_design / emc_make_emc, and forbidden in formulas
  sim_with_comp <- structure(
    data.frame(rt = c(0.10, 0.35), mixture_component = factor(c("fast", "late"))),
    time_base = "cue"
  )
  build_mixture_lba_model(
    data = sim_with_comp, v_fast_formula = v_fast ~ CueAtLoc, sv_fast_formula = sv_fast ~ 1,
    B_fast_formula = B_fast ~ 1, v_late_formula = v_late ~ TargetAtLoc,
    sv_late_formula = sv_late ~ 1, B_late_formula = B_late ~ 1,
    pi_formula = pi ~ cue_size, share = c("t0", "A"),
    extra_mu = eff_mu, extra_sd = eff_sd
  )
  expect_false("mixture_component" %in% names(design_rec$calls()[[3L]]$data))
  expect_false("mixture_component" %in% names(emc_rec$calls()[[3L]][[1L]]))
  expect_equal(emc_rec$calls()[[3L]]$rt_resolution, 0.001)
  expect_error(
    build_mixture_lba_model(
      data = sim_with_comp, v_fast_formula = v_fast ~ 1, sv_fast_formula = sv_fast ~ 1,
      B_fast_formula = B_fast ~ 1, v_late_formula = v_late ~ 1,
      sv_late_formula = sv_late ~ 1, B_late_formula = B_late ~ 1,
      pi_formula = pi ~ mixture_component
    ),
    "mixture_component"
  )

  expect_error(
    build_mixture_lba_model(
      data = cue_data, v_fast_formula = v_fast ~ 1, sv_fast_formula = sv_fast ~ 1,
      B_fast_formula = B_fast ~ 1, v_late_formula = v_late ~ 1,
      sv_late_formula = sv_late ~ 1, B_late_formula = B_late ~ 1,
      share = "t0", t0_fast_formula = t0_fast ~ 1
    ),
    "in `share`"
  )
})


test_that("extract_group_params and sync_cue_rt: reconstruct block-diagonal Sigma and preserve cue-locked RTs without double-adding SOA", {
  source_root("R/fit/helpers/recovery.R")

  # 4 parameters in 3 blocks: {p1, p2}, {p3}, {p4} -> only p2.p1 correlation exists in EMC2 output
  pars <- c("v_fast", "B_fast", "v_late", "pi")
  as_chains <- function(m, nms) {
    colnames(m) <- nms
    list(m[1:2, , drop = FALSE], m[3:4, , drop = FALSE])
  }
  mu_m  <- matrix(c(1, 2, 3, 0), nrow = 4, ncol = 4, byrow = TRUE)
  var_m <- matrix(c(1, 4, 9, 1), nrow = 4, ncol = 4, byrow = TRUE)
  cor_m <- matrix(c(0.5, 0.5, 0.5, 0.5), nrow = 4, ncol = 1)

  local_mocks(emc_get_pars = function(model, selection, ...) {
    switch(selection,
           mu          = as_chains(mu_m, pars),
           sigma2      = as_chains(var_m, pars),
           correlation = as_chains(cor_m, "B_fast.v_fast"))
  })
  blocked_fit <- list(list(par_group = c(1L, 1L, 2L, 3L)))
  gp <- extract_group_params(blocked_fit)

  expected_S <- diag(c(1, 4, 9, 1))
  expected_S[2, 1] <- expected_S[1, 2] <- 0.5 * sqrt(1) * sqrt(4)
  dimnames(expected_S) <- list(pars, pars)
  expect_equal(gp$Sigma, expected_S)

  # Missing a within-block correlation still fails loudly
  bad_fit <- list(list(par_group = c(1L, 1L, 2L, 2L)))
  expect_error(extract_group_params(bad_fit), "missing within-block pairs: pi.v_late")

  # All-singleton par_group (0 correlations) skips emc_get_pars("correlation") and emc_check("correlation")
  source_root("R/eval/helpers/convergence.R")
  local_mocks(
    emc_get_pars = function(model, selection, ...) {
      if (selection == "correlation") stop("correlation must not be queried when all blocks are singletons")
      switch(selection, mu = as_chains(mu_m, pars), sigma2 = as_chains(var_m, pars))
    },
    emc_check = function(model, selection, ...) {
      if ("correlation" %in% selection) stop("correlation must not be checked when all blocks are singletons")
      blk <- matrix(c(1.01, 600), nrow = 2, ncol = 4, dimnames = list(c("Rhat", "ESS"), pars))
      list(mu = blk, sigma2 = blk, alpha = list(s1 = blk))
    }
  )
  diag_fit <- list(list(par_group = 1:4))
  gp_diag  <- extract_group_params(diag_fit)
  expect_equal(gp_diag$Sigma, structure(diag(c(1, 4, 9, 1)), dimnames = list(pars, pars)))

  conv_tbl <- add_convergence_verdict(create_convergence_table(list(m_diag = diag_fit)))
  cor_row  <- conv_tbl[conv_tbl$group == "correlation", ]
  expect_equal(cor_row$n_params, 0)
  expect_identical(cor_row$verdict, "descriptive")
  expect_false(is.nan(cor_row$p_rhat_gt_1.1))

  sum_diag <- run_summary_diagnostics(diag_fit, default_convergence_criteria("standard"))
  expect_false(is.null(sum_diag))
  expect_equal(sum_diag$groups$mu$max_rhat, 1.01)

  # sync_cue_rt: cue-locked models set cue_rt == rt (no +0.15 double shift); search-locked adds +0.15
  sim_cue <- structure(data.frame(subjects = c("s1", "s2"), rt = c(0.11, 0.38), cue_rt = c(9, 9)),
                       time_base = "cue")
  synced_cue <- sync_cue_rt(sim_cue)
  expect_identical(synced_cue$cue_rt, synced_cue$rt)
  expect_identical(attr(synced_cue, "time_base"), "cue")

  cut_cue <- truncate_to_window(synced_cue, CUE_LOCKED_WINDOW)
  expect_identical(attr(cut_cue$data, "time_base"), "cue")
})


test_that("log_lik_per_trial delegates to mixture $trial_log_likelihood and posterior_mixture_prob separates pre-search fast from late trials", {
  source_root("R/eval/helpers/gof.R")
  source_root("R/eval/helpers/mixture.R")
  local_mocks(emc_dLBA = .mock_dLBA, emc_pLBA = .mock_pLBA)

  mix_fn    <- make_mixture_lba(soa = 0.15)
  model_obj <- mix_fn()

  # Subject s1: trial 1 pre-search (0.11 s, loc 1 = cued), trial 2 late target (0.42 s, loc 3 = target)
  dadm <- .mk_mix_dadm(rts = c(0.11, 0.42), winners = c(1L, 3L), expand = c(1L, 2L))
  dadm$subjects   <- factor(rep("s1", nrow(dadm)))
  dadm$experiment <- factor(rep("exp_2", nrow(dadm)))

  make_pars_mat <- function(p_vec, dadm_in, m_obj) {
    raw <- cbind(
      v_fast  = rep(c(p_vec[["vf_cue"]], 0.2, 0.2, 0.2), 2),
      sv_fast = 1.0,
      B_fast  = 0.5,
      A_fast  = 0.1,
      t0_fast = 0.06,
      v_late  = rep(c(0.2, 0.2, p_vec[["vl_tar"]], 0.2), 2),
      sv_late = 1.0,
      B_late  = 1.2,
      A_late  = 0.2,
      t0_late = 0.07,
      pi      = rep(pnorm(p_vec[["pi"]]), nrow(dadm_in))
    )
    m_obj$Ttransform(raw, dadm_in)
  }

  p0   <- c(vf_cue = 4.0, vl_tar = 4.5, pi = qnorm(0.20))
  pmat <- make_pars_mat(p0, dadm, model_obj)
  expect_equal(log_lik_per_trial(pmat, dadm, model_obj),
               model_obj$trial_log_likelihood(pmat, dadm))

  # Mock 2 chains x 3 draws for posterior_mixture_prob()
  draw_mat <- function(vals) {
    m <- matrix(vals, ncol = 1L, dimnames = list(NULL, "s1"))
    list(m[1:3, , drop = FALSE], m[4:6, , drop = FALSE])
  }
  local_mocks(
    .emc2_pars_matrix_fn = function() make_pars_mat,
    emc_get_pars = function(model, selection, ...) {
      list(
        vf_cue = draw_mat(rep(4.0, 6)),
        vl_tar = draw_mat(rep(4.5, 6)),
        pi     = draw_mat(qnorm(c(0.18, 0.20, 0.22, 0.19, 0.21, 0.20)))
      )
    }
  )

  fitted_mock <- list(
    list(model = mix_fn, data = list(s1 = dadm)),
    list(model = mix_fn, data = list(s1 = dadm))
  )
  resp <- posterior_mixture_prob(fitted_mock, max_samples = 6L)
  expect_identical(nrow(resp), 2L)
  expect_equal(resp$p_fast_mean[1], 1.0)     # pre-search trial: L_late == 0 -> P(fast) == 1
  expect_lt(resp$p_fast_mean[2], 0.10)       # late target-landing trial: dominated by late race
  expect_true(all(resp$p_fast_lo90 <= resp$p_fast_median & resp$p_fast_median <= resp$p_fast_hi90))

  non_mix <- list(list(model = function() list(type = "RACE"), data = list(s1 = dadm)))
  expect_error(posterior_mixture_prob(non_mix), "requires a fitted mixture LBA model")
})


test_that("compute_rt_density_table and ppc_rt_label: additive fast/late mixture sub-densities and dynamic clock axis labels", {
  source_root("R/eval/eval_config.R")
  source_root("R/eval/helpers/ppc.R")

  expect_identical(ppc_rt_label("search"), "RT from search onset (s)")
  expect_identical(ppc_rt_label(c("cue", "cue")), "RT from cue onset (s)")
  expect_error(ppc_rt_label(c("search", "cue")), "different time_base clocks")

  # PPC_EVAL_DIR is pre-settable in eval_config.R
  custom_ppc_dir <- file.path(tempdir(), "custom_ppc_eval")
  cfg_env <- new.env(parent = globalenv())
  cfg_env$PPC_EVAL_DIR <- custom_ppc_dir
  sys.source(file.path(ROOT, "R", "eval", "eval_config.R"), envir = cfg_env)
  expect_identical(cfg_env$PPC_EVAL_DIR, custom_ppc_dir)

  obs <- data.frame(
    experiment = rep(c("exp_1", "exp_2"), each = 10L),
    rt         = c(rep(0.16, 4), rep(0.36, 6), rep(0.17, 5), rep(0.38, 5)),
    stringsAsFactors = FALSE
  )
  draws <- lapply(1:6, function(i) {
    data.frame(
      experiment        = obs$experiment,
      rt                = obs$rt + (i - 3.5) * 0.002,
      mixture_component = factor(c(rep("fast", 4), rep("late", 6), rep("fast", 5), rep("late", 5)),
                                 levels = c("fast", "late")),
      stringsAsFactors  = FALSE
    )
  })

  breaks <- seq(0.05, 0.55, by = 0.05)
  dens   <- compute_rt_density_table(draws, obs, "mix_m", breaks = breaks, group_vars = "experiment")
  expect_setequal(unique(dens$component), c("total", "fast", "late"))

  for (ex in c("exp_1", "exp_2")) {
    tot <- dens[dens$experiment == ex & dens$component == "total", ]
    fst <- dens[dens$experiment == ex & dens$component == "fast", ]
    lat <- dens[dens$experiment == ex & dens$component == "late", ]
    expect_equal(sum(tot$obs_density * 0.05), 1.0)
    expect_true(all(is.na(fst$obs_density) & is.na(lat$obs_density)))
    expect_equal(fst$pred_median + lat$pred_median, tot$pred_median)
  }

  # Default breaks = NULL stays bounded to obs_data$rt even when a simulated draw has a 250 s right-tail outlier
  outlier_draws <- draws
  outlier_draws[[1L]]$rt[1L] <- 250.0
  outlier_draws[[2L]]$rt[2L] <- NA_real_
  dens_auto <- compute_rt_density_table(outlier_draws, obs, "mix_m", bin_width = 0.025, breaks = NULL)
  expect_lte(max(dens_auto$bin_hi), 0.45)
  expect_lt(nrow(dens_auto), 200L)
  # Draw 1 had 1/10 exp_1 trials at 250 s (outside [0.15, 0.40]), so in-window integral for draw 1 is 0.9
  tot_e1 <- dens_auto[dens_auto$experiment == "exp_1" & dens_auto$component == "total", ]
  expect_equal(sum(tot_e1$obs_density * 0.025), 1.0)

  skip_if_not_installed("ggplot2")
  p <- plot_ppc_rt_density(dens, time_base = "cue", group_vars = "experiment")
  expect_identical(p$labels$x, "RT from cue onset (s)")
})


test_that("build_mixture_lba_model: resolves custom list and integer par_groups, shared B/A/t0 formula pairing, and contrast overrides", {
  sampled <- c("v_fast", "B", "A", "t0", "v_late", "pi")
  design_rec <- call_recorder(function(...) "mix_design")
  prior_rec  <- call_recorder(function(...) "mix_prior")
  emc_rec    <- call_recorder(function(...) "mix_emc")
  local_mocks(
    emc_design       = design_rec$fn,
    emc_sampled_pars = function(d) setNames(rep(0, length(sampled)), sampled),
    emc_prior        = prior_rec$fn,
    emc_make_emc     = emc_rec$fn
  )

  cue_data <- structure(
    data.frame(
      rt                = c(0.11, 0.36),
      cue_size          = factor(c("SMALL", "LARGE"), levels = c("NONE", "SMALL", "MEDIUM", "LARGE"), ordered = TRUE),
      search_difficulty = factor(c("EASY", "DIFFICULT"), levels = c("EASY", "MIXED", "DIFFICULT"), ordered = TRUE)
    ),
    time_base = "cue"
  )

  # Full-coverage list par_groups (avoids EMC2::make_emc list-conversion bug) + custom contrasts merge
  build_mixture_lba_model(
    data = cue_data, v_fast_formula = v_fast ~ 1, sv_fast_formula = sv_fast ~ 1,
    v_late_formula = v_late ~ 1, sv_late_formula = sv_late ~ 1,
    B_formula = B ~ 1, share = c("t0", "A", "B"),
    par_groups = list(c("v_fast", "B"), c("v_late", "A"), c("t0", "pi")),
    contrasts  = list(cue_size = stats::contr.sum)
  )
  expect_identical(emc_rec$calls()[[1L]]$par_groups, c(1L, 1L, 2L, 3L, 2L, 3L))
  got_contrasts <- design_rec$calls()[[1L]]$contrasts
  expect_identical(got_contrasts$cue_size, stats::contr.sum)
  expect_identical(got_contrasts$search_difficulty, stats::contr.treatment)

  # Partial list par_groups assigns each remaining parameter its own singleton block
  build_mixture_lba_model(
    data = cue_data, v_fast_formula = v_fast ~ 1, sv_fast_formula = sv_fast ~ 1,
    v_late_formula = v_late ~ 1, sv_late_formula = sv_late ~ 1,
    B_formula = B ~ 1, share = c("t0", "A", "B"),
    par_groups = list(c("v_fast", "v_late"))
  )
  expect_identical(emc_rec$calls()[[2L]]$par_groups, c(1L, 2L, 3L, 4L, 1L, 5L))

  # Non-contiguous integer vector par_groups is normalised to 1..K in first-appearance order
  build_mixture_lba_model(
    data = cue_data, v_fast_formula = v_fast ~ 1, sv_fast_formula = sv_fast ~ 1,
    v_late_formula = v_late ~ 1, sv_late_formula = sv_late ~ 1,
    B_formula = B ~ 1, share = c("t0", "A", "B"),
    par_groups = c(10L, 10L, 20L, 5L, 20L, 5L)
  )
  expect_identical(emc_rec$calls()[[3L]]$par_groups, c(1L, 1L, 2L, 3L, 2L, 3L))

  # Guardrails: par_groups errors
  for (bad_pg in list(
    list(pg = list("nope"),                pat = "unknown parameter"),
    list(pg = list(c("v_fast"), c("v_fast", "B")), pat = "duplicate parameter"),
    list(pg = c(1L, 2L),                   pat = "integer vector of length 6"),
    list(pg = c(1L, 1L, NA, 2L, 2L, 3L),   pat = "integer vector of length 6")
  )) {
    expect_error(
      build_mixture_lba_model(
        data = cue_data, v_fast_formula = v_fast ~ 1, sv_fast_formula = sv_fast ~ 1,
        v_late_formula = v_late ~ 1, sv_late_formula = sv_late ~ 1,
        B_formula = B ~ 1, share = c("t0", "A", "B"), par_groups = bad_pg$pg
      ),
      bad_pg$pat
    )
  }
  expect_error(
    build_mixture_lba_model(
      data = cue_data, v_fast_formula = v_fast ~ 1, sv_fast_formula = sv_fast ~ 1,
      v_late_formula = v_late ~ 1, sv_late_formula = sv_late ~ 1,
      B_formula = B ~ 1, share = c("t0", "A", "B"), hierarchy = "standard",
      par_groups = c(1L, 1L, 2L, 2L, 3L, 3L)
    ),
    "hierarchy = 'blocked'"
  )

  # Guardrails: shared vs unshared formula pairing, wrong formula LHS, non-positive RTs, missing priors
  expect_error(
    build_mixture_lba_model(
      data = cue_data, v_fast_formula = v_fast ~ 1, sv_fast_formula = sv_fast ~ 1,
      v_late_formula = v_late ~ 1, sv_late_formula = sv_late ~ 1, share = "B"
    ),
    "`B_formula` is required"
  )
  expect_error(
    build_mixture_lba_model(
      data = cue_data, v_fast_formula = v_fast ~ 1, sv_fast_formula = sv_fast ~ 1,
      v_late_formula = v_late ~ 1, sv_late_formula = sv_late ~ 1, B_formula = B ~ 1
    ),
    "must be listed in `share`"
  )
  expect_error(
    build_mixture_lba_model(
      data = cue_data, v_fast_formula = v_fast ~ 1, sv_fast_formula = sv_fast ~ 1,
      v_late_formula = v_late ~ 1, sv_late_formula = sv_late ~ 1, B_fast_formula = B_fast ~ 1
    ),
    "`B_late_formula` is required"
  )
  expect_error(
    build_mixture_lba_model(
      data = cue_data, v_fast_formula = v_fast ~ 1, sv_fast_formula = sv_fast ~ 1,
      v_late_formula = v_late ~ 1, sv_late_formula = sv_late ~ 1,
      B_fast_formula = B ~ 1, B_late_formula = B_late ~ 1
    ),
    "LHS 'B_fast'"
  )
  expect_error(
    build_mixture_lba_model(
      data = structure(data.frame(rt = c(0, 0.3)), time_base = "cue"),
      v_fast_formula = v_fast ~ 1, sv_fast_formula = sv_fast ~ 1,
      B_fast_formula = B_fast ~ 1, v_late_formula = v_late ~ 1,
      sv_late_formula = sv_late ~ 1, B_late_formula = B_late ~ 1
    ),
    "non-positive"
  )
  local_mocks(emc_sampled_pars = function(d) c(v_fast = 0, v_fast_ghost = 0))
  expect_error(
    build_mixture_lba_model(
      data = cue_data, v_fast_formula = v_fast ~ 1, sv_fast_formula = sv_fast ~ 1,
      B_fast_formula = B_fast ~ 1, v_late_formula = v_late ~ 1,
      sv_late_formula = sv_late ~ 1, B_late_formula = B_late ~ 1
    ),
    "No prior defined for sampled parameter\\(s\\): v_fast_ghost"
  )
})


test_that("make_mixture_lba: handles exact soa + t0_late boundary, sub-t0_fast clamping, NA/not-ok rows, and single-accumulator edge cases", {
  local_mocks(emc_dLBA = .mock_dLBA, emc_pLBA = .mock_pLBA)
  for (bad_soa in list(-0.01, NA_real_, Inf, c(0.1, 0.2), "0.15")) {
    expect_error(make_mixture_lba(soa = bad_soa), "soa")
  }

  m <- make_mixture_lba(soa = 0.15)()
  min_ll <- log(1e-10)

  # Trial 1: sub-t0_fast (0.05 <= 0.06) -> both races 0 density, clamps to min_ll, fast prob falls back to pi.
  # Trial 2: exact late onset boundary (0.22 == 0.15 + 0.07) -> late density strictly 0, fast prob == 1.
  # Trial 3: just above late boundary (0.221 > 0.22) -> late density > 0, fast prob < 1.
  dadm <- .mk_mix_dadm(rts = c(0.05, 0.22, 0.221), winners = c(1L, 1L, 1L))
  raw <- cbind(
    v_fast = 2.5, sv_fast = 1, B_fast = 0.8, A_fast = 0.2, t0_fast = 0.06,
    v_late = 3.0, sv_late = 1, B_late = 0.9, A_late = 0.2, t0_late = 0.07,
    pi     = rep(0.35, nrow(dadm))
  )
  pars <- m$Ttransform(raw, dadm)

  expect_no_warning(lls <- m$trial_log_likelihood(pars, dadm, min_ll = min_ll))
  expect_equal(lls[1], min_ll)
  expect_gt(lls[2], min_ll)
  expect_gt(lls[3], lls[2])

  probs <- m$trial_fast_prob(pars, dadm)
  expect_equal(probs[1], 0.35)
  expect_equal(probs[2], 1.0)
  expect_lt(probs[3], 1.0)

  # pi = 1 ignores -Inf late log-likelihood without 0 * -Inf NaN on pre-search and post-search trials
  dadm_pi1 <- .mk_mix_dadm(rts = c(0.12, 0.35), winners = c(1L, 1L))
  pars_pi1 <- pars[1:8, , drop = FALSE]; pars_pi1[, "pi"] <- 1
  expect_no_warning(lls_pi1 <- m$trial_log_likelihood(pars_pi1, dadm_pi1, min_ll = min_ll))
  comp_pi1 <- m$component_log_likelihoods(pars_pi1, dadm_pi1)
  expect_equal(lls_pi1, comp_pi1$ll_fast)

  # NA parameter on active loser, !ok on active loser, NA rt, or NA pi each clamp cleanly to min_ll
  d1 <- .mk_mix_dadm(rts = 0.35, winners = 1L)
  p1 <- pars[1:4, , drop = FALSE]
  p_na_par <- p1; p_na_par[2, "v_late"] <- NA_real_
  p_bad_ok <- p1; attr(p_bad_ok, "ok") <- c(TRUE, FALSE, TRUE, TRUE)
  p_na_pi  <- p1; p_na_pi[, "pi"] <- NA_real_
  d_na_rt  <- .mk_mix_dadm(rts = NA_real_, winners = 1L)
  for (res in list(
    m$trial_log_likelihood(p_na_par, d1, min_ll = min_ll),
    m$trial_log_likelihood(p_bad_ok, d1, min_ll = min_ll),
    m$trial_log_likelihood(p_na_pi,  d1, min_ll = min_ll),
    m$trial_log_likelihood(p1,  d_na_rt, min_ll = min_ll)
  )) {
    expect_equal(res, min_ll)
  }

  # Single-accumulator dadm (n_acc == 1) evaluates winner density without loser matrix reshape
  dadm_1acc <- .mk_mix_dadm(rts = 0.35, winners = 1L, n_acc = 1L)
  p_1acc <- m$Ttransform(raw[1L, , drop = FALSE], dadm_1acc)
  pf1 <- cbind(v = 2.5, sv = 1, b = 1.0, A = 0.2, t0 = 0.06)
  pl1 <- cbind(v = 3.0, sv = 1, b = 1.1, A = 0.2, t0 = 0.07)
  expect_equal(
    m$trial_log_likelihood(p_1acc, dadm_1acc),
    log(0.35 * .mock_dLBA(0.35, pf1) + 0.65 * .mock_dLBA(0.20, pl1))
  )

  # rfun sets mixture_component = NA when rLBA returns non-finite RTs or RACE = 0 excludes accumulator 1
  local_mocks(emc_rLBA = function(lR, pars, posdrift = TRUE, ok = TRUE) {
    data.frame(R = factor(NA, levels = levels(lR)), rt = Inf)
  })
  sim_inf <- m$rfun(data.frame(lR = factor(1:4, levels = 1:4)), p1)
  expect_true(is.na(sim_inf$mixture_component))
  sim_r0 <- m$rfun(data.frame(lR = factor(1:4, levels = 1:4), RACE = factor(rep(0L, 4))), p1)
  expect_true(is.na(sim_r0$R) && is.na(sim_r0$rt) && is.na(sim_r0$mixture_component))
})


test_that("posterior_mixture_prob: strides draws per chain across multiple subjects, honours expand, and catches malformed inputs", {
  source_root("R/eval/helpers/mixture.R")
  local_mocks(emc_dLBA = .mock_dLBA, emc_pLBA = .mock_pLBA)

  mix_fn    <- make_mixture_lba(soa = 0.15)
  model_obj <- mix_fn()

  # Subject s1 has 2 unique trials expanded to 3 rows (c(1, 2, 1)); s2 has 2 trials; no experiment column
  dadm_s1 <- .mk_mix_dadm(rts = c(0.11, 0.42), winners = c(1L, 3L), expand = c(1L, 2L, 1L))
  dadm_s1$subjects <- factor(rep("s1", nrow(dadm_s1)))
  dadm_s2 <- .mk_mix_dadm(rts = c(0.40, 0.12), winners = c(3L, 1L), expand = c(1L, 2L))
  dadm_s2$subjects <- factor(rep("s2", nrow(dadm_s2)))

  make_pars_mat <- function(p_vec, dadm_in, m_obj) {
    raw <- cbind(
      v_fast  = rep(c(3.5, 0.4, 0.4, 0.4), nrow(dadm_in) / 4L),
      sv_fast = 1.0, B_fast = 0.6, A_fast = 0.1, t0_fast = 0.06,
      v_late  = rep(c(0.3, 0.3, 4.0, 0.3), nrow(dadm_in) / 4L),
      sv_late = 1.0, B_late = 1.0, A_late = 0.2, t0_late = 0.07,
      pi      = rep(pnorm(p_vec[["pi"]]), nrow(dadm_in))
    )
    m_obj$Ttransform(raw, dadm_in)
  }

  # 2 chains x 5 draws; max_samples = 4 -> keep_per_chain = 2 -> indices c(1, 5) per chain (rows 1, 5, 6, 10).
  # Unselected rows (2:4, 7:9) hold extreme qnorm(0.9999) sentinel that would skew p_fast_mean if sampled.
  c1 <- matrix(c(qnorm(0.20), rep(qnorm(0.9999), 3), qnorm(0.30),
                 qnorm(0.40), rep(qnorm(0.9999), 3), qnorm(0.50)),
               nrow = 5L, ncol = 2L, dimnames = list(NULL, c("s1", "s2")))
  c2 <- c1
  local_mocks(
    .emc2_pars_matrix_fn = function() make_pars_mat,
    emc_get_pars         = function(model, selection, ...) list(pi = list(c1, c2))
  )

  fitted_two <- list(
    list(model = mix_fn, data = list(s1 = dadm_s1, s2 = dadm_s2)),
    list(model = mix_fn, data = list(s1 = dadm_s1, s2 = dadm_s2))
  )
  out <- posterior_mixture_prob(fitted_two, max_samples = 4L)
  expect_identical(out$subjects, c("s1", "s1", "s1", "s2", "s2"))
  expect_identical(out$trial_idx, c(1L, 2L, 3L, 1L, 2L))
  expect_false("experiment" %in% names(out))
  expect_equal(out$p_fast_mean[c(1, 3, 5)], c(1, 1, 1))   # pre-search trials
  expect_equal(out$p_fast_mean[1], out$p_fast_mean[3])    # expanded duplicate matches
  expect_lt(out$p_fast_mean[2], 0.15)                     # sentinel 0.9999 rows were skipped
  expect_lt(out$p_fast_mean[4], 0.25)

  # Error guardrails: invalid model, unequal chain lengths, subject mismatch, worker try-error
  expect_error(posterior_mixture_prob(list()), "not a valid EMC2 model")
  local_mocks(emc_get_pars = function(...) list(pi = list(c1, c2[1:3, , drop = FALSE])))
  expect_error(posterior_mixture_prob(fitted_two, max_samples = 4L), "equal numbers of samples")

  bad_subj <- c1; colnames(bad_subj) <- c("s1", "s99")
  local_mocks(emc_get_pars = function(...) list(pi = list(bad_subj, bad_subj)))
  expect_error(posterior_mixture_prob(fitted_two, max_samples = 4L), "Subject names")

  local_mocks(
    emc_get_pars         = function(...) list(pi = list(c1, c2)),
    .emc2_pars_matrix_fn = function() function(p_vec, dadm_in, m_obj) {
      if (identical(as.character(dadm_in$subjects[1L]), "s2")) stop("boom_s2")
      make_pars_mat(p_vec, dadm_in, m_obj)
    }
  )
  expect_error(posterior_mixture_prob(fitted_two, max_samples = 4L, cores = 2L), "boom_s2")
})
