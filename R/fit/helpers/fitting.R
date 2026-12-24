#' =============================================================================
#' Fitting Orchestration: Parallelism, Persistence, Convergence, and Fitting
#'
#' Everything needed to run, checkpoint, and drive a hierarchical LBA fit to
#' convergence from a single entry point:
#'   - get_core_args()        runtime parallelism configuration
#'   - save_model()           date-stamped RDS serialisation (EMC2-version stamped)
#'   - check_convergence()    generic per-group Rhat / ESS diagnostics
#'   - fit_to_convergence()   unified fit loop: warm up a fresh model OR resume a
#'                            pre-fitted one, then sample to convergence with
#'                            checkpointing + post-save hooks
#'   - model_log_path()       per-model log file path helper
#'
#' This single core replaces the old two-phase split (fit_initial -> fit_extend):
#' fit_to_convergence() takes an EMC2 object directly (not an .rds path) and
#' handles both newly-built (unfitted) and previously-fit models.
#'
#' Source chain: fitting.R -> build_model.R -> fit_config.R -> data.R -> logging.R -> config.R -> utils.R
#' =============================================================================

source(file.path(Sys.getenv("PAF_REPO_ROOT", getwd()), "R", "utils.R"))
source_root("R/fit/helpers/build_model.R")


# -------------------------
#' Determine EMC2 parallelism arguments for the current machine.
#'
#' EMC2 only spawns one worker per chain, so cores_for_chains is capped at
#' n_chains -- extra cores beyond that are idle. Within-chain parallelism via
#' cores_per_chain (parallelises the per-participant likelihood) is available on
#' Linux/Mac only (EMC2 uses fork-based mclapply); on Windows it defaults to 1
#' and is a no-op. Passing 1 explicitly on Windows is safe (it is the default).
#'
#' @param n_chains Integer. Number of MCMC chains (N_CHAINS for new fits;
#'   length(model) for an existing fitted object).
#' @return Named list: cores_for_chains (integer), cores_per_chain (integer).
get_core_args <- function(n_chains) {
  total <- parallel::detectCores()
  if (is.na(total) || total < 1L) total <- 1L  # guard: containers can return NA

  cores_for_chains <- min(n_chains, total)
  on_windows       <- .Platform$OS.type == "windows"
  cores_per_chain  <- if (on_windows) 1L else max(1L, total %/% n_chains)

  list(cores_for_chains = cores_for_chains,
       cores_per_chain  = cores_per_chain)
}


# -------------------------
#' Record the installed EMC2 version on a fitted model.
#'
#' "emc2_version" holds the current version; "emc2_version_history" the ordered
#' unique versions the object was saved under (a pre-existing "emc2_version"
#' without a history seeds it), so a fit resumed under another version keeps both.
#' @param model An EMC2 object.
#' @return `model` with both attributes set.
stamp_emc2_version <- function(model) {
  current <- emc_version()
  history <- attr(model, "emc2_version_history")
  if (is.null(history)) history <- attr(model, "emc2_version")
  attr(model, "emc2_version_history") <- unique(c(as.character(history), current))
  attr(model, "emc2_version")         <- current
  model
}


# -------------------------
#' Save a fitted model as a date-stamped RDS file (stamped with the EMC2 version).
#' @param model       The fitted EMC2 model object.
#' @param name        Model name (non-date portion of the filename).
#' @param dir_path    Output directory; created recursively if absent.
#' @param date_prefix Optional 6-char YYMMDD string. Defaults to today. Pin this
#'   at the start of long-running calls so midnight crossings don't split saves
#'   into two filenames.
#' @return Full path to the saved file (usable for hook callbacks).
save_model <- function(model, name, dir_path, date_prefix = NULL) {
  if (!check_valid_string(name))     stop(sprintf("Invalid model name: %s", name))
  if (!check_valid_string(dir_path)) stop(sprintf("Invalid directory path: %s", dir_path))
  if (!dir.exists(dir_path)) dir.create(dir_path, recursive = TRUE)
  if (is.null(date_prefix)) date_prefix <- format(Sys.Date(), "%y%m%d")
  full_path <- file.path(dir_path, paste0(date_prefix, "_", name, ".rds"))
  saveRDS(stamp_emc2_version(model), full_path)
  return(full_path)
}


