#' =============================================================================
#' LBA Model Construction
#'
#' Factory function for all PAF LBA model variants. Owns the shared boilerplate
#' (design, prior object, make_emc). Each model script passes only what differs:
#' the parameter formulas plus any model-specific prior entries.
#'
#' Prior means/SDs for the intercepts (v, B, A, t0) come from the master
#' PRIOR_MU/PRIOR_SD tables in fit_config.R; every effect prior is supplied by
#' the model via extra_mu/extra_sd. t0 ~ 1 is the only formula fixed here (v, sv,
#' B are caller-supplied, A defaults to A ~ 1).
#' =============================================================================

source(file.path(Sys.getenv("PAF_REPO_ROOT", getwd()), "R", "utils.R"))
source_root("R/fit/fit_config.R")        # transitively: utils.R -> config.R
source_root("R/helpers/data.R")          # transitively: utils.R -> logging.R
source_root("R/helpers/emc2_api.R")      # emc_* wrappers
source_root("R/fit/helpers/mixture_lba.R")


# All EMC2 factor closures from R/helpers/data.R (default `functions` of build_lba_model()).
LBA_FUNCTIONS <- list(
  PrevTargetAtLoc  = PrevTargetAtLoc,
  CueAtLoc         = CueAtLoc,
  StimulusAtLoc    = StimulusAtLoc,
  TargetAtLoc      = TargetAtLoc,
  SearchDifficulty = SearchDifficulty
)


# -------------------------
#' Factory for all PAF LBA model variants.
#'
#' Owns the shared boilerplate (design, prior object, make_emc). Each model
#' script passes only what differs: the parameter formulas plus any
#' model-specific prior entries beyond the shared master table.
#'
#' Prior means/SDs are NOT hardcoded here: they are selected from the master
#' PRIOR_MU/PRIOR_SD tables in fit_config.R (intercepts only) merged with
#' extra_mu/extra_sd, by matching the design's `sampled_pars()`. A sampled
#' parameter lacking a mean or an SD in the merged table is a hard error.
#'
#' @param data       Data frame returned by filter_data().
#' @param v_formula  Formula object for drift rate, e.g.
#'                   `v ~ TargetAtLoc * SearchDifficulty`.
#' @param B_formula  Formula object for threshold, e.g. `B ~ 1` or
#'                   `B ~ PrevTargetAtLoc`.
#' @param A_formula  Formula object for start-point bound. Default `A ~ 1`.
#' @param sv_formula Formula object for drift SD, e.g. `sv ~ TargetAtLoc`.
#'                   Required (no default).
#' @param extra_mu   Named numeric vector of prior means for model-specific
#'                   parameters; overrides/extends the master table. Default `c()`.
#' @param extra_sd   Named numeric vector of prior SDs, parallel to `extra_mu`.
#' @param n_chains   Passed to make_emc(). Default 3.
#' @param functions  Named list of the factor closures passed to design();
#'                   default all of them (see `LBA_FUNCTIONS`). Pass only the
#'                   closures the formulas use to cut design() time.
#' @return An emc object ready for fit() / run_emc().
build_lba_model <- function(data,
                            v_formula,
                            B_formula,
                            sv_formula,
                            A_formula = A ~ 1,
                            extra_mu  = c(),
                            extra_sd  = c(),
                            n_chains  = 3,
                            functions = LBA_FUNCTIONS) {

  formulas_lba <- list(
    v_formula,
    sv_formula,
    B_formula,
    A_formula,
    t0 ~ 1
  )
  data <- .strip_sim_metadata_cols(data, formulas_lba)

  # --- Design ---
  LBA_design <- emc_design(
    data      = data,
    constants = CONSTANTS,
    functions = functions,
    formula   = formulas_lba
  )

  # --- Priors: select from the master table for exactly the sampled params ---
  # extra_mu/extra_sd override existing names and add model-specific ones.
  master_mu <- PRIOR_MU; master_mu[names(extra_mu)] <- extra_mu
  master_sd <- PRIOR_SD; master_sd[names(extra_sd)] <- extra_sd

  sp_names <- names(emc_sampled_pars(LBA_design))
  missing  <- setdiff(sp_names, intersect(names(master_mu), names(master_sd)))
  if (length(missing) > 0) {
    stop(sprintf(
      "No prior defined for sampled parameter(s): %s. Add them to PRIOR_MU/PRIOR_SD in fit_config.R or pass via extra_mu/extra_sd.",
      paste(missing, collapse = ", ")
    ))
  }
  mu    <- master_mu[sp_names]
  Sigma <- master_sd[sp_names]

  # --- Prior ---
  LBA_prior <- emc_prior(LBA_design, type = "standard", mu_mean = mu, mu_sd = Sigma)

  # --- Model object ---
  emc_make_emc(data, design = LBA_design, prior = LBA_prior, n_chains = n_chains)
}


