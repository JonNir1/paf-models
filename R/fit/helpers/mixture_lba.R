#' =============================================================================
#' Two-Component Fast/Late Mixture LBA Model Factory for EMC2
#'
#' Defines `make_mixture_lba()`, a parameterized `type = "RACE"` model factory
#' (`c_name = NULL`) for EMC2::design(). Each trial's cue-locked RT `t` and
#' choice `R` (1..4) come with probability `pi` from a cue-locked "fast" LBA
#' race starting at `t = 0` and with probability `1 - pi` from a search-locked
#' "late" LBA race starting at `t = soa` (`CUE_SEARCH_SOA` = 0.15 s), whose
#' density is strictly zero whenever `t - soa <= t0_late`.
#'
#' Calls EMC2's LBA primitives solely through `emc_dLBA`, `emc_pLBA`, and
#' `emc_rLBA` (`R/helpers/emc2_api.R`) so L1 unit tests remain EMC2-free.
#' =============================================================================

source(file.path(Sys.getenv("PAF_REPO_ROOT", getwd()), "R", "utils.R"))
source_root("R/fit/fit_config.R")
source_root("R/helpers/emc2_api.R")

MIXTURE_SHAREABLE_PARAMS <- c("t0", "A", "B")


#' Validate the `share` specification of a mixture LBA model.
#'
#' @param share Character vector (or NULL) of base LBA parameters shared across
#'   the fast and late races; subset of `c("t0", "A", "B")`.
#' @return Unique character vector of shared parameter names.
validate_mixture_share <- function(share) {
  if (is.null(share) || length(share) == 0L) return(character(0))
  if (!is.character(share) || anyNA(share) || anyDuplicated(share)) {
    stop("make_mixture_lba: `share` must be a duplicate-free character vector without NAs.",
         call. = FALSE)
  }
  bad <- setdiff(share, MIXTURE_SHAREABLE_PARAMS)
  if (length(bad) > 0L) {
    stop(sprintf(
      "make_mixture_lba: `share` may only contain %s (got invalid: %s).",
      paste(MIXTURE_SHAREABLE_PARAMS, collapse = ", "),
      paste(bad, collapse = ", ")
    ), call. = FALSE)
  }
  share
}