# -------------------------
#' Count iterations stored in the `sample` stage of an EMC2 model.
#' EMC2 labels every stored iteration with its stage in
#' model[[chain]]$samples$stage (a character vector); the convergence floor
#' (`num_samples`) is defined on the sample stage only, NOT on burn/adapt.
#' Returns 0 for a freshly-built make_emc() object (no samples yet) and for
#' NULL / empty input; any other malformed input errors instead of reading as 0.
.sample_iters <- function(model) {
  if (length(model) == 0L) return(0L)
  st <- model[[1L]]$samples$stage
  if (is.null(st)) return(0L)
  as.integer(sum(st == "sample"))
}


#' Stop unless `model` is a fitted EMC2 object with sample-stage iterations.
#' Guards the resume entry so a malformed or unfitted object is never treated as
#' fresh and re-warmed over the original file.
#' @param model An object read back from a saved fit.
#' @param source_desc Where it came from (for the error message).
.validate_resume_model <- function(model, source_desc = "model") {
  is_emc <- is.list(model) && length(model) > 0L && is.list(model[[1L]]) &&
    is.character(model[[1L]]$samples$stage)
  if (!is_emc)
    stop(sprintf("Cannot resume: %s is not an EMC2 object with stored samples.", source_desc))
  if (.sample_iters(model) == 0L)
    stop(sprintf("Cannot resume: %s has no sample-stage iterations (use --model-script for a fresh fit).",
                 source_desc))
  invisible(model)
}


# -------------------------
#' Map a user-facing convergence-group key to EMC2's check()/get_pars() token.
#' Accepts case-insensitive aliases ("Sigma2"/"sigma2", "Mu"/"mu", ...).
.convergence_group_token <- function(key) {
  k <- tolower(key)
  switch(k,
         mu          = "mu",
         sigma2      = "sigma2",
         alpha       = "alpha",
         correlation = "correlation",
         stop(sprintf(
           "Unknown convergence group '%s'. Supported: mu, Sigma2, alpha, correlation.", key
         )))
}


# -------------------------
#' Pull max-Rhat and min-ESS (over finite values) for one EMC2 check() block
#' (see check_block_values()). NA when the block has no finite value.
.block_rhat_ess <- function(chk, token) {
  finite_extreme <- function(x, fn) if (any(is.finite(x))) fn(x[is.finite(x)]) else NA_real_
  list(max_rhat = finite_extreme(check_block_values(chk, token, 1), max),
       min_ess  = finite_extreme(check_block_values(chk, token, 2), min))
}


#' TRUE when a check() block has values and every Rhat and ESS is finite.
.block_all_finite <- function(chk, token) {
  vals <- c(check_block_values(chk, token, 1), check_block_values(chk, token, 2))
  length(vals) > 0L && all(is.finite(vals))
}


#' The `n` largest finite Rhats of a check() block, named by parameter (NULL
#' when none are finite). Used for the run summary's worst-parameter line.
.worst_rhat <- function(chk, token, n = 5L) {
  r <- check_block_values(chk, token, 1)
  r <- r[is.finite(r)]
  if (length(r) == 0L) return(NULL)
  head(r[order(r, decreasing = TRUE)], n)
}


