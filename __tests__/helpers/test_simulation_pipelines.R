#' =============================================================================
#' Level-1 tests: the simulation pipelines with EMC2 replaced by mocks.
#'
#'   - sample_posterior_alphas()  draw spacing, chain pooling, shape, capping
#'   - simulate_recovery_data()   Sigma vs variance_proportion branch, FALSE guard
#'   - run_ppc_simulation()       failed draws, checkpoint cadence, output name
#'   - run_recovery_fit()         extraction branch, ordering, forwarded config
#'   - extract_group_params()     Sigma reconstruction from sigma2 + correlation
#'   - extract_design()           reads the design from the model closure
#'
#' The real EMC2 calls behind these run end to end at L2 (PPC, simulate) and L3
#' (recovery refit).
#' =============================================================================

library(testthat)

ROOT <- Sys.getenv("PAF_REPO_ROOT", unset = getwd())
source(file.path(ROOT, "R", "utils.R"))
source_root("R/fit/fit_ppc_cloud.R")        # run_ppc_simulation + recovery helpers
source_root("R/fit/fit_recovery_cloud.R")   # run_recovery_fit
source(file.path(ROOT, "__tests__", "fixtures", "common.R"))

SUBJECTS <- c("s1", "s2", "s3")


# =============================================================================
# sample_posterior_alphas()
# =============================================================================

#' Parameter-keyed alpha samples, as get_pars(selection = "alpha") returns them.
#' Entry [i, s] encodes sample i and subject s so draws can be traced.
alpha_samples <- function(n_samples = 10L) {
  enc <- outer(seq_len(n_samples), seq_along(SUBJECTS) / 10, `+`)
  dimnames(enc) <- list(NULL, SUBJECTS)
  list(a = enc, b = -enc)
}

test_that("sample_posterior_alphas returns evenly spaced draws as [subjects x pars] matrices", {
  local_mocks(emc_get_pars = function(...) alpha_samples(10L))
  draws <- sample_posterior_alphas(NULL, n_draws = 4L)

  expect_length(draws, 4L)
  expect_identical(dimnames(draws[[2L]]), list(SUBJECTS, c("a", "b")))
  # round(seq(1, 10, length.out = 4)) = 1, 4, 7, 10
  expect_equal(vapply(draws, function(d) d["s1", "a"], numeric(1)), c(1, 4, 7, 10) + 0.1)
  expect_equal(unname(draws[[2L]][, "b"]), -(4 + (1:3) / 10))
})

test_that("sample_posterior_alphas pools per-chain samples before drawing", {
  pooled <- alpha_samples(10L)
  local_mocks(emc_get_pars = function(...) pooled)
  from_matrix <- sample_posterior_alphas(NULL, n_draws = 4L)

  by_chain <- lapply(pooled, function(m) list(m[1:5, ], m[6:10, ]))
  local_mocks(emc_get_pars = function(...) by_chain)
  expect_identical(sample_posterior_alphas(NULL, n_draws = 4L), from_matrix)
})

test_that("sample_posterior_alphas caps n_draws at the available samples with a warning", {
  local_mocks(emc_get_pars = function(...) alpha_samples(6L))
  expect_warning(draws <- sample_posterior_alphas(NULL, n_draws = 50L), "exceeds available")
  expect_length(draws, 6L)
})


# =============================================================================
# simulate_recovery_data()
# =============================================================================

local_simulate_mocks <- function(sim = data.frame(rt = 1), env = parent.frame()) {
  rec <- call_recorder(function(...) matrix(1, 2, 2))
  local_mocks(
    extract_design          = function(model) "design",
    emc_make_random_effects = rec$fn,
    emc_make_data           = function(...) sim,
    .frame = env
  )
  rec
}