# -------------------------
# Mixture-LBA Builder Helpers
# -------------------------

.check_formula_lhs <- function(f, expected_lhs) {
  if (!inherits(f, "formula") || length(f) != 3L || !identical(deparse(f[[2L]]), expected_lhs)) {
    stop(sprintf(
      "build_mixture_lba_model: expected a two-sided formula with LHS '%s' (e.g. %s ~ ...).",
      expected_lhs, expected_lhs
    ), call. = FALSE)
  }
  invisible(f)
}


#' Strip simulation-only diagnostic columns (e.g. `mixture_component`) before `EMC2::design()`.
#'
#' Prevents recovery refits on simulated mixture datasets from polluting
#' `design$Ffactors` (which would double `minimal_design` and block `dadm` reuse).
.strip_sim_metadata_cols <- function(data, formulas) {
  used_vars <- unique(unlist(lapply(formulas, all.vars)))
  if ("mixture_component" %in% used_vars) {
    stop("Model formulas cannot reference simulated diagnostic column 'mixture_component'.",
         call. = FALSE)
  }
  if (is.data.frame(data) && "mixture_component" %in% names(data)) {
    tb <- attr(data, "time_base")
    data$mixture_component <- NULL
    if (!is.null(tb)) attr(data, "time_base") <- tb
  }
  data
}


#' Validate that `pi_formula` is strictly trial-level (independent of accumulator `lR`).
#'
#' Closes the forbidden symbol set transitively over `LBA_FUNCTIONS` and `functions`
#' so custom wrapper closures that delegate to `TargetAtLoc` / `StimulusAtLoc` / `lR`
#' are also caught.
.validate_pi_formula <- function(pi_formula, functions) {
  .check_formula_lhs(pi_formula, "pi")
  rhs_vars <- all.vars(pi_formula[[3L]])
  if (length(rhs_vars) == 0L) return(invisible(pi_formula))

  all_fns   <- c(LBA_FUNCTIONS, if (is.list(functions)) functions else list())
  fn_names  <- if (is.null(names(all_fns))) character(0) else names(all_fns)[nzchar(names(all_fns))]
  forbidden <- unique(c("lR", grep("AtLoc$", fn_names, value = TRUE)))

  repeat {
    added <- FALSE
    for (nm in setdiff(fn_names, forbidden)) {
      fn <- all_fns[[nm]]
      if (is.function(fn) && any(forbidden %in% all.names(body(fn)))) {
        forbidden <- c(forbidden, nm)
        added     <- TRUE
      }
    }
    if (!added) break
  }

  bad <- intersect(rhs_vars, forbidden)
  if (length(bad) > 0L) {
    stop(sprintf(
      paste0("build_mixture_lba_model: `pi_formula` must be trial-level and cannot ",
             "depend on accumulator-level terms (%s). Use trial-level factors such as `cue_size`."),
      paste(bad, collapse = ", ")
    ), call. = FALSE)
  }
  invisible(pi_formula)
}


#' Default intercept prior tables (`mu` and `sd`) for a Mixture-LBA design.
.mixture_default_priors <- function(share) {
  mu <- c(v_fast = V_BASELINE_MU, v_late = V_BASELINE_MU, pi = PI_MU)
  sd <- c(v_fast = V_BASELINE_SD, v_late = V_BASELINE_SD, pi = PI_SD)

  if ("B" %in% share) {
    mu[["B"]] <- B_BASELINE_MU; sd[["B"]] <- B_BASELINE_SD
  } else {
    mu[c("B_fast", "B_late")] <- B_BASELINE_MU
    sd[c("B_fast", "B_late")] <- B_BASELINE_SD
  }
  if ("A" %in% share) {
    mu[["A"]] <- A_MU; sd[["A"]] <- A_SD
  } else {
    mu[c("A_fast", "A_late")] <- A_MU
    sd[c("A_fast", "A_late")] <- A_SD
  }
  if ("t0" %in% share) {
    mu[["t0"]] <- T0_MU; sd[["t0"]] <- T0_SD
  } else {
    mu[c("t0_fast", "t0_late")] <- T0_MU
    sd[c("t0_fast", "t0_late")] <- T0_SD
  }
  list(mu = mu, sd = sd)
}