# -------------------------
#' Check convergence against a generic, per-group `convergence_criteria`.
#'
#' Each group present in `convergence_criteria` (other than `num_samples`) is
#' gated on its `max_rhat` / `min_ess`. Groups that are ABSENT are not gated --
#' i.e. they are treated as descriptive-only. This matches the project's
#' standing decision to report $sigma2 and $correlation descriptively (they are
#' inferentially irrelevant under the within-subject design) while enforcing
#' convergence on $mu and $alpha.
#'
#' @param model A fitted EMC2 model object.
#' @param convergence_criteria A list with optional per-group entries, e.g.
#'   list(num_samples = 3000,
#'        mu    = list(max_rhat = 1.05, min_ess = 500),
#'        alpha = list(max_rhat = 1.10, min_ess = 400)).
#'   The `num_samples` element is ignored here (it gates the sample floor in
#'   fit_to_convergence(), not Rhat/ESS).
#'   A gated group with any non-finite Rhat/ESS (or none at all) is NOT converged.
#' @return List with `converged` (overall boolean) and `groups` (per-group list
#'   of max_rhat, min_ess, worst_rhat (largest Rhats by parameter), thresholds, and
#'   per-group `converged`).
check_convergence <- function(model, convergence_criteria) {
  group_keys <- setdiff(names(convergence_criteria), "num_samples")
  if (length(group_keys) == 0L)
    stop("convergence_criteria gates no parameter groups (only num_samples given).")

  tokens <- vapply(group_keys, .convergence_group_token, character(1))

  capture.output(
    chk <- suppressWarnings(emc_check(
      model, selection = unname(tokens), plot_worst = FALSE, digits = 4
    ))
  )

  groups        <- list()
  all_converged <- TRUE
  for (i in seq_along(group_keys)) {
    key  <- group_keys[[i]]
    spec <- convergence_criteria[[key]]
    if (is.null(spec$max_rhat) || is.null(spec$min_ess))
      stop(sprintf("convergence_criteria$%s must have numeric max_rhat and min_ess.", key))

    de        <- .block_rhat_ess(chk, tokens[[i]])
    converged <- .block_all_finite(chk, tokens[[i]]) &&
      de$max_rhat < spec$max_rhat && de$min_ess > spec$min_ess
    all_converged <- all_converged && converged

    groups[[key]] <- list(
      max_rhat     = de$max_rhat,
      min_ess      = de$min_ess,
      worst_rhat   = .worst_rhat(chk, tokens[[i]]),
      max_rhat_thr = spec$max_rhat,
      min_ess_thr  = spec$min_ess,
      converged    = converged
    )
  }

  list(converged = all_converged, groups = groups)
}


# -------------------------
#' Log one line per gated convergence group (max-Rhat / min-ESS vs threshold).
.log_convergence <- function(cv, log_file) {
  for (key in names(cv$groups)) {
    g <- cv$groups[[key]]
    log_msg(sprintf(
      "  %-11s Rhat=%.4f (<%.2f) | ESS=%.0f (>%d)  [%s]",
      key, g$max_rhat, g$max_rhat_thr, g$min_ess, g$min_ess_thr,
      ifelse(g$converged, "OK", "WAIT")
    ), log_file, console_print = TRUE)
  }
}


# -------------------------
#' Validate a convergence_criteria list. Fails fast with an informative message.
.validate_convergence_criteria <- function(cc) {
  if (!is.list(cc)) stop("convergence_criteria must be a list.")
  ns <- cc$num_samples
  if (is.null(ns) || !is.numeric(ns) || length(ns) != 1 || is.na(ns) || ns < 1 || ns != round(ns))
    stop("convergence_criteria$num_samples must be a positive integer.")
  group_keys <- setdiff(names(cc), "num_samples")
  if (length(group_keys) == 0L)
    stop("convergence_criteria must gate at least one group (e.g. mu, alpha).")
  for (key in group_keys) {
    .convergence_group_token(key)  # validates the key is supported
    spec <- cc[[key]]
    if (!is.list(spec) || is.null(spec$max_rhat) || is.null(spec$min_ess) ||
        !is.numeric(spec$max_rhat) || !is.numeric(spec$min_ess))
      stop(sprintf(
        "convergence_criteria$%s must be a list with numeric max_rhat and min_ess.", key
      ))
  }
  invisible(TRUE)
}