test_that("simulate_recovery_data draws from a positive-definite Sigma via covariances", {
  sigma <- diag(c(0.1, 0.2))
  rec <- local_simulate_mocks()
  expect_no_warning(out <- simulate_recovery_data(NULL, list(mu = c(a = 1, b = 2), Sigma = sigma),
                                                  data.frame(), seed = 1L))

  args <- rec$calls()[[1L]]
  expect_identical(args$covariances, sigma)
  expect_null(args$variance_proportion)
  expect_named(out, c("data", "subject_pars"))
})

test_that("simulate_recovery_data falls back to variance_proportion = 0.2 when Sigma is unusable", {
  for (sigma in list(NULL, matrix(c(1, 2, 2, 1), 2))) {
    rec <- local_simulate_mocks()
    expect_warning(simulate_recovery_data(NULL, list(mu = c(a = 1, b = 2), Sigma = sigma),
                                          data.frame(), seed = 1L),
                   "variance_proportion")
    args <- rec$calls()[[1L]]
    expect_equal(args$variance_proportion, 0.2)
    expect_null(args$covariances)
  }
})

test_that("simulate_recovery_data stops when make_data() rejects the draws", {
  local_simulate_mocks(sim = FALSE)
  expect_error(simulate_recovery_data(NULL, list(mu = c(a = 1), Sigma = diag(1)),
                                      data.frame(), seed = 1L),
               "make_data\\(\\) returned FALSE")
})


test_that("truncate_to_window: inclusive bounds, NA rt kept, per-subject drop log, NULL window untouched, bad windows rejected", {
  d <- data.frame(subjects = c("a", "a", "a", "b", "b", "c"),
                  rt       = c(0.23, 1.0, 1.01, 0.229, NA, 0.5))
  out <- truncate_to_window(d, c(0.23, 1.0))
  expect_identical(out$data$rt, c(0.23, 1.0, NA, 0.5))                  # both bounds kept, NA kept
  expect_identical(out$dropped$subjects, c("a", "b", "c"))
  expect_identical(out$dropped$n,         c(3L, 2L, 1L))
  expect_identical(out$dropped$n_dropped, c(1L, 1L, 0L))
  expect_equal(out$dropped$frac_dropped, c(1 / 3, 1 / 2, 0))

  all_out <- truncate_to_window(d, c(5, 6))                              # nothing survives except NA
  expect_identical(nrow(all_out$data), 1L)
  expect_identical(sum(all_out$dropped$n_dropped), 5L)

  expect_identical(truncate_to_window(d, NULL), list(data = d, dropped = NULL))
  for (bad in list(c(1, 0.5), 1, c(0, NA), c("a", "b"), c(0, 1, 2)))
    expect_error(truncate_to_window(d, bad), "rt_window must be NULL or numeric")

  # log_truncation: no simulated trials at all reports 0% (not NaN) in the headline; NULL logs nothing.
  log <- withr::local_tempfile(fileext = ".log")
  quietly(log_truncation(NULL, c(0.23, 1), log))
  expect_false(file.exists(log))
  empty <- truncate_to_window(d[0, ], c(0.23, 1))$dropped
  quietly(log_truncation(empty, c(0.23, 1), log))
  expect_match(readLines(log)[1L], "dropped 0 of 0 simulated trials \\(0\\.00%\\)")
  quietly(log_truncation(out$dropped, c(0.23, 1), log))
  expect_match(tail(readLines(log), 2L)[1L], "dropped 2 of 6 simulated trials \\(33\\.33%\\)")
  quietly(log_truncation(data.frame(subjects = c("x", "y"), n = c(0L, 4L), n_dropped = c(0L, 1L),
                                    frac_dropped = c(NaN, 0.25)), c(0.23, 1), log))
  expect_match(tail(readLines(log), 1L), "x=0\\.000, y=0\\.250")        # a 0-trial subject prints 0, never NaN
})