#' Partition sampled mixture parameter names into integer block IDs for `make_emc(par_groups = ...)`.
#'
#' Always returns an integer vector (avoiding EMC2::make_emc()'s list-conversion bug
#' when every parameter is covered by the list).
.resolve_mixture_par_groups <- function(sp_names, hierarchy, par_groups) {
  if (hierarchy == "standard") {
    if (!is.null(par_groups)) {
      stop("build_mixture_lba_model: `par_groups` can only be supplied when `hierarchy = 'blocked'`.",
           call. = FALSE)
    }
    return(NULL)
  }

  if (is.null(par_groups)) {
    bucket <- ifelse(
      grepl("^(v|sv|B|A|t0)_fast($|_)", sp_names), "fast",
      ifelse(grepl("^(v|sv|B|A|t0)_late($|_)", sp_names), "late", "shared")
    )
    return(as.integer(match(bucket, unique(bucket))))
  }

  if (is.list(par_groups)) {
    out <- rep(NA_integer_, length(sp_names))
    for (i in seq_along(par_groups)) {
      unknown <- setdiff(par_groups[[i]], sp_names)
      if (length(unknown) > 0L) {
        stop(sprintf("build_mixture_lba_model: unknown parameter(s) in par_groups[[%d]]: %s",
                     i, paste(unknown, collapse = ", ")), call. = FALSE)
      }
      if (any(!is.na(out[sp_names %in% par_groups[[i]]]))) {
        stop("build_mixture_lba_model: duplicate parameter assignment across `par_groups`.",
             call. = FALSE)
      }
      out[sp_names %in% par_groups[[i]]] <- i
    }
    n_rem <- sum(is.na(out))
    if (n_rem > 0L) {
      out[is.na(out)] <- length(par_groups) + seq_len(n_rem)
    }
    return(as.integer(match(out, unique(out))))
  }

  if (!is.numeric(par_groups) || length(par_groups) != length(sp_names) || anyNA(par_groups)) {
    stop(sprintf(
      "build_mixture_lba_model: `par_groups` must be NULL, a list of parameter-name vectors, or an integer vector of length %d.",
      length(sp_names)
    ), call. = FALSE)
  }
  as.integer(match(par_groups, unique(par_groups)))
}