# -------------------------
#' Validate the scalar/path arguments to fit_to_convergence(). Pure (no EMC2,
#' no model object) so it is unit-testable at L1. Fails fast with informative
#' messages BEFORE any MCMC work begins.
#' @param n_samp_start Sample-stage iters already present in the model (>=0).
.validate_fit_args <- function(n_samp_start, num_samples, max_tries, batch_size,
                               save_every, save_path, post_save_hook) {
  if (!is.numeric(n_samp_start) || length(n_samp_start) != 1 || is.na(n_samp_start) ||
      n_samp_start < 0)
    stop("n_samp_start must be a non-negative number.")
  if (!is.numeric(max_tries) || length(max_tries) != 1 || is.na(max_tries) ||
      max_tries < 1 || max_tries != round(max_tries))
    stop("max_tries must be a positive integer.")
  if (!is.numeric(batch_size) || length(batch_size) != 1 || is.na(batch_size) ||
      batch_size < 1 || batch_size != round(batch_size))
    stop("batch_size must be a positive integer.")

  if (!is.null(save_every)) {
    if (!is.numeric(save_every) || length(save_every) != 1 || is.na(save_every) ||
        save_every < 1 || save_every != round(save_every))
      stop("save_every must be a positive integer or NULL.")
    if (save_every > max_tries)
      stop(sprintf(
        "save_every (%d) > max_tries (%d): no intermediate checkpoint would ever be written.",
        save_every, max_tries))
    if (is.null(save_path))
      stop("save_every is set but save_path is NULL: nowhere to write checkpoints.")
  }
  if (!is.null(post_save_hook) && !is.function(post_save_hook))
    stop("post_save_hook must be a function or NULL.")

  # The model can never reach the floor if the maximum addable sampling
  # (existing + batch_size * max_tries) falls short. Reject up front. This
  # bound is intentionally CONSERVATIVE for a fresh fit: fit_to_convergence()'s
  # warm-up EMC2::fit() call adds one extra batch_size of sample iters before
  # the try-loop even starts, so the true achievable ceiling for a fresh model
  # is batch_size*(max_tries+1), not batch_size*max_tries. A config that is
  # rejected here may therefore just barely reach the floor in practice for a
  # fresh model; this check does not know whether n_samp_start==0 means
  # "fresh" or "pre-fitted with zero stored sample iters".
  if (n_samp_start + batch_size * max_tries < num_samples)
    stop(sprintf(
      paste0("Convergence is unreachable: existing sample iters (%d) + ",
             "batch_size*max_tries (%d*%d=%d) < num_samples (%d). ",
             "Increase batch_size, max_tries, or lower num_samples."),
      n_samp_start, batch_size, max_tries, batch_size * max_tries, num_samples))

  invisible(TRUE)
}