test_that("simulate_recovery_data(rt_window) truncates the data only, reports $dropped, and leaves the untruncated shape unchanged", {
  sim <- data.frame(subjects = c("s1", "s1", "s2"), rt = c(0.05, 0.5, 2))
  local_simulate_mocks(sim = sim)
  gp <- list(mu = c(a = 1), Sigma = diag(1))

  plain <- simulate_recovery_data(NULL, gp, data.frame(), seed = 1L)
  expect_named(plain, c("data", "subject_pars"))                         # no $dropped without a window
  expect_identical(plain$data, sim)

  cut <- simulate_recovery_data(NULL, gp, data.frame(), seed = 1L, rt_window = SEARCH_LOCKED_WINDOW)
  expect_named(cut, c("data", "subject_pars", "dropped"))
  expect_identical(cut$data$rt, 0.5)
  expect_identical(cut$dropped$n_dropped, c(1L, 1L))
  expect_identical(cut$subject_pars, plain$subject_pars)                 # true alpha unaffected

  expect_error(simulate_recovery_data(NULL, gp, data.frame(), seed = 1L, rt_window = c(1, 0)), "rt_window")

  # the template's observed cue_rt must not survive next to a simulated rt
  local_simulate_mocks(sim = data.frame(rt = c(0.3, 0.5), cue_rt = c(9, 9)))
  synced <- simulate_recovery_data(NULL, gp, data.frame(), seed = 1L)$data
  expect_equal(synced$cue_rt, synced$rt + CUE_SEARCH_SOA)
})


# =============================================================================
# run_ppc_simulation()
# =============================================================================

#' Mocks where draw i is a matrix filled with i; make_data() fails for `fail`.
local_ppc_mocks <- function(fail = integer(), env = parent.frame()) {
  rec <- call_recorder(function(model, n_draws, seed) {
    lapply(seq_len(n_draws), function(i) matrix(i, 2, 2))
  })
  local_mocks(
    sample_posterior_alphas = rec$fn,
    extract_design          = function(model) "design",
    emc_make_data           = function(pars, design, data) {
      if (pars[1, 1] %in% fail) stop("out of bounds")
      data.frame(draw = pars[1, 1])
    },
    .frame = env
  )
  rec
}

run_ppc <- function(dir, ...) {
  quietly(run_ppc_simulation(NULL, data.frame(subjects = c("s1", "s2")),
                             ppc_name = "m", log_file = file.path(dir, "ppc.log"),
                             out_dir = dir, ...))
}

test_that("run_ppc_simulation drops failed draws and checkpoints every save_every draws and at the end", {
  dir   <- withr::local_tempdir()
  sizes <- integer()
  paths <- character()
  hook  <- function(path, log) {
    sizes <<- c(sizes, length(readRDS(path)))
    paths <<- c(paths, path)
  }
  sampler <- local_ppc_mocks(fail = 3L)

  out <- run_ppc(dir, n_draws = 5L, save_every = 2L, sim_seed = 7L, name_suffix = "_x",
                 post_save_hook = hook)

  expect_equal(vapply(out, function(d) d$draw, numeric(1)), c(1, 2, 4, 5))
  expect_equal(sizes, c(2L, 3L, 4L))   # checkpoints after draws 2, 4 and 5
  expect_length(unique(paths), 1L)
  expect_match(basename(paths[[1L]]), "^[0-9]{6}_m_ppc_x\\.rds$")
  expect_identical(readRDS(paths[[1L]]), out)
  expect_equal(sampler$calls()[[1L]]$seed, 7L)

  # Failures at the first/middle/last draw and back to back: draw i keeps slot i, every checkpoint
  # holds exactly the successful draws among 1..i, and the log counts the failures.
  n_draws <- 7L
  patterns <- list(first = 1L, middle = 4L, last = 7L, consecutive = 3:4, ends = c(1L, 7L), nearly_all = 1:6)
  for (nm in names(patterns)) {
    fail      <- patterns[[nm]]
    dir       <- withr::local_tempdir()
    ids       <- function(draws) vapply(draws, function(d) d$draw, numeric(1))
    snapshots <- list()
    local_ppc_mocks(fail = fail)
    out <- run_ppc(dir, n_draws = n_draws, save_every = 3L,
                   post_save_hook = function(path, log) snapshots[[length(snapshots) + 1L]] <<- ids(readRDS(path)))

    expect_equal(ids(out), setdiff(1:n_draws, fail), info = nm)
    expect_length(snapshots, 3L)                     # after draws 3, 6 and the final 7
    for (k in seq_along(snapshots)) {
      upto <- c(3L, 6L, 7L)[[k]]
      expect_equal(snapshots[[k]], setdiff(seq_len(upto), fail), info = sprintf("%s, checkpoint at draw %d", nm, upto))
    }
    expect_match(paste(readLines(file.path(dir, "ppc.log")), collapse = "\n"),
                 sprintf("7 / 7 draws complete \\(%d failed\\)", length(fail)), info = nm)
  }
})

