#' =============================================================================
#' Mixture-LBA Diagnostic Helpers
#'
#' Computes per-trial posterior fast-component responsibilities
#' P(fast | rt_j, R_j, alpha_{s(j)}) across posterior draws of a fitted
#' Fast/Late Mixture-LBA model (`make_mixture_lba()`), providing a continuous
#' subject- and trial-specific alternative to a hard 230 ms latency cutoff.
#' =============================================================================

source(file.path(Sys.getenv("PAF_REPO_ROOT", getwd()), "R", "utils.R"))
source_root("R/helpers/emc2_api.R")
source_root("R/eval/helpers/gof.R")


#' Per-trial posterior fast-component responsibility P(fast | rt, R, alpha).
#'
#' Evaluates `model_obj$trial_fast_prob(pars, dadm)` across up to `max_samples`
#' evenly spaced posterior `alpha` draws per chain (same striding as
#' `extract_log_lik_matrix()` in `R/eval/helpers/gof.R`).
#'
#' @param fitted_model A fitted `emc` object built with `build_mixture_lba_model()`.
#' @param max_samples  Maximum total posterior draws to evaluate across chains (default 2000).
#' @param cores        Passed to `parallel::mclapply` over subjects (1 on Windows).
#' @return A `data.frame` with one row per expanded trial across subjects:
#'   `subjects`, `trial_idx` (1-based within subject), `experiment` (when present),
#'   `rt`, `R`, `p_fast_mean`, `p_fast_median`, `p_fast_lo90`, `p_fast_hi90`.
posterior_mixture_prob <- function(fitted_model, max_samples = 2000L, cores = 1L) {
  if (!is.list(fitted_model) || length(fitted_model) == 0L ||
      !is.function(fitted_model[[1L]][["model"]])) {
    stop("posterior_mixture_prob: `fitted_model` is not a valid EMC2 model object.", call. = FALSE)
  }
  model_obj <- fitted_model[[1L]][["model"]]()
  if (!isTRUE(model_obj$is_mixture) || !is.function(model_obj$trial_fast_prob)) {
    stop("posterior_mixture_prob: requires a fitted mixture LBA model (`is_mixture = TRUE`).",
         call. = FALSE)
  }

  get_pars_matrix <- .emc2_pars_matrix_fn()
  data_list       <- fitted_model[[1L]]$data
  n_subj          <- length(data_list)

  alpha_raw <- emc_get_pars(fitted_model, selection = "alpha", stage = "sample",
                            map = FALSE, return_mcmc = TRUE)
  alpha <- lapply(alpha_raw, function(x) {
    if (inherits(x, "mcmc.list") || (is.list(x) && !is.data.frame(x))) {
      do.call(rbind, lapply(x, as.matrix))
    } else {
      as.matrix(x)
    }
  })
  chain_n <- if (is.list(alpha_raw[[1L]]) && !is.data.frame(alpha_raw[[1L]])) {
    vapply(alpha_raw[[1L]], nrow, integer(1))
  } else {
    nrow(as.matrix(alpha_raw[[1L]]))
  }
  if (length(unique(chain_n)) != 1L) {
    stop("Chains of the alpha draws do not have equal numbers of samples.", call. = FALSE)
  }
  n_chains    <- length(chain_n)
  n_per_chain <- chain_n[[1L]]

  subj_names <- names(data_list)
  if (is.null(subj_names) || !setequal(subj_names, colnames(alpha[[1L]]))) {
    stop("Subject names of the model data and of the alpha draws do not match.", call. = FALSE)
  }

  keep_per_chain <- max(1L, as.integer(max_samples) %/% n_chains)
  within_idx <- if (n_per_chain > keep_per_chain) {
    round(seq(1, n_per_chain, length.out = keep_per_chain))
  } else {
    seq_len(n_per_chain)
  }
  s_idx     <- as.vector(outer(within_idx, (seq_len(n_chains) - 1L) * n_per_chain, `+`))
  n_samples <- length(s_idx)

  if (.Platform$OS.type == "windows") cores <- 1L

  subj_dfs <- parallel::mclapply(seq_len(n_subj), function(s) {
    dadm_s  <- data_list[[s]]
    exp_idx <- attr(dadm_s, "expand")
    w_rows  <- dadm_s[dadm_s$winner, , drop = FALSE]
    tr_rows <- if (is.null(exp_idx)) w_rows else w_rows[exp_idx, , drop = FALSE]
    n_t     <- nrow(tr_rows)

    block <- matrix(NA_real_, nrow = n_samples, ncol = n_t)
    for (ii in seq_len(n_samples)) {
      p_vec        <- vapply(alpha, `[`, numeric(1), s_idx[ii], subj_names[s])
      pars_mat     <- get_pars_matrix(p_vec, dadm_s, model_obj)
      block[ii, ]  <- model_obj$trial_fast_prob(pars_mat, dadm_s)
    }

    out <- data.frame(
      subjects    = rep(subj_names[s], n_t),
      trial_idx   = seq_len(n_t),
      stringsAsFactors = FALSE
    )
    if ("experiment" %in% names(tr_rows)) {
      out$experiment <- as.character(tr_rows$experiment)
    }
    out$rt            <- as.numeric(tr_rows$rt)
    out$R             <- as.character(tr_rows$R)
    out$p_fast_mean   <- colMeans(block)
    out$p_fast_median <- apply(block, 2L, stats::median)
    out$p_fast_lo90   <- apply(block, 2L, stats::quantile, probs = 0.05, names = FALSE)
    out$p_fast_hi90   <- apply(block, 2L, stats::quantile, probs = 0.95, names = FALSE)
    out
  }, mc.cores = cores)

  err_idx <- which(vapply(subj_dfs, inherits, logical(1), "try-error"))
  if (length(err_idx) > 0L) {
    stop(sprintf("posterior_mixture_prob worker failed for subject %s: %s",
                 subj_names[err_idx[1L]], as.character(subj_dfs[[err_idx[1L]]])),
         call. = FALSE)
  }
  res <- do.call(rbind, subj_dfs)
  rownames(res) <- NULL
  res
}