# -------------------------
#' Fit an EMC2 model to convergence -- the single entry point for all fitting.
#'
#' Handles BOTH a freshly-built (unfitted) make_emc() object and a previously-fit
#' object:
#'   - Fresh model (no sample-stage iterations): runs the full EMC2 progression
#'     (preburn -> burn -> adapt -> an initial `batch_size` of sampling) via
#'     EMC2::fit(), then enters the convergence loop.
#'   - Pre-fitted model: skips straight to the convergence loop, adding sampling
#'     iterations until the criteria are met.
#'
#' Convergence requires BOTH: (1) every gated group in `convergence_criteria`
#' meets its Rhat/ESS thresholds, AND (2) the sample-stage iteration count per
#' chain reaches `convergence_criteria$num_samples`.
#'
#' Self-contained: takes all config as arguments so it is safe to call in
#' parallel (one process per model, no shared mutable state).
#'
#' @param emc                  An EMC2 model object (from make_emc(); may be
#'                             unfitted or already fitted).
#' @param convergence_criteria List: `num_samples` (sample-stage floor per chain)
#'                             plus per-group `list(max_rhat=, min_ess=)` entries
#'                             for any of mu / Sigma2 / alpha / correlation.
#'                             Omitted groups are descriptive-only (not gated).
#' @param max_tries            Maximum number of sampling batches to add.
#' @param batch_size           Sample-stage iterations added per try (and the
#'                             initial sample target when warming up a fresh model).
#' @param save_every           Checkpoint every N tries (in addition to the final
#'                             save). NULL => save only at the end. Requires
#'                             `save_path`. Must satisfy 1 <= save_every <= max_tries.
#' @param post_save_hook       NULL or function(rds_path, log_path) called after
#'                             every save; use for S3/GCS sync on cloud instances.
#' @param save_path            Full path to write the .rds checkpoints + final
#'                             save to (overwritten each time). NULL => no disk
#'                             writes (in-memory only; for tests / in-process use).
#' @param log_file             Path for timestamped progress lines, or NULL to log
#'                             to console only.
#' @param init_stop_criteria   Optional stop_criteria list forwarded to the
#'                             warm-up EMC2::fit() for a fresh model. NULL =>
#'                             EMC2 defaults (production). Smoke tests pass loose
#'                             criteria (e.g. list(max_gd = Inf)) so the warm-up
#'                             phases exit quickly on tiny chains.
#' @param append_log           If TRUE, append to log_file rather than truncating
#'                             it (e.g. when sharing a log with a caller).
#' @return List: model, saved_path (or NULL), diagnostics, n_tries, converged,
#'   n_samples (final sample-stage count), duration_min.
fit_to_convergence <- function(emc,
                               convergence_criteria = default_convergence_criteria(),
                               max_tries            = MAX_TRIES,
                               batch_size           = STEP_SIZE,
                               save_every           = NULL,
                               post_save_hook       = NULL,
                               save_path            = NULL,
                               log_file             = NULL,
                               init_stop_criteria   = NULL,
                               append_log           = FALSE) {
  start_time <- Sys.time()

  # ---- Validate inputs BEFORE any heavy work (fail in ms, not hours) ----
  .validate_convergence_criteria(convergence_criteria)
  num_samples  <- convergence_criteria$num_samples
  n_samp_start <- .sample_iters(emc)
  # EMC2 drops custom attributes when fitting, so remember the versions the
  # incoming object was saved under and restore them before every stamp.
  prior_versions <- attr(emc, "emc2_version_history")
  if (is.null(prior_versions)) prior_versions <- attr(emc, "emc2_version")
  .validate_fit_args(n_samp_start, num_samples, max_tries, batch_size,
                     save_every, save_path, post_save_hook)

  # ---- Logging setup ----
  if (!is.null(log_file)) cat("", file = log_file, append = append_log)
  n_chains  <- length(emc)
  core_args <- get_core_args(n_chains)
  log_msg(sprintf(
    "Core config: n_chains=%d, cores_for_chains=%d, cores_per_chain=%d (machine has %d cores)",
    n_chains, core_args$cores_for_chains, core_args$cores_per_chain, parallel::detectCores()),
    log_file, console_print = TRUE)
  log_msg(sprintf(
    "Targets: num_samples>=%d (sample stage) | gated groups: %s | batch_size=%d | max_tries=%d",
    num_samples, paste(setdiff(names(convergence_criteria), "num_samples"), collapse = ", "),
    batch_size, max_tries), log_file, console_print = TRUE)

  # Every checkpoint and the final save overwrite the same caller-supplied
  # save_path, so they always land in one place regardless of how long the
  # run takes or how many tries it spans. NULL save_path => no disk writes.
  do_save <- function(model, tag) {
    if (is.null(save_path)) return(invisible(NULL))
    dir_path <- dirname(save_path)
    if (!dir.exists(dir_path)) dir.create(dir_path, recursive = TRUE)
    attr(model, "emc2_version_history") <- prior_versions
    saveRDS(stamp_emc2_version(model), save_path)
    log_msg(sprintf("%s: saved %s", tag, save_path), log_file, console_print = TRUE)
    if (!is.null(post_save_hook)) post_save_hook(save_path, log_file)
  }

  # ---- Phase A: warm up a fresh model into the sample stage ----
  # A freshly-built make_emc() object has no sample-stage iterations; EMC2::fit()
  # runs preburn -> burn -> adapt -> sample(batch_size) in one call (the same call
  # the retired fit_initial.R used). A pre-fitted model skips this entirely.
  if (n_samp_start == 0L) {
    log_msg(sprintf("Fresh model: warming up (burn/adapt) + initial %d sample iters...", batch_size),
            log_file, console_print = TRUE)
    emc <- emc_fit(
      emc,
      cores_for_chains = core_args$cores_for_chains,
      cores_per_chain  = core_args$cores_per_chain,
      iter             = batch_size,
      stop_criteria    = init_stop_criteria
    )
    do_save(emc, "Post-warmup checkpoint")
  } else {
    log_msg(sprintf("Resuming pre-fitted model (%d sample iters present).", n_samp_start),
            log_file, console_print = TRUE)
  }

  # ---- Pre-loop convergence check ----
  # A sufficiently-sampled model may already satisfy all criteria; check once so
  # we don't waste a batch.
  cv        <- check_convergence(emc, convergence_criteria)
  n_samp    <- .sample_iters(emc)
  log_msg(sprintf("Initial check (%d sample iters):", n_samp), log_file, console_print = TRUE)
  .log_convergence(cv, log_file)

  converged <- FALSE
  try_idx   <- 0L
  if (cv$converged && n_samp >= num_samples) {
    converged <- TRUE
    log_msg(sprintf("Already converged at %d sample iters — no extension needed.", n_samp),
            log_file, console_print = TRUE)
  } else {
    # ---- Phase B: convergence loop ----
    # Add `batch_size` sampling iters per try, then evaluate our generic
    # per-group criteria. stop_criteria$iter is an ADDITIVE delta in EMC2's
    # sample stage (target = current + iter); max_gr/min_es are set trivially so
    # iter_done flips after one pass. max_tries=1 is a redundant inner bound --
    # the outer loop here owns the real try budget.
    for (try_idx in seq_len(max_tries)) {
      log_msg(sprintf("Try %d/%d: adding %d sample iters...", try_idx, max_tries, batch_size),
              log_file, console_print = TRUE)
      emc <- emc_run(
        emc,
        stage            = "sample",
        stop_criteria    = list(iter = batch_size, max_gr = 1.5, min_es = 1),
        max_tries        = 1,
        step_size        = batch_size,
        cores_for_chains = core_args$cores_for_chains,
        cores_per_chain  = core_args$cores_per_chain
      )

      cv     <- check_convergence(emc, convergence_criteria)
      n_samp <- .sample_iters(emc)
      .log_convergence(cv, log_file)

      if (!is.null(save_every) && try_idx %% save_every == 0L)
        do_save(emc, sprintf("Checkpoint after try %d", try_idx))

      floor_met <- n_samp >= num_samples
      if (cv$converged && floor_met) {
        converged <- TRUE
        log_msg(sprintf("Converged after %d tries (%d sample iters).", try_idx, n_samp),
                log_file, console_print = TRUE)
        break
      } else if (cv$converged && !floor_met) {
        log_msg(sprintf("  Rhat/ESS met but sample floor not reached: %d / %d.",
                        n_samp, num_samples), log_file, console_print = TRUE)
      }
    }
    if (!converged)
      log_msg(sprintf("Max tries (%d) exhausted without full convergence.", max_tries),
              log_file, console_print = TRUE)
  }

  # ---- Final save (always, regardless of save_every) ----
  do_save(emc, "Final save")

  duration_min <- as.numeric(difftime(Sys.time(), start_time, units = "mins"))
  log_msg(sprintf("Total runtime: %.2f minutes", duration_min), log_file, console_print = TRUE)

  list(
    model        = emc,
    saved_path   = save_path,
    diagnostics  = cv,
    n_tries      = try_idx,
    converged    = converged,
    n_samples    = n_samp,
    duration_min = duration_min
  )
}