test_that("run_ppc_simulation(rt_window) truncates every draw, sums the drops over successful draws only, and defaults to untruncated", {
  dir <- withr::local_tempdir()
  local_mocks(
    sample_posterior_alphas = function(model, n_draws, seed) lapply(seq_len(n_draws), function(i) matrix(i, 1, 1)),
    extract_design          = function(model) "design",
    emc_make_data           = function(pars, design, data) {
      if (pars[1, 1] == 2) stop("out of bounds")
      data.frame(subjects = c("s1", "s2"), rt = c(0.05, 0.5), cue_rt = c(9, 9))   # stale template cue_rt
    })
  template <- data.frame(subjects = c("s1", "s2"))
  run <- function(...) quietly(run_ppc_simulation(NULL, template, ppc_name = "m", out_dir = dir, n_draws = 3L,
                                                  log_file = file.path(dir, "ppc.log"), ...))

  out <- run(rt_window = SEARCH_LOCKED_WINDOW)
  expect_length(out, 2L)
  expect_true(all(vapply(out, function(d) identical(d$rt, 0.5), logical(1))))
  expect_equal(out[[1]]$cue_rt, 0.5 + CUE_SEARCH_SOA)                       # cue_rt re-derived from the simulated rt
  expect_identical(attr(out, "rt_window"), SEARCH_LOCKED_WINDOW)          # outputs record their window
  expect_identical(attr(readRDS(list.files(dir, "_ppc\\.rds$", full.names = TRUE)), "rt_window"), SEARCH_LOCKED_WINDOW)
  log <- readLines(file.path(dir, "ppc.log"))
  expect_match(log, "dropped 2 of 4 simulated trials", all = FALSE)       # draw 2 failed: not counted

  untruncated <- run()
  expect_identical(attr(untruncated, "rt_window"), NA_real_)             # NA = untruncated
  expect_true(all(vapply(untruncated, nrow, integer(1)) == 2L))
  expect_error(run(rt_window = c(1, 0.23)), "rt_window must be NULL or numeric")
})

test_that("run_ppc_simulation with save_every = 0 saves once at the end", {
  dir   <- withr::local_tempdir()
  hook  <- call_recorder()
  local_ppc_mocks()
  run_ppc(dir, n_draws = 3L, save_every = 0L, post_save_hook = hook$fn)
  expect_length(hook$calls(), 1L)
})

test_that("run_ppc_simulation stops when every draw fails", {
  dir <- withr::local_tempdir()
  local_ppc_mocks(fail = 1:3)
  expect_error(run_ppc(dir, n_draws = 3L), "All make_data\\(\\) calls failed")
})


# =============================================================================
# run_recovery_fit()
# =============================================================================

SIM <- data.frame(subjects = c("s1", "s2"), rt = c(0.3, 0.4))

#' Model script whose build_model() returns its inputs; removed afterwards.
local_model_script <- function(env = parent.frame()) {
  path <- withr::local_tempfile(fileext = ".R", .local_envir = env)
  writeLines("build_model <- function(data, n_chains) list(data = data, n_chains = n_chains)", path)
  withr::defer(if (exists("build_model", envir = globalenv(), inherits = FALSE))
                 rm("build_model", envir = globalenv()), envir = env)
  path
}