# Self-contained runtime environment rooted at baseenv() so closures returned by
# make_mixture_lba() serialize cleanly to PSOCK workers and .rds files without
# relying on .GlobalEnv, while still honouring L1 globalenv() emc_*LBA mocks.
.MIXTURE_RUNTIME_ENV <- local({
  d_lba <- function(...) {
    fn <- get0("emc_dLBA", envir = globalenv(), mode = "function")
    if (!is.null(fn)) return(fn(...))
    get("dLBA", envir = asNamespace("EMC2"))(...)
  }

  p_lba <- function(...) {
    fn <- get0("emc_pLBA", envir = globalenv(), mode = "function")
    if (!is.null(fn)) return(fn(...))
    get("pLBA", envir = asNamespace("EMC2"))(...)
  }

  r_lba <- function(...) {
    fn <- get0("emc_rLBA", envir = globalenv(), mode = "function")
    if (!is.null(fn)) return(fn(...))
    get("rLBA", envir = asNamespace("EMC2"))(...)
  }

  mix_col <- function(base_par, component, share) {
    if (base_par %in% share) base_par else paste0(base_par, "_", component)
  }

  component_pars <- function(pars, component, share) {
    cols <- c(
      v  = paste0("v_", component),
      sv = paste0("sv_", component),
      b  = paste0("b_", component),
      A  = mix_col("A", component, share),
      t0 = mix_col("t0", component, share)
    )
    out <- pars[, unname(cols), drop = FALSE]
    colnames(out) <- names(cols)
    attr(out, "ok") <- attr(pars, "ok")
    out
  }

  race_ll_unique <- function(rt_vec, pars_c, dadm, ok) {
    n_rows <- nrow(dadm)
    n_acc  <- length(levels(dadm$R))
    w      <- dadm$winner
    lds    <- rep(-Inf, n_rows)

    out_of_race <- if ("RACE" %in% names(dadm)) {
      as.numeric(dadm$lR) > as.numeric(as.character(dadm$RACE))
    } else {
      logical(n_rows)
    }
    in_race  <- !out_of_race
    bad_pars <- in_race & (rowSums(is.na(pars_c)) > 0L)

    # Short-circuit rt <= t0 on winners: density is strictly 0 (`lds = -Inf`).
    eval_w <- w & in_race & ok & !bad_pars & !is.na(rt_vec) & (rt_vec > pars_c[, "t0"])
    if (any(eval_w)) {
      d_val <- d_lba(rt = rt_vec[eval_w], pars = pars_c[eval_w, , drop = FALSE], posdrift = TRUE)
      idx_w <- which(eval_w)
      pos_d <- !is.na(d_val) & d_val > 0
      if (any(pos_d)) lds[idx_w[pos_d]] <- log(d_val[pos_d])
      na_d  <- is.na(d_val)
      if (any(na_d))  lds[idx_w[na_d]]  <- NA_real_
    }
    bad_w <- w & in_race & (!ok | bad_pars | is.na(rt_vec))
    if (any(bad_w)) lds[bad_w] <- NA_real_

    if (n_acc > 1L) {
      nw <- !w
      # Out-of-race losers and sub-t0 active losers have survival probability 1 -> log(1) = 0.
      lds[nw & out_of_race] <- 0
      active_ok_l <- nw & in_race & ok & !bad_pars & !is.na(rt_vec)
      lds[active_ok_l & (rt_vec <= pars_c[, "t0"])] <- 0

      eval_l <- active_ok_l & (rt_vec > pars_c[, "t0"])
      if (any(eval_l)) {
        p_val <- p_lba(rt = rt_vec[eval_l], pars = pars_c[eval_l, , drop = FALSE], posdrift = TRUE)
        surv  <- 1 - p_val
        idx_l <- which(eval_l)
        pos_s <- !is.na(surv) & surv > 0
        if (any(pos_s)) lds[idx_l[pos_s]] <- log(surv[pos_s])
        na_s  <- is.na(surv)
        if (any(na_s))  lds[idx_l[na_s]]  <- NA_real_
      }
      bad_l <- nw & in_race & (!ok | bad_pars | is.na(rt_vec))
      if (any(bad_l)) lds[bad_l] <- NA_real_

      ok_eff   <- ok | (nw & out_of_race)
      trial_ok <- ok_eff[w] & (colSums(!matrix(ok_eff[nw], nrow = n_acc - 1L)) == 0L)
      ll <- if (n_acc == 2L) {
        lds[w] + lds[nw]
      } else {
        lds[w] + colSums(matrix(lds[nw], nrow = n_acc - 1L))
      }
    } else {
      trial_ok <- ok[w]
      ll <- lds[w]
    }

    trial_ok <- trial_ok & !is.na(ll)
    ll[!trial_ok] <- -Inf
    list(ll = ll, trial_ok = trial_ok)
  }

  mix_log_sum_exp <- function(ll_fast, ll_late, pi_vec, trial_ok) {
    n  <- length(ll_fast)
    a  <- rep(-Inf, n)
    b  <- rep(-Inf, n)
    ok <- trial_ok & !is.na(pi_vec) & pi_vec >= 0 & pi_vec <= 1

    pos_pi <- ok & pi_vec > 0 & is.finite(ll_fast)
    if (any(pos_pi)) a[pos_pi] <- log(pi_vec[pos_pi]) + ll_fast[pos_pi]

    pos_1m <- ok & pi_vec < 1 & is.finite(ll_late)
    if (any(pos_1m)) b[pos_1m] <- log1p(-pi_vec[pos_1m]) + ll_late[pos_1m]

    mx     <- pmax(a, b)
    ll_mix <- rep(-Inf, n)
    fin    <- is.finite(mx)
    if (any(fin)) {
      ll_mix[fin] <- mx[fin] + log(exp(a[fin] - mx[fin]) + exp(b[fin] - mx[fin]))
    }
    list(ll_mix = ll_mix, a = a, b = b)
  }

  environment()
}, envir = new.env(parent = baseenv()))

.mix_col         <- .MIXTURE_RUNTIME_ENV$mix_col
.component_pars  <- .MIXTURE_RUNTIME_ENV$component_pars
.race_ll_unique  <- .MIXTURE_RUNTIME_ENV$race_ll_unique
.mix_log_sum_exp <- .MIXTURE_RUNTIME_ENV$mix_log_sum_exp