#' Factory for Fast/Late Mixture-LBA models in EMC2.
#'
#' Coexists alongside `build_lba_model()`. Builds a two-component mixture of
#' 4-location LBA races (`make_mixture_lba()`) on cue-locked data
#' (`time_base = "cue"`), anchoring both `sv_fast = log(1)` and `sv_late = log(1)`.
#'
#' @param data             Data frame loaded with `time_base = "cue"`.
#' @param v_fast_formula   Required formula for fast-race drift (`v_fast ~ ...`).
#' @param sv_fast_formula  Required formula for fast-race drift SD (`sv_fast ~ ...`).
#' @param v_late_formula   Required formula for late-race drift (`v_late ~ ...`).
#' @param sv_late_formula  Required formula for late-race drift SD (`sv_late ~ ...`).
#' @param B_fast_formula   Formula for fast threshold (`B_fast ~ ...`), required unless `"B" %in% share`.
#' @param B_late_formula   Formula for late threshold (`B_late ~ ...`), required unless `"B" %in% share`.
#' @param B_formula        Formula for shared threshold (`B ~ ...`), required when `"B" %in% share`.
#' @param A_fast_formula   Formula for fast start-point bound (default `A_fast ~ 1` unless `"A" %in% share`).
#' @param A_late_formula   Formula for late start-point bound (default `A_late ~ 1` unless `"A" %in% share`).
#' @param A_formula        Formula for shared start-point bound (default `A ~ 1` when `"A" %in% share`).
#' @param t0_fast_formula  Formula for fast non-decision time (default `t0_fast ~ 1` unless `"t0" %in% share`).
#' @param t0_late_formula  Formula for late non-decision time (default `t0_late ~ 1` unless `"t0" %in% share`).
#' @param t0_formula       Formula for shared non-decision time (default `t0 ~ 1` when `"t0" %in% share`).
#' @param pi_formula       Trial-level formula for fast-component mixing weight (default `pi ~ 1`).
#' @param share            Character vector (subset of `c("t0", "A", "B")`) shared across races.
#' @param hierarchy        Group covariance structure: `"blocked"` (default: fast, late, and pi/shared blocks)
#'                         or `"standard"` (single dense covariance matrix).
#' @param par_groups       Optional custom block assignment when `hierarchy = "blocked"`.
#' @param contrasts        Optional named contrast list passed to `EMC2::design()`; ordered
#'                         factors in `data` default to `stats::contr.treatment`.
#' @param soa              Cue-to-search onset asynchrony in seconds (default `CUE_SEARCH_SOA`).
#' @param rt_resolution    RT compression grid in seconds passed to `EMC2::make_emc()`
#'                         (default `0.001` = 1 ms eye-tracker resolution, avoiding 16.7 ms flooring near `soa + t0`).
#' @param extra_mu         Named numeric vector of effect prior means (and intercept overrides).
#' @param extra_sd         Named numeric vector of effect prior SDs, parallel to `extra_mu`.
#' @param n_chains         Number of MCMC chains passed to `make_emc()`. Default 3.
#' @param functions        Named list of factor closures passed to `design()` (default `LBA_FUNCTIONS`).
#' @return An `emc` object ready for `fit_to_convergence()`.
build_mixture_lba_model <- function(data,
                                    v_fast_formula,
                                    sv_fast_formula,
                                    v_late_formula,
                                    sv_late_formula,
                                    B_fast_formula  = NULL,
                                    B_late_formula  = NULL,
                                    B_formula       = NULL,
                                    A_fast_formula  = NULL,
                                    A_late_formula  = NULL,
                                    A_formula       = NULL,
                                    t0_fast_formula = NULL,
                                    t0_late_formula = NULL,
                                    t0_formula      = NULL,
                                    pi_formula      = pi ~ 1,
                                    share           = character(0),
                                    hierarchy       = c("blocked", "standard"),
                                    par_groups      = NULL,
                                    contrasts       = NULL,
                                    soa             = CUE_SEARCH_SOA,
                                    rt_resolution   = 0.001,
                                    extra_mu        = c(),
                                    extra_sd        = c(),
                                    n_chains        = 3,
                                    functions       = LBA_FUNCTIONS) {
  share     <- validate_mixture_share(share)
  hierarchy <- match.arg(hierarchy)

  if (!identical(attr(data, "time_base"), "cue")) {
    stop(paste0(
      "build_mixture_lba_model: `data` must carry `attr(data, 'time_base') == 'cue'` ",
      "(got ", if (is.null(attr(data, "time_base"))) "NULL" else sprintf("'%s'", attr(data, "time_base")),
      "). Declare `MODEL_DATA_ARGS <- list(time_base = 'cue')` or load data with `time_base = 'cue'`."
    ), call. = FALSE)
  }
  if ("rt" %in% names(data) && any(data$rt <= 0, na.rm = TRUE)) {
    stop("build_mixture_lba_model: `data$rt` contains non-positive values; mixture models require positive cue-locked RTs.",
         call. = FALSE)
  }
  if (all(c("rt", "cue_rt") %in% names(data)) &&
      any(abs(data$rt - data$cue_rt) > 1e-6, na.rm = TRUE)) {
    stop("build_mixture_lba_model: `data$rt` differs from `data$cue_rt`; mixture models require cue-locked `rt == cue_rt`.",
         call. = FALSE)
  }

  if (missing(v_fast_formula))  stop("build_mixture_lba_model: `v_fast_formula` is required.", call. = FALSE)
  if (missing(sv_fast_formula)) stop("build_mixture_lba_model: `sv_fast_formula` is required.", call. = FALSE)
  if (missing(v_late_formula))  stop("build_mixture_lba_model: `v_late_formula` is required.", call. = FALSE)
  if (missing(sv_late_formula)) stop("build_mixture_lba_model: `sv_late_formula` is required.", call. = FALSE)

  .check_formula_lhs(v_fast_formula,  "v_fast")
  .check_formula_lhs(sv_fast_formula, "sv_fast")
  .check_formula_lhs(v_late_formula,  "v_late")
  .check_formula_lhs(sv_late_formula, "sv_late")
  .validate_pi_formula(pi_formula, functions)

  resolve_pair <- function(par_name, shared_f, fast_f, late_f, default_rhs = NULL) {
    if (par_name %in% share) {
      if (!is.null(fast_f) || !is.null(late_f)) {
        stop(sprintf(
          "build_mixture_lba_model: '%s' is in `share`; supply `%s_formula` instead of `%s_fast_formula` / `%s_late_formula`.",
          par_name, par_name, par_name, par_name
        ), call. = FALSE)
      }
      if (is.null(shared_f)) {
        if (is.null(default_rhs)) {
          stop(sprintf("build_mixture_lba_model: `%s_formula` is required when '%s' is in `share`.",
                       par_name, par_name), call. = FALSE)
        }
        shared_f <- stats::as.formula(sprintf("%s ~ %s", par_name, default_rhs), env = globalenv())
      }
      .check_formula_lhs(shared_f, par_name)
      return(list(shared = shared_f))
    }

    if (!is.null(shared_f)) {
      stop(sprintf(
        "build_mixture_lba_model: `%s_formula` was supplied, so '%s' must be listed in `share`.",
        par_name, par_name
      ), call. = FALSE)
    }
    if (is.null(fast_f)) {
      if (is.null(default_rhs)) {
        stop(sprintf("build_mixture_lba_model: `%s_fast_formula` is required.", par_name), call. = FALSE)
      }
      fast_f <- stats::as.formula(sprintf("%s_fast ~ %s", par_name, default_rhs), env = globalenv())
    }
    if (is.null(late_f)) {
      if (is.null(default_rhs)) {
        stop(sprintf("build_mixture_lba_model: `%s_late_formula` is required.", par_name), call. = FALSE)
      }
      late_f <- stats::as.formula(sprintf("%s_late ~ %s", par_name, default_rhs), env = globalenv())
    }
    .check_formula_lhs(fast_f, paste0(par_name, "_fast"))
    .check_formula_lhs(late_f, paste0(par_name, "_late"))
    list(fast = fast_f, late = late_f)
  }

  B_res  <- resolve_pair("B",  B_formula,  B_fast_formula,  B_late_formula,  default_rhs = NULL)
  A_res  <- resolve_pair("A",  A_formula,  A_fast_formula,  A_late_formula,  default_rhs = "1")
  t0_res <- resolve_pair("t0", t0_formula, t0_fast_formula, t0_late_formula, default_rhs = "1")

  formulas <- Filter(Negate(is.null), list(
    v_fast_formula,
    sv_fast_formula,
    if ("B" %in% share) B_res$shared else B_res$fast,
    if ("A" %in% share) A_res$shared else A_res$fast,
    if ("t0" %in% share) t0_res$shared else t0_res$fast,
    v_late_formula,
    sv_late_formula,
    if (!("B" %in% share)) B_res$late else NULL,
    if (!("A" %in% share)) A_res$late else NULL,
    if (!("t0" %in% share)) t0_res$late else NULL,
    pi_formula
  ))
  data <- .strip_sim_metadata_cols(data, formulas)

  # Ordered factors in `data` (cue_size, search_difficulty) otherwise trigger
  # contr.poly in design_model()/make_data() while minimal_design() uses
  # contr.treatment; default ordered columns to contr.treatment so names match.
  ord_cols <- names(data)[vapply(data, is.ordered, logical(1))]
  eff_contrasts <- contrasts
  if (length(ord_cols) > 0L) {
    ord_defaults <- stats::setNames(rep(list(stats::contr.treatment), length(ord_cols)), ord_cols)
    if (is.null(eff_contrasts)) {
      eff_contrasts <- ord_defaults
    } else {
      add_ord <- setdiff(names(ord_defaults), names(eff_contrasts))
      eff_contrasts[add_ord] <- ord_defaults[add_ord]
    }
  }

  mix_model <- make_mixture_lba(share = share, soa = soa)
  design_args <- list(
    data      = data,
    model     = mix_model,
    constants = MIXTURE_CONSTANTS,
    functions = functions,
    formula   = formulas
  )
  if (!is.null(eff_contrasts)) design_args$contrasts <- eff_contrasts
  mix_design <- do.call(emc_design, design_args)

  defaults  <- .mixture_default_priors(share)
  master_mu <- defaults$mu; master_mu[names(extra_mu)] <- extra_mu
  master_sd <- defaults$sd; master_sd[names(extra_sd)] <- extra_sd

  sp_names <- names(emc_sampled_pars(mix_design))
  missing  <- setdiff(sp_names, intersect(names(master_mu), names(master_sd)))
  if (length(missing) > 0L) {
    stop(sprintf(
      "No prior defined for sampled parameter(s): %s. Supply them via extra_mu/extra_sd.",
      paste(missing, collapse = ", ")
    ), call. = FALSE)
  }
  mu    <- master_mu[sp_names]
  Sigma <- master_sd[sp_names]

  pg_vec    <- .resolve_mixture_par_groups(sp_names, hierarchy = hierarchy, par_groups = par_groups)
  mix_prior <- emc_prior(mix_design, type = "standard", mu_mean = mu, mu_sd = Sigma)

  if (is.null(pg_vec)) {
    emc_make_emc(data, design = mix_design, prior = mix_prior, n_chains = n_chains,
                 rt_resolution = rt_resolution)
  } else {
    emc_make_emc(data, design = mix_design, prior = mix_prior, n_chains = n_chains,
                 par_groups = pg_vec, rt_resolution = rt_resolution)
  }
}