#' Mocks for the recovery chain. The fit mock records, at call time, how many
#' hook calls happened and how many true_alpha files exist (in `at_fit`).
local_recovery_mocks <- function(dir, hook_log, env = parent.frame()) {
  at_fit   <- new.env()
  extract  <- call_recorder(function(model) list(mu = c(a = 1), Sigma = diag(1)))
  simulate <- call_recorder(function(...) list(data = SIM, subject_pars = matrix(2)))
  fit      <- call_recorder(function(...) {
    at_fit$hooks      <- length(hook_log())
    at_fit$true_alpha <- length(list.files(dir, "true_alpha\\.rds$"))
  })
  local_mocks(extract_group_params   = extract$fn,
              simulate_recovery_data = simulate$fn,
              fit_to_convergence     = fit$fn,
              .frame = env)
  list(extract = extract, simulate = simulate, fit = fit, at_fit = at_fit)
}

run_recovery <- function(dir, script, ...) {
  quietly(run_recovery_fit("fitted", SIM, script, recovery_name = "rec",
                           log_file = file.path(dir, "rec.log"), out_dir = dir,
                           sim_seed = 5L, ...))
}

test_that("run_recovery_fit forwards the relaxed recovery config and refits a fresh build of the simulated data", {
  dir    <- withr::local_tempdir()
  script <- local_model_script()
  hook   <- call_recorder()
  mocks  <- local_recovery_mocks(dir, hook$calls)
  gp     <- list(mu = c(a = 9), Sigma = diag(1))

  expect_identical(run_recovery(dir, script, group_params = gp, post_save_hook = hook$fn),
                   "COMPLETE")

  expect_length(mocks$extract$calls(), 0L)
  expect_identical(mocks$simulate$calls()[[1L]][[2L]], gp)
  expect_identical(mocks$simulate$calls()[[1L]]$rt_window, SIM_RT_WINDOW)   # default window is forwarded
  args <- mocks$fit$calls()[[1L]]
  expect_identical(args[[1L]], list(data = SIM, n_chains = N_CHAINS))
  expect_identical(args$convergence_criteria, default_convergence_criteria("recovery"))
  expect_equal(c(args$max_tries, args$batch_size, args$save_every),
               c(MAX_TRIES_RECOVERY, STEP_SIZE_RECOVERY, SAVE_EVERY))
  expect_true(args$append_log)
  expect_identical(args$post_save_hook, hook$fn)
  expect_identical(args$save_path,
                   file.path(dir, sprintf("%s_rec.rds", format(Sys.Date(), "%y%m%d"))))
})

test_that("run_recovery_fit extracts group params when none are supplied", {
  dir   <- withr::local_tempdir()
  mocks <- local_recovery_mocks(dir, function() list())
  run_recovery(dir, local_model_script())

  expect_identical(mocks$extract$calls()[[1L]][[1L]], "fitted")
  expect_identical(mocks$simulate$calls()[[1L]][[2L]], list(mu = c(a = 1), Sigma = diag(1)))
})