# -------------------------
#' Build a per-model log file path under a fitting output directory.
#' Each fit invocation writes to its own log to avoid interleaving when running
#' multiple instances in parallel (one process per model).
model_log_path <- function(name, models_dir = MODELS_FIT_DIR) {
  base <- tools::file_path_sans_ext(basename(name))
  file.path(models_dir, paste0("log_fit_", base, ".txt"))
}


# -------------------------
#' Diagnostics for every group (mu, alpha, sigma2, correlation) for the run
#' summary. Reuses check_convergence(): groups missing from `convergence_criteria`
#' get non-binding thresholds (Inf / 0), so they read as descriptive.
#' @return list(groups, worst_mu), or NULL when the check itself fails (the
#'   summary must never turn a finished run into an error).
run_summary_diagnostics <- function(model, convergence_criteria) {
  pg <- if (is.list(model) && length(model) > 0L && is.list(model[[1L]])) model[[1L]]$par_group else NULL
  has_corr <- is.null(pg) || any(duplicated(pg))
  keys <- if (has_corr) c("mu", "alpha", "sigma2", "correlation") else c("mu", "alpha", "sigma2")
  cc <- list(num_samples = 1L)
  for (key in keys) {
    spec <- convergence_criteria[[key]]
    cc[[key]] <- if (is.null(spec)) list(max_rhat = Inf, min_ess = 0) else spec
  }
  cv <- tryCatch(check_convergence(model, cc), error = function(e) NULL)
  if (is.null(cv)) return(NULL)
  list(groups = cv$groups, worst_mu = cv$groups$mu$worst_rhat)
}