#' Create an EMC2 `type = "RACE"` model closure for a Fast/Late Mixture LBA.
#'
#' @param share Character vector (subset of `c("t0", "A", "B")`) of parameters
#'   shared across the fast and late components. Default `character(0)` (all
#'   separate `*_fast` and `*_late` parameters).
#' @param soa   Cue-to-search onset asynchrony in seconds (default `CUE_SEARCH_SOA`).
#' @return Zero-argument function returning the EMC2 model specification list.
make_mixture_lba <- function(share = character(0), soa = CUE_SEARCH_SOA) {
  share <- validate_mixture_share(share)
  if (!is.numeric(soa) || length(soa) != 1L || !is.finite(soa) || soa < 0) {
    stop("make_mixture_lba: `soa` must be a finite non-negative number.", call. = FALSE)
  }

  p_types <- c(v_fast = 1, sv_fast = log(1))
  t_funcs <- c(v_fast = "identity", sv_fast = "exp")
  mm_list <- list(v_fast = c(-Inf, Inf), sv_fast = c(0, Inf))
  exc     <- numeric(0)

  add_par <- function(name, default_val, tf, bounds, exception_val = NULL) {
    p_types[[name]] <<- default_val
    t_funcs[[name]] <<- tf
    mm_list[[name]] <<- bounds
    if (!is.null(exception_val)) exc[[name]] <<- exception_val
  }

  if ("B" %in% share) {
    add_par("B", log(1), "exp", c(0, Inf))
  } else {
    add_par("B_fast", log(1), "exp", c(0, Inf))
  }
  if ("A" %in% share) {
    add_par("A", log(0), "exp", c(1e-4, Inf), exception_val = 0)
  } else {
    add_par("A_fast", log(0), "exp", c(1e-4, Inf), exception_val = 0)
  }
  if ("t0" %in% share) {
    add_par("t0", log(0), "exp", c(EMC2_LBA_MIN_T0, Inf))
  } else {
    add_par("t0_fast", log(0), "exp", c(EMC2_LBA_MIN_T0, Inf))
  }

  add_par("v_late",  1,      "identity", c(-Inf, Inf))
  add_par("sv_late", log(1), "exp",      c(0, Inf))
  if (!("B" %in% share))  add_par("B_late",  log(1), "exp", c(0, Inf))
  if (!("A" %in% share))  add_par("A_late",  log(0), "exp", c(1e-4, Inf), exception_val = 0)
  if (!("t0" %in% share)) add_par("t0_late", log(0), "exp", c(EMC2_LBA_MIN_T0, Inf))

  add_par("pi", 0, "pnorm", c(0, 1))

  minmax <- do.call(cbind, mm_list)

  model_env <- new.env(parent = .MIXTURE_RUNTIME_ENV)
  model_env$share   <- share
  model_env$soa     <- soa
  model_env$p_types <- p_types
  model_env$t_funcs <- t_funcs
  model_env$minmax  <- minmax
  model_env$exc     <- exc

  local({
    B_f_col <- mix_col("B", "fast", share)
    A_f_col <- mix_col("A", "fast", share)
    B_l_col <- mix_col("B", "late", share)
    A_l_col <- mix_col("A", "late", share)

    component_lls <- function(pars, dadm) {
      ok <- if (is.null(attr(pars, "ok"))) !logical(nrow(pars)) else attr(pars, "ok")
      p_fast <- component_pars(pars, "fast", share)
      p_late <- component_pars(pars, "late", share)

      res_fast <- race_ll_unique(dadm$rt,       p_fast, dadm, ok)
      res_late <- race_ll_unique(dadm$rt - soa, p_late, dadm, ok)
      trial_ok <- res_fast$trial_ok & res_late$trial_ok

      n_acc <- length(levels(dadm$R))
      if (n_acc > 1L && nrow(pars) > 0L && any(trial_ok)) {
        pi_mat <- matrix(pars[, "pi"], nrow = n_acc)[, trial_ok, drop = FALSE]
        ref_pi <- rep(pi_mat[1L, ], each = n_acc)
        if (any(abs(pi_mat - ref_pi) > 1e-12, na.rm = TRUE)) {
          stop("make_mixture_lba: `pi` varies across accumulators within a trial; `pi_formula` must be trial-level.",
               call. = FALSE)
        }
      }

      pi_vec <- pars[dadm$winner, "pi"]
      mixed  <- mix_log_sum_exp(res_fast$ll, res_late$ll, pi_vec, trial_ok)

      list(
        ll_fast  = res_fast$ll,
        ll_late  = res_late$ll,
        ll_mix   = mixed$ll_mix,
        log_w_f  = mixed$a,
        log_w_l  = mixed$b,
        pi       = pi_vec,
        trial_ok = trial_ok,
        expand   = attr(dadm, "expand")
      )
    }

    trial_ll <- function(pars, dadm, min_ll = log(1e-10)) {
      comp <- component_lls(pars, dadm)
      ll_u <- pmax(min_ll, comp$ll_mix)
      ll_u[is.na(ll_u)] <- min_ll
      if (is.null(comp$expand)) ll_u else ll_u[comp$expand]
    }

    trial_fast_prob <- function(pars, dadm) {
      comp <- component_lls(pars, dadm)
      p_u  <- comp$pi
      fin  <- is.finite(comp$ll_mix)
      if (any(fin)) {
        p_u[fin] <- exp(comp$log_w_f[fin] - comp$ll_mix[fin])
      }
      p_u <- pmin(pmax(p_u, 0), 1)
      if (is.null(comp$expand)) p_u else p_u[comp$expand]
    }

    rfun <- function(data, pars) {
      nr       <- length(levels(data$lR))
      n_trials <- nrow(pars) / nr
      out_of_race <- if ("RACE" %in% names(data)) {
        as.numeric(data$lR) > as.numeric(as.character(data$RACE))
      } else {
        logical(nrow(pars))
      }
      ok       <- if (is.null(attr(pars, "ok"))) rep(TRUE, nrow(pars)) else attr(pars, "ok")
      ok_eff   <- ok | out_of_race
      has_acc1 <- !matrix(out_of_race, nrow = nr)[1L, ]
      ok_trial <- has_acc1 & (colSums(!matrix(ok_eff, nrow = nr)) == 0L)

      first_idx <- seq.int(1L, nrow(pars), by = nr)
      pi_trial  <- pmin(pmax(pars[first_idx, "pi"], 0), 1)
      valid_tr  <- ok_trial & !is.na(pi_trial)

      R_chr  <- rep(NA_character_, n_trials)
      rt_out <- rep(NA_real_, n_trials)
      comp   <- rep(NA_character_, n_trials)

      if (any(valid_tr)) {
        valid_ids <- which(valid_tr)
        draw_fast <- stats::rbinom(length(valid_ids), size = 1L, prob = pi_trial[valid_ids]) == 1L
        fast_tr   <- valid_ids[draw_fast]
        late_tr   <- valid_ids[!draw_fast]

        trial_rows <- function(tr_idx) {
          as.vector(outer(seq_len(nr), (tr_idx - 1L) * nr, `+`))
        }

        if (length(fast_tr) > 0L) {
          rows_f <- trial_rows(fast_tr)
          pf     <- component_pars(pars[rows_f, , drop = FALSE], "fast", share)
          oor_f  <- out_of_race[rows_f]
          if (any(oor_f)) pf[oor_f, ] <- NA_real_
          sim_f  <- r_lba(data$lR[rows_f], pf, posdrift = TRUE, ok = ok[rows_f] & !oor_f)
          R_chr[fast_tr]  <- as.character(sim_f$R)
          rt_out[fast_tr] <- sim_f$rt
          comp[fast_tr]   <- ifelse(is.na(sim_f$R) | !is.finite(sim_f$rt), NA_character_, "fast")
        }
        if (length(late_tr) > 0L) {
          rows_l <- trial_rows(late_tr)
          pl     <- component_pars(pars[rows_l, , drop = FALSE], "late", share)
          oor_l  <- out_of_race[rows_l]
          if (any(oor_l)) pl[oor_l, ] <- NA_real_
          sim_l  <- r_lba(data$lR[rows_l], pl, posdrift = TRUE, ok = ok[rows_l] & !oor_l)
          R_chr[late_tr]  <- as.character(sim_l$R)
          rt_out[late_tr] <- sim_l$rt + soa
          comp[late_tr]   <- ifelse(is.na(sim_l$R) | !is.finite(sim_l$rt), NA_character_, "late")
        }
      }

      data.frame(
        R                 = factor(R_chr, levels = levels(data$lR)),
        rt                = rt_out,
        mixture_component = factor(comp, levels = c("fast", "late"))
      )
    }

    model_fn <- function() {
      list(
        type          = "RACE",
        c_name        = NULL,
        is_mixture    = TRUE,
        time_base     = "cue",
        soa           = soa,
        share         = share,
        p_types       = p_types,
        transform     = list(func = t_funcs),
        bound         = list(minmax = minmax, exception = exc),
        Ttransform    = function(pars, dadm = NULL) {
          ok <- attr(pars, "ok")
          pars <- cbind(
            pars,
            b_fast = pars[, B_f_col] + pars[, A_f_col],
            b_late = pars[, B_l_col] + pars[, A_l_col]
          )
          attr(pars, "ok") <- ok
          pars
        },
        rfun                      = rfun,
        component_log_likelihoods = component_lls,
        trial_log_likelihood      = trial_ll,
        trial_fast_prob           = trial_fast_prob,
        log_likelihood            = function(pars, dadm, model, min_ll = log(1e-10)) {
          sum(trial_ll(pars, dadm, min_ll = min_ll))
        }
      )
    }
  }, envir = model_env)

  model_env$model_fn
}