test_that("run_recovery_fit saves and hooks true_alpha before the fit starts", {
  dir   <- withr::local_tempdir()
  hook  <- call_recorder()
  mocks <- local_recovery_mocks(dir, hook$calls)
  run_recovery(dir, local_model_script(), post_save_hook = hook$fn)

  expect_match(hook$calls()[[1L]][[1L]], "_rec_true_alpha\\.rds$")
  saved <- readRDS(hook$calls()[[1L]][[1L]])
  expect_identical(`attr<-`(saved, "provenance", NULL), matrix(2))
  expect_named(attr(saved, "provenance"), c("source_fit", "sim_seed", "rt_window", "template"))

  # An explicit window and source fit reach the simulation and the provenance that model recovery compares.
  run_recovery(dir, local_model_script(), source_fit = "260101_m.rds", rt_window = SEARCH_LOCKED_WINDOW)
  expect_identical(mocks$simulate$calls()[[2L]]$rt_window, SEARCH_LOCKED_WINDOW)
  expect_identical(attr(readRDS(list.files(dir, "true_alpha\\.rds$", full.names = TRUE)), "provenance"),
                   list(source_fit = "260101_m.rds", sim_seed = 5L, rt_window = SEARCH_LOCKED_WINDOW, template = data_fingerprint(SIM)))
  expect_equal(mocks$at_fit$hooks, 1L)
  expect_equal(mocks$at_fit$true_alpha, 1L)

  # data_fingerprint: a changed template (a value or a row) changes the provenance, so model recovery rejects the pair.
  source_root("R/eval/helpers/model_recovery.R")
  edited  <- SIM; edited$rt[2L] <- 0.41
  dropped <- SIM[1L, ]
  expect_identical(data_fingerprint(SIM), data_fingerprint(SIM))
  expect_identical(data_fingerprint(SIM)$nrow, 2L)
  expect_false(identical(data_fingerprint(SIM)$md5, data_fingerprint(edited)$md5))
  expect_identical(data_fingerprint(dropped)$nrow, 1L)
  dir2 <- withr::local_tempdir()
  local_recovery_mocks(dir2, function() list())
  run_recovery(dir2, local_model_script())
  base <- readRDS(list.files(dir2, "true_alpha\\.rds$", full.names = TRUE))
  for (template in list(edited, dropped)) {
    dir3 <- withr::local_tempdir()
    local_recovery_mocks(dir3, function() list())
    quietly(run_recovery_fit("fitted", template, local_model_script(), recovery_name = "rec",
                             log_file = file.path(dir3, "rec.log"), out_dir = dir3, sim_seed = 5L))
    other <- readRDS(list.files(dir3, "true_alpha\\.rds$", full.names = TRUE))
    expect_match(recovery_group_problem(c(a = "f1", b = "f2"), list(a = base, b = other)), "different simulated data")
  }
})

test_that("run_recovery_fit errors on a missing model script before any fit", {
  dir   <- withr::local_tempdir()
  mocks <- local_recovery_mocks(dir, function() list())
  expect_error(run_recovery(dir, file.path(dir, "absent.R")), "Model script not found")
  expect_length(mocks$fit$calls(), 0L)
})


# =============================================================================
# extract_design()
# =============================================================================

test_that("extract_design returns the design stored in the chain-1 model closure", {
  design   <- list(type = "mock_design")
  model_fn <- function() NULL
  environment(model_fn) <- list2env(list(design = design))
  expect_identical(extract_design(list(list(model = model_fn))), design)
})


# =============================================================================
# extract_group_params()
# =============================================================================

GP_PARS <- c("a", "b", "c", "d")
# EMC2's flatten = TRUE correlation order: the lower triangle, column-major.
# With 4 parameters this differs from the row-major order (with 3 it does not).
GP_PAIRS <- which(lower.tri(diag(4)), arr.ind = TRUE)

#' get_pars() stand-in: two chains of two samples each, given as per-sample
#' variances [4 x 4] and flattened correlations [4 x 6].
group_samples <- function(vars, cors, mu = rbind(1:4, 3:6, 2:5, 0:3)) {
  as_chains <- function(m, names) {
    colnames(m) <- names
    list(m[1:2, , drop = FALSE], m[3:4, , drop = FALSE])
  }
  pair_names <- paste0(GP_PARS[GP_PAIRS[, 1]], ".", GP_PARS[GP_PAIRS[, 2]])
  function(model, selection, ...) {
    switch(selection,
           mu          = as_chains(mu, GP_PARS),
           sigma2      = as_chains(vars, GP_PARS),
           correlation = as_chains(cors, pair_names))
  }
}

expected_sigma <- function(vars, cors) {
  per_sample <- lapply(seq_len(nrow(vars)), function(i) {
    R <- diag(4)
    R[GP_PAIRS] <- cors[i, ]
    R[GP_PAIRS[, 2:1]] <- cors[i, ]
    diag(sqrt(vars[i, ])) %*% R %*% diag(sqrt(vars[i, ]))
  })
  Reduce(`+`, per_sample) / length(per_sample)
}