# -------------------------
#' Close a fit run: append the RUN SUMMARY block, THEN upload the log.
#'
#' The summary is written before `post_save_hook` runs, so the copy that reaches
#' durable storage includes it. The hook gets `rds_path = NULL` (the rds was
#' already synced by the last checkpoint/final save), so only the log moves.
#'
#' @param result    fit_to_convergence() return value, or NULL after an error.
#' @param error_message Message of the caught error (status ERROR when non-NULL).
#' @param started_at POSIXct start of this run (for the wall-time line).
finish_run <- function(log_file, model_name, result, error_message = NULL,
                       convergence_criteria, started_at, job = "local", attempt = 1L,
                       output = NA_character_, post_save_hook = NULL) {
  status <- if (!is.null(error_message)) "ERROR"
            else if (isTRUE(result$converged)) "CONVERGED" else "NOT_CONVERGED"
  diag <- if (is.null(result$model)) NULL else run_summary_diagnostics(result$model, convergence_criteria)

  lines <- format_run_summary(
    model        = model_name,
    status       = status,
    error_message = error_message,
    runs_in_log  = count_run_starts(log_file),
    job          = job,
    attempt      = attempt,
    wall_hours   = as.numeric(difftime(Sys.time(), started_at, units = "hours")),
    tries        = if (is.null(result)) NA_integer_ else result$n_tries,
    sample_iters = if (is.null(result$model)) NA_integer_ else .sample_iters(result$model),
    groups       = diag$groups,
    worst_mu     = diag$worst_mu,
    output       = output)
  cat(lines, "", sep = "\n", file = log_file, append = TRUE)
  cat(lines, sep = "\n")

  if (!is.null(post_save_hook)) post_save_hook(NULL, log_file)
  invisible(lines)
}