test_that("extract_group_params averages per-sample covariances in EMC2's correlation order", {
  vars <- rbind(c(1, 4, 9, 16), c(2, 3, 5, 7), c(1, 1, 4, 4), c(3, 2, 1, 2))
  cors <- rbind(c(0.5, -0.2, 0.1, 0.3, -0.4, 0.2),
                c(0.1, 0.4, -0.3, -0.1, 0.2, 0.0),
                c(-0.2, 0.0, 0.3, 0.2, 0.1, -0.1),
                c(0.3, 0.1, 0.0, -0.3, 0.0, 0.4))
  local_mocks(emc_get_pars = group_samples(vars, cors))
  gp <- extract_group_params(NULL)

  expect_equal(gp$mu, c(a = 1.5, b = 2.5, c = 3.5, d = 4.5))
  expect_equal(unname(gp$Sigma), expected_sigma(vars, cors))
  expect_equal(dimnames(gp$Sigma), list(GP_PARS, GP_PARS))
  expect_true(isSymmetric(gp$Sigma))
})

test_that("extract_group_params warns when the reconstructed Sigma is not positive-definite", {
  vars <- matrix(1, 4, 4)
  cors <- matrix(-0.9, 4, 6)   # four mutually -0.9-correlated parameters cannot exist
  local_mocks(emc_get_pars = group_samples(vars, cors))
  expect_warning(extract_group_params(NULL), "not positive-definite")
})


test_that("simulate_recovery_data and run_ppc_simulation: infer cue clock from mixture design and truncate to CUE_LOCKED_WINDOW", {
  mix_design <- list(model = make_mixture_lba(soa = 0.15))
  sim_raw <- data.frame(
    subjects          = c("s1", "s1", "s2", "s2"),
    rt                = c(0.06, 0.11, 0.38, 1.20),
    cue_rt            = rep(9.0, 4),
    mixture_component = factor(c("fast", "fast", "late", "late"), levels = c("fast", "late")),
    stringsAsFactors  = FALSE
  )
  # Plain template without attr(, "time_base"): .explicit_time_base() must infer "cue" from mix_design$model()
  plain_template <- data.frame(subjects = c("s1", "s2"))

  local_mocks(
    extract_design          = function(model) mix_design,
    emc_make_random_effects = function(...) matrix(1, 2, 2),
    emc_make_data           = function(...) sim_raw,
    sample_posterior_alphas = function(model, n_draws, seed) lapply(seq_len(n_draws), function(i) matrix(i, 2, 2))
  )

  rec_out <- simulate_recovery_data(
    NULL,
    list(mu = c(a = 1, b = 2), Sigma = diag(2)),
    plain_template,
    seed      = 11L,
    rt_window = CUE_LOCKED_WINDOW
  )
  expect_identical(attr(rec_out$data, "time_base"), "cue")
  expect_equal(rec_out$data$rt, c(0.11, 0.38))
  expect_identical(rec_out$data$cue_rt, rec_out$data$rt)   # no +0.15 double shift
  expect_identical(as.character(rec_out$data$mixture_component), c("fast", "late"))
  expect_identical(rec_out$dropped$n_dropped, c(1L, 1L))

  dir <- withr::local_tempdir()
  ppc_out <- quietly(run_ppc_simulation(
    NULL,
    plain_template,
    ppc_name  = "mix_m",
    log_file  = file.path(dir, "ppc.log"),
    out_dir   = dir,
    n_draws   = 2L,
    rt_window = CUE_LOCKED_WINDOW
  ))
  expect_length(ppc_out, 2L)
  expect_identical(attr(ppc_out, "rt_window"), CUE_LOCKED_WINDOW)
  for (draw in ppc_out) {
    expect_identical(attr(draw, "time_base"), "cue")
    expect_equal(draw$rt, c(0.11, 0.38))
    expect_identical(draw$cue_rt, draw$rt)
    expect_identical(as.character(draw$mixture_component), c("fast", "late"))
  }
})
