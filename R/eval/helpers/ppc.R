#' =============================================================================
#' PPC Eval Helpers (step 4)
#'
#' Computes distribution-fit statistics (per-subject KS), choice-proportion
#' tables, and quantile probability function (QPF) tables from a list of posterior
#' predictive datasets. All computations are data-level (not parameter-level), so
#' they are valid for any model, including ones with structurally
#' unidentifiable parameters.
#'
#' Exports:
#'   compute_dist_stats()         -- per-subject KS + BH FDR
#'   compute_choice_proportions() -- predicted vs obs saccade target fractions
#'   compute_qpf_table()          -- predicted vs obs RT quantile functions
#'                                   (marginal, or stratified by response type)
#'   compute_rt_density_table()   -- binned RT density (total + fast/late mixture sub-densities)
#'   ppc_rt_label()               -- RT axis label for "search" vs "cue" time_base
#'   plot_ppc_dist_stats()        -- violin/jitter of the KS D statistic
#'   plot_ppc_choice()            -- predicted ribbon + observed points (choice)
#'   plot_ppc_qpf()               -- marginal QPF overlay
#'   plot_ppc_qpf_by_response()   -- QPF stratified by T/D/E response type
#'   plot_ppc_cdf()               -- defective CDF reconstructed from QPF + choice
#'   plot_ppc_rt_density()        -- bimodal RT density ribbon + observed step overlay
#'
#' Dependencies: dplyr, ggplot2 (plots only).
#' Source chain: ppc.R -> eval_config.R -> config.R, utils.R
#' =============================================================================

source(file.path(Sys.getenv("PAF_REPO_ROOT", getwd()), "R", "utils.R"))


# =============================================================================
# Internal helpers
# =============================================================================

# Extract the stimulus type at the response location for each row.
# S is a comma-separated string (e.g. "T,E,E,D"); R is the 1-based location.
# Returns character vector: "T" = target, "D" = difficult distractor, "E" = easy.
.response_type <- function(data) {
  clean_S <- gsub(",", "", as.character(data$S))
  loc_idx <- as.integer(as.character(data$R))   # label, not factor code
  substr(clean_S, loc_idx, loc_idx)
}

# Rows of `df` in the condition cell `cond` (one row of the `group_vars`
# columns). Compared on labels, so identical labels match even when the
# factors' level sets differ (e.g. an unused NONE cue level in the simulations).
.in_cell <- function(df, cond, group_vars) {
  Reduce(`&`, lapply(group_vars, function(g) as.character(df[[g]]) == as.character(cond[[g]])))
}

# Unique condition cells of `data` (one row per combination of `group_vars`).
.conditions <- function(data, group_vars) {
  missing <- setdiff(group_vars, names(data))
  if (length(missing) > 0L)
    stop(sprintf("Grouping variable(s) not in the data: %s", paste(missing, collapse = ", ")), call. = FALSE)
  unique(data[, group_vars, drop = FALSE])
}

# The `group_vars` columns of one cell as a named list, for binding onto a result row.
.cell_cols <- function(cond, group_vars) {
  stats::setNames(lapply(group_vars, function(g) cond[[g]]), group_vars)
}

# Shared model colour map for multi-model plots: assigns palette colours to
# whatever models are present in a plot's data (generic, not a fixed family).
# model_colors() is defined in R/eval/eval_config.R (sourced by the driver).
.model_colors <- function(df) model_colors(sort(unique(as.character(df$model))))


#' Resolve a single RT axis label from one or more model `time_base` tags.
#'
#' Errors if models on incompatible clocks (`"search"` vs `"cue"`) are combined
#' on the same RT axis.
#'
#' @param time_base Character vector of `"search"` and/or `"cue"` (default `"search"`).
#' @return `"RT from search onset (s)"` or `"RT from cue onset (s)"`.
ppc_rt_label <- function(time_base = "search") {
  if (is.null(time_base) || length(time_base) == 0L) time_base <- "search"
  tbs <- unique(as.character(time_base))
  bad <- setdiff(tbs, c("search", "cue"))
  if (length(bad) > 0L) {
    stop(sprintf("Invalid time_base '%s': expected 'search' or 'cue'.", paste(bad, collapse = ", ")),
         call. = FALSE)
  }
  if (length(tbs) > 1L) {
    stop("Cannot plot models with different time_base clocks ('search' vs 'cue') on the same RT axis; subset MODEL_NAMES.",
         call. = FALSE)
  }
  if (tbs == "cue") "RT from cue onset (s)" else "RT from search onset (s)"
}


# =============================================================================
# compute_dist_stats()
# =============================================================================

#' Per-subject distribution fit statistics: two-sample KS + BH FDR.
#'
#' Pools all T simulated RT vectors per subject into one predictive sample,
#' then runs ks.test() (base R, two-sample) against observed RTs.
#' FDR (Benjamini-Hochberg) is applied to KS p-values across subjects within
#' this model (not across models).
#'
#' Note: the KS test has lower power than a tail-sensitive test (e.g.
#' Anderson-Darling) for tail differences, but is sufficient here:
#' (a) the pooled predicted sample is extremely large
#' (T x N_obs per subject), giving very high power; (b) QPF plots directly
#' surface tail misfit more informatively than any formal tail-sensitive test.
#'
#' @param ppc_list   List of T simulated data frames (from fit_ppc_cloud.R).
#' @param obs_data   Observed data frame; must have columns subjects, rt.
#' @param model_name Character; model identifier added to the output.
#' @return data.frame with columns: model, subject, ks_d, ks_p,
#'   ks_p_fdr, fdr_pass.
compute_dist_stats <- function(ppc_list, obs_data, model_name) {
  subjects <- unique(obs_data$subjects)
  # Subjects are matched on labels, so factor vs numeric or differing level sets agree.
  rows <- lapply(subjects, function(subj) {
    obs_rt  <- obs_data$rt[as.character(obs_data$subjects) == as.character(subj)]
    pred_rt <- unlist(lapply(ppc_list, function(d) d$rt[as.character(d$subjects) == as.character(subj)]))
    if (length(obs_rt) < 2L || length(pred_rt) < 2L) {
      return(data.frame(model = model_name, subject = subj,
                        ks_d = NA_real_, ks_p = NA_real_,
                        stringsAsFactors = FALSE))
    }
    ks_res <- ks.test(obs_rt, pred_rt)
    data.frame(model   = model_name,
               subject = subj,
               ks_d    = unname(ks_res$statistic),
               ks_p    = ks_res$p.value,
               stringsAsFactors = FALSE)
  })
  out <- do.call(rbind, rows)

  # BH FDR correction on KS p-values within this model
  out$ks_p_fdr <- p.adjust(out$ks_p, method = "BH")
  out$fdr_pass <- !is.na(out$ks_p_fdr) & out$ks_p_fdr >= PPC_KS_ALPHA
  out
}


# =============================================================================
# compute_choice_proportions()
# =============================================================================

#' Predicted vs observed saccade target proportions per condition.
#'
#' Response types: "T" (target), "D" (difficult distractor), "E" (easy distractor),
#' classified from the stimulus string S at the response location R.
#'
#' For each condition cell (the `group_vars` combinations, default experiment x
#' cue_size x search_difficulty), computes the proportion of saccades to each response type. Prediction is summarised as
#' median + 90% CI across T draws.
#'
#' @param ppc_list   List of T simulated data frames.
#' @param obs_data   Observed data frame; must have S, R and the `group_vars` columns.
#' @param model_name Character model identifier.
#' @param group_vars Character vector of grouping columns present in both the
#'                   observed and simulated data. Default PPC_GROUP_VARS
#'                   (experiment, cue_size, search_difficulty).
#' @return Long-format data.frame with columns: model, <group_vars>,
#'   response_type, obs, pred_median, pred_ci_lo, pred_ci_hi.
compute_choice_proportions <- function(ppc_list, obs_data, model_name, group_vars = PPC_GROUP_VARS) {
  resp_types <- c("T", "D", "E")

  obs_data$response_type <- .response_type(obs_data)
  conditions <- .conditions(obs_data, group_vars)

  rows <- lapply(seq_len(nrow(conditions)), function(r) {
    cond <- conditions[r, , drop = FALSE]
    obs_sel <- .in_cell(obs_data, cond, group_vars)

    lapply(resp_types, function(rt) {
      obs_prop <- mean(obs_data$response_type[obs_sel] == rt)

      draw_vals <- vapply(ppc_list, function(d) {
        sim_sel <- .in_cell(d, cond, group_vars)
        if (sum(sim_sel) == 0L) return(NA_real_)
        d$response_type <- .response_type(d)
        mean(d$response_type[sim_sel] == rt)
      }, numeric(1L))

      data.frame(
        model             = model_name,
        .cell_cols(cond, group_vars),
        response_type     = rt,
        obs               = obs_prop,
        pred_median       = median(draw_vals, na.rm = TRUE),
        pred_ci_lo        = quantile(draw_vals, 0.05, na.rm = TRUE),
        pred_ci_hi        = quantile(draw_vals, 0.95, na.rm = TRUE),
        stringsAsFactors  = FALSE
      )
    })
  })

  out <- do.call(rbind, unlist(rows, recursive = FALSE))
  rownames(out) <- NULL
  out
}


# =============================================================================
# compute_qpf_table()
# =============================================================================

#' Quantile probability function table: predicted vs observed RT quantiles.
#'
#' QPF quantiles: 10th, 25th, 50th, 75th, 90th percentile of RT per condition.
#' Predictions are summarised as median + 90% CI across the T draws.
#'
#' @param ppc_list    List of T simulated data frames.
#' @param obs_data    Observed data frame; must have rt and the `group_vars`
#'                    columns (and S, R when by_response=TRUE).
#' @param model_name  Character model identifier.
#' @param by_response Logical (default FALSE). When TRUE, stratify by response
#'                    type (T/D/E); adds a response_type column to the output.
#'                    Sparse cells (fewer than min_n observed trials of that type)
#'                    are silently skipped.
#' @param min_n       Minimum observed trials required per (condition x response_type)
#'                    cell when by_response=TRUE (default 10).
#' @param group_vars Character vector of grouping columns present in both the
#'                    observed and simulated data. Default PPC_GROUP_VARS.
#' @return Long-format data.frame. Columns: model, <group_vars>, quantile, obs,
#'   pred_median, pred_ci_lo, pred_ci_hi. Plus response_type when by_response=TRUE.
compute_qpf_table <- function(ppc_list, obs_data, model_name,
                               by_response = FALSE, min_n = 10L,
                               group_vars = PPC_GROUP_VARS) {
  probs <- c(0.10, 0.25, 0.50, 0.75, 0.90)

  # Pre-annotate with response type once (avoids recomputing per draw per cell)
  if (by_response) {
    obs_data$response_type <- .response_type(obs_data)
    ppc_list <- lapply(ppc_list, function(d) {
      d$response_type <- .response_type(d)
      d
    })
    rt_loop <- c("T", "D", "E")
  } else {
    rt_loop <- list(NULL)   # single NULL sentinel: run once without RT filter
  }

  conditions <- .conditions(obs_data, group_vars)

  rows <- lapply(seq_len(nrow(conditions)), function(r) {
    cond     <- conditions[r, , drop = FALSE]
    cond_sel <- .in_cell(obs_data, cond, group_vars)

    rt_results <- lapply(rt_loop, function(rt) {
      obs_sel <- if (is.null(rt)) cond_sel else cond_sel & obs_data$response_type == rt

      # Skip sparse cells
      n_req <- if (is.null(rt)) 2L else min_n
      if (sum(obs_sel) < n_req) return(NULL)

      prob_results <- lapply(probs, function(p) {
        obs_q <- quantile(obs_data$rt[obs_sel], p)

        draw_vals <- vapply(ppc_list, function(d) {
          sim_sel <- .in_cell(d, cond, group_vars)
          if (!is.null(rt)) sim_sel <- sim_sel & d$response_type == rt
          if (sum(sim_sel) < 2L) return(NA_real_)
          quantile(d$rt[sim_sel], p)
        }, numeric(1L))

        row <- data.frame(
          model             = model_name,
          .cell_cols(cond, group_vars),
          quantile          = p,
          obs               = obs_q,
          pred_median       = median(draw_vals, na.rm = TRUE),
          pred_ci_lo        = quantile(draw_vals, 0.05, na.rm = TRUE),
          pred_ci_hi        = quantile(draw_vals, 0.95, na.rm = TRUE),
          stringsAsFactors  = FALSE
        )
        if (!is.null(rt)) row$response_type <- rt
        row
      })
      prob_results   # list of 5 data.frames
    })
    unlist(rt_results, recursive = FALSE)   # flatten rt x probs into list of DFs
  })

  all_rows <- Filter(Negate(is.null), unlist(rows, recursive = FALSE))
  if (length(all_rows) == 0L) return(data.frame())
  out <- do.call(rbind, all_rows)
  rownames(out) <- NULL
  out
}


# =============================================================================
# compute_rt_density_table()
# =============================================================================

#' Binned RT density table: observed vs posterior predictive (plus fast/late sub-densities).
#'
#' Evaluates histogram densities `count / (N_cell * bin_width)` on shared regular
#' bins (default 25 ms width, matching Toledano et al., 2024 Figs. 3 & 8) so a
#' bimodal fast/late trough around ~230 ms is resolved directly. When simulated
#' draws carry `mixture_component` (`"fast"` / `"late"`), also emits additive
#' `"fast"` and `"late"` sub-density rows (`d_fast + d_late = d_total` per draw).
#'
#' @param ppc_list   List of T simulated data frames (each with `rt`, plus optional
#'                   `mixture_component`).
#' @param obs_data   Observed data frame with `rt` and `group_vars`.
#' @param model_name Character model identifier.
#' @param bin_width  Histogram bin width in seconds (default `0.025`). Ignored if `breaks` given.
#' @param breaks     Optional numeric vector of strictly increasing bin edges.
#' @param group_vars Character vector of grouping columns (default `"experiment"`;
#'                   pass `character(0)` to pool all rows).
#' @return Long-format `data.frame` with columns: `model`, `<group_vars>`,
#'   `component` (`"total"`, plus `"fast"` and `"late"` when present),
#'   `bin_lo`, `bin_hi`, `bin_mid`, `obs_density`, `pred_median`, `pred_ci_lo`, `pred_ci_hi`.
compute_rt_density_table <- function(ppc_list, obs_data, model_name,
                                     bin_width = 0.025, breaks = NULL,
                                     group_vars = "experiment") {
  if (is.null(breaks)) {
    # Derive histogram range from observed RTs so untruncated right-tail LBA outliers
    # (e.g. 50-10,000 s when all 4 drifts draw near 0) cannot explode bin counts or squash plots.
    obs_rts <- obs_data$rt[is.finite(obs_data$rt)]
    if (length(obs_rts) == 0L) return(data.frame())
    lo <- floor(min(obs_rts) / bin_width) * bin_width
    hi <- ceiling(max(obs_rts) / bin_width) * bin_width
    if (hi <= lo) hi <- lo + bin_width
    breaks <- seq(lo, hi, by = bin_width)
  } else {
    if (!is.numeric(breaks) || length(breaks) < 2L || anyNA(breaks) || any(diff(breaks) <= 0)) {
      stop("breaks must be a strictly increasing numeric vector of length >= 2.", call. = FALSE)
    }
  }

  n_bins <- length(breaks) - 1L
  widths <- diff(breaks)
  mids   <- breaks[-length(breaks)] + widths / 2

  bin_counts <- function(x) {
    x <- x[is.finite(x) & x >= breaks[1L] & x <= breaks[length(breaks)]]
    if (length(x) == 0L) return(integer(n_bins))
    graphics::hist(x, breaks = breaks, plot = FALSE, include.lowest = TRUE, right = TRUE)$counts
  }

  has_mix <- length(ppc_list) > 0L &&
    all(vapply(ppc_list, function(d) "mixture_component" %in% names(d), logical(1)))
  components <- if (has_mix) c("total", "fast", "late") else "total"

  use_groups <- length(group_vars) > 0L
  conditions <- if (use_groups) .conditions(obs_data, group_vars) else data.frame(.all = 1L)

  rows <- lapply(seq_len(nrow(conditions)), function(r) {
    cond    <- conditions[r, , drop = FALSE]
    obs_sel <- if (use_groups) .in_cell(obs_data, cond, group_vars) else rep(TRUE, nrow(obs_data))
    n_obs   <- sum(obs_sel & is.finite(obs_data$rt))
    if (n_obs == 0L) return(NULL)

    obs_tot_dens <- bin_counts(obs_data$rt[obs_sel]) / (n_obs * widths)

    comp_dfs <- lapply(components, function(comp_name) {
      draw_mat <- vapply(ppc_list, function(d) {
        sim_sel <- if (use_groups) .in_cell(d, cond, group_vars) else rep(TRUE, nrow(d))
        n_cell  <- sum(sim_sel & is.finite(d$rt))
        if (n_cell == 0L) return(rep(NA_real_, n_bins))
        sub_sel <- if (comp_name == "total") {
          sim_sel
        } else {
          sim_sel & !is.na(d$mixture_component) & as.character(d$mixture_component) == comp_name
        }
        bin_counts(d$rt[sub_sel]) / (n_cell * widths)
      }, numeric(n_bins))

      if (!is.matrix(draw_mat)) draw_mat <- matrix(draw_mat, nrow = n_bins)

      base_cols <- c(
        list(model = rep(model_name, n_bins)),
        if (use_groups) lapply(.cell_cols(cond, group_vars), rep, times = n_bins) else list(),
        list(
          component   = rep(comp_name, n_bins),
          bin_lo      = breaks[-length(breaks)],
          bin_hi      = breaks[-1L],
          bin_mid     = mids,
          obs_density = if (comp_name == "total") obs_tot_dens else rep(NA_real_, n_bins),
          pred_median = apply(draw_mat, 1L, stats::median, na.rm = TRUE),
          pred_ci_lo  = apply(draw_mat, 1L, stats::quantile, probs = 0.05, na.rm = TRUE, names = FALSE),
          pred_ci_hi  = apply(draw_mat, 1L, stats::quantile, probs = 0.95, na.rm = TRUE, names = FALSE)
        )
      )
      as.data.frame(base_cols, stringsAsFactors = FALSE)
    })
    do.call(rbind, comp_dfs)
  })

  kept <- Filter(Negate(is.null), rows)
  if (length(kept) == 0L) return(data.frame())
  out <- do.call(rbind, kept)
  rownames(out) <- NULL
  out
}


# =============================================================================
# Plot builders (require ggplot2; not called from CI test suite)
# =============================================================================

#' Violin + jitter of KS D statistic per model, coloured by fdr_pass.
#'
#' @param stats_df Output of compute_dist_stats() (possibly rbind across models).
#' @return A ggplot.
plot_ppc_dist_stats <- function(stats_df) {
  library(ggplot2)
  stats_df$fdr_label <- ifelse(is.na(stats_df$fdr_pass), NA_character_,
                               ifelse(stats_df$fdr_pass, "pass", "fail"))
  stats_df$fdr_label <- factor(stats_df$fdr_label, levels = c("pass", "fail"))
  ggplot(stats_df, aes(model, ks_d, colour = fdr_label)) +
    geom_violin(fill = NA, colour = "grey60", width = 0.8) +
    geom_jitter(width = 0.15, size = 1.5, alpha = 0.7) +
    scale_colour_manual(values = c(pass = "#2c7fb8", fail = "#d7301f"),
                        na.value = "grey60", name = "FDR pass",
                        na.translate = FALSE) +
    labs(x = NULL, y = "KS D statistic",
         title = "PPC distribution fit per subject (step 4)",
         subtitle = paste0("KS FDR threshold = ", PPC_KS_ALPHA,
                           " (Benjamini-Hochberg within model)")) +
    theme_bw(base_size = 12) +
    theme(axis.text.x = element_text(angle = 20, hjust = 1))
}


#' Default x variable of the PPC figures: the first grouping variable other than
#' `experiment` (cue_size for the default PPC_GROUP_VARS).
#'
#' @param group_vars Grouping columns in use (default PPC_GROUP_VARS).
#' @return A single column name.
ppc_x_var <- function(group_vars = PPC_GROUP_VARS) {
  x <- setdiff(group_vars, "experiment")
  if (length(x) == 0L) stop("group_vars has no variable besides 'experiment' to use as x.")
  x[[1L]]
}


#' Predicted (ribbon + line) vs observed (points) saccade proportions.
#'
#' @param choice_df Output of compute_choice_proportions().
#' @param x_var     Grouping column to use as x-axis (default: ppc_x_var()).
#' @return A ggplot, faceted by model.
plot_ppc_choice <- function(choice_df, x_var = ppc_x_var()) {
  library(ggplot2)
  stopifnot(x_var %in% names(choice_df))
  resp_colors <- c(T = "#2c7fb8", D = "#d7301f", E = "#f0a500")
  choice_df$x_val <- factor(choice_df[[x_var]])
  ggplot(choice_df, aes(x_val, group = response_type)) +
    geom_ribbon(aes(ymin = pred_ci_lo, ymax = pred_ci_hi, fill = response_type),
                alpha = 0.25) +
    geom_line(aes(y = pred_median, colour = response_type), linewidth = 0.8) +
    geom_point(aes(y = obs, colour = response_type), size = 2) +
    facet_wrap(~model) +
    scale_colour_manual(values = resp_colors, name = "response type",
                        labels = c(T = "target", D = "difficult", E = "easy")) +
    scale_fill_manual(values = resp_colors, name = "response type",
                      labels = c(T = "target", D = "difficult", E = "easy")) +
    labs(x = x_var, y = "proportion",
         title = sprintf("PPC choice proportions by %s (step 4)", x_var),
         subtitle = "Line + ribbon = posterior predictive median + 90% CI; points = observed") +
    theme_bw(base_size = 12) +
    theme(legend.position = "bottom")
}


#' Marginal QPF overlay: predicted (ribbon + line) vs observed (points) RT quantiles.
#'
#' @param qpf_df  Output of compute_qpf_table() with by_response=FALSE (default).
#' @param x_var   Grouping column for the x-axis (default: ppc_x_var()).
#' @return A ggplot, faceted by model x quantile.
plot_ppc_qpf <- function(qpf_df, x_var = ppc_x_var(), time_base = "search") {
  library(ggplot2)
  stopifnot(x_var %in% names(qpf_df))
  rt_lab <- ppc_rt_label(time_base)
  qpf_df$x_val   <- factor(qpf_df[[x_var]])
  qpf_df$q_label <- sprintf("q%02.0f", qpf_df$quantile * 100)
  ggplot(qpf_df, aes(x_val, group = 1L)) +
    geom_ribbon(aes(ymin = pred_ci_lo, ymax = pred_ci_hi),
                fill = "#2c7fb8", alpha = 0.25) +
    geom_line(aes(y = pred_median), colour = "#2c7fb8", linewidth = 0.8) +
    geom_point(aes(y = obs), colour = "#d7301f", size = 2) +
    facet_grid(q_label ~ model) +
    labs(x = x_var, y = rt_lab,
         title = sprintf("QPF: predicted vs observed RT quantiles by %s (step 4)", x_var),
         subtitle = "Blue line + ribbon = posterior predictive median + 90% CI; red = observed") +
    theme_bw(base_size = 12) +
    theme(axis.text.x = element_text(angle = 20, hjust = 1))
}


#' QPF stratified by response type: predicted vs observed RT quantiles.
#'
#' Mirrors Strickland et al. (2026) paper 2 Fig. 14-15 style: quantile per
#' response type (target / difficult distractor / easy distractor) by condition.
#' Each model is shown in a different colour, overlaid on the same axes.
#'
#' @param qpf_resp_df  Output of compute_qpf_table(by_response = TRUE).
#' @param x_var        Grouping column for the x-axis (default: ppc_x_var()).
#' @return A ggplot, faceted by quantile x response_type, coloured by model.
plot_ppc_qpf_by_response <- function(qpf_resp_df, x_var = ppc_x_var(), time_base = "search") {
  library(ggplot2)
  stopifnot("response_type" %in% names(qpf_resp_df),
            x_var %in% names(qpf_resp_df))
  rt_lab <- ppc_rt_label(time_base)

  resp_labels <- c(T = "target", D = "difficult distractor", E = "easy distractor")
  qpf_resp_df$x_val     <- factor(qpf_resp_df[[x_var]])
  qpf_resp_df$q_label   <- sprintf("q%02.0f", qpf_resp_df$quantile * 100)
  qpf_resp_df$resp_label <- factor(resp_labels[qpf_resp_df$response_type],
                                    levels = resp_labels)

  ggplot(qpf_resp_df, aes(x_val, colour = model, fill = model, group = model)) +
    geom_ribbon(aes(ymin = pred_ci_lo, ymax = pred_ci_hi),
                alpha = 0.15, colour = NA) +
    geom_line(aes(y = pred_median), linewidth = 0.7) +
    # Observed: open white circles with coloured border (per Strickland et al.)
    geom_point(aes(y = obs), shape = 21, fill = "white", stroke = 1.2, size = 2) +
    facet_grid(q_label ~ resp_label) +
    scale_colour_manual(values = .model_colors(qpf_resp_df)) +
    scale_fill_manual(values = .model_colors(qpf_resp_df)) +
    labs(x = x_var, y = rt_lab,
         title = sprintf("QPF by response type: predicted vs observed by %s (step 4)", x_var),
         subtitle = paste0("Coloured line + ribbon = posterior predictive median + 90% CI; ",
                           "open circle = observed")) +
    theme_bw(base_size = 12) +
    theme(axis.text.x = element_text(angle = 20, hjust = 1),
          legend.position = "bottom")
}


#' Defective CDF (step 4): reconstructed from QPF-by-response + choice proportions.
#'
#' Implements the canonical EMC2 PPC visualization (Stevenson et al. 2026, paper 1
#' Figs 6/9): p(RT <= t, R = r) vs t per condition x response type.
#'
#' The CDF is _reconstructed_ (not recomputed from raw draws): at each quantile
#' level p, x = RT quantile and y = p * choice_proportion, because
#'   p(RT <= q_p, R = r) = P(R = r) * p(RT <= q_p | R = r) = CP_r * p.
#'
#' Ribbon reflects 90% CI on the choice-proportion axis (dominant uncertainty
#' source). All active models overlaid; observed shown in black.
#'
#' @param qpf_resp_df  Output of compute_qpf_table(by_response = TRUE).
#' @param choice_df    Output of compute_choice_proportions().
#' @param x_facet      Grouping column to facet columns by (default: ppc_x_var(group_vars)).
#' @param group_vars   Grouping columns the tables were computed with (default
#'                     PPC_GROUP_VARS); they are the merge keys of the two tables.
#' @return A ggplot, faceted by response_type (rows) x x_facet (columns).
plot_ppc_cdf <- function(qpf_resp_df, choice_df, x_facet = ppc_x_var(group_vars),
                         group_vars = PPC_GROUP_VARS, time_base = "search") {
  library(ggplot2)
  stopifnot("response_type" %in% names(qpf_resp_df),
            x_facet %in% group_vars)
  rt_lab <- ppc_rt_label(time_base)

  # ---- Merge QPF with choice proportions ----
  merge_keys <- c("model", group_vars, "response_type")
  cp_sub <- choice_df[, c(merge_keys, "obs", "pred_median", "pred_ci_lo", "pred_ci_hi"),
                       drop = FALSE]
  names(cp_sub)[names(cp_sub) == "obs"]        <- "cp_obs"
  names(cp_sub)[names(cp_sub) == "pred_median"] <- "cp_pred_med"
  names(cp_sub)[names(cp_sub) == "pred_ci_lo"]  <- "cp_pred_lo"
  names(cp_sub)[names(cp_sub) == "pred_ci_hi"]  <- "cp_pred_hi"

  cdf_df <- merge(qpf_resp_df, cp_sub, by = merge_keys, all.x = TRUE)

  # ---- Defective CDF values: y = quantile_level * choice_proportion ----
  cdf_df$y_obs      <- cdf_df$quantile * cdf_df$cp_obs
  cdf_df$y_pred_med <- cdf_df$quantile * cdf_df$cp_pred_med
  cdf_df$y_pred_lo  <- cdf_df$quantile * cdf_df$cp_pred_lo
  cdf_df$y_pred_hi  <- cdf_df$quantile * cdf_df$cp_pred_hi

  resp_labels <- c(T = "target", D = "difficult distractor", E = "easy distractor")
  cdf_df$resp_label <- factor(resp_labels[cdf_df$response_type], levels = resp_labels)
  cdf_df$facet_x    <- factor(cdf_df[[x_facet]])

  # Observed CDF: model-independent -- deduplicate so black line is drawn once
  obs_cdf <- unique(cdf_df[, c(group_vars, "response_type", "resp_label", "facet_x",
                                "quantile", "obs", "y_obs")])
  obs_cdf$group_id <- interaction(c(obs_cdf[group_vars], list(obs_cdf$response_type)))

  # ---- Plot ----
  ggplot() +
    # Predicted: CI ribbon (y-axis) + median trace, one per model
    geom_ribbon(data = cdf_df,
                aes(x = pred_median, ymin = y_pred_lo, ymax = y_pred_hi,
                    group = model, fill = model),
                alpha = 0.15, colour = NA) +
    geom_line(data = cdf_df,
              aes(x = pred_median, y = y_pred_med, group = model, colour = model),
              linewidth = 0.8) +
    geom_point(data = cdf_df,
               aes(x = pred_median, y = y_pred_med, colour = model),
               size = 1.5) +
    # Observed: single black trace per panel
    geom_line(data = obs_cdf,
              aes(x = obs, y = y_obs, group = group_id),
              colour = "black", linewidth = 0.9) +
    geom_point(data = obs_cdf,
               aes(x = obs, y = y_obs),
               colour = "black", size = 2) +
    facet_grid(resp_label ~ facet_x) +
    scale_colour_manual(values = .model_colors(cdf_df)) +
    scale_fill_manual(values = .model_colors(cdf_df)) +
    labs(x = rt_lab,
         y = "p(RT ≤ t,  R = r)",
         title = sprintf("Defective CDF by %s (step 4)", x_facet),
         subtitle = paste0("Black = observed; coloured = predicted median + 90% CI ",
                           "(reconstructed from QPF x choice proportion)")) +
    theme_bw(base_size = 12) +
    theme(legend.position = "bottom")
}


#' Bimodal RT density PPC plot: observed histogram density vs predictive ribbon (+ fast/late components).
#'
#' @param density_df Output of `compute_rt_density_table()`.
#' @param time_base  `"search"` or `"cue"` (or vector across plotted models).
#' @param group_vars Grouping columns used to build `density_df` (default `"experiment"`).
#' @return A `ggplot` object.
plot_ppc_rt_density <- function(density_df, time_base = "search", group_vars = "experiment") {
  library(ggplot2)
  rt_lab  <- ppc_rt_label(time_base)
  tot_df  <- density_df[density_df$component == "total", , drop = FALSE]
  sub_df  <- density_df[density_df$component %in% c("fast", "late"), , drop = FALSE]

  p <- ggplot() +
    geom_col(data = tot_df,
             aes(x = bin_mid, y = obs_density, width = bin_hi - bin_lo),
             fill = "grey85", colour = "grey55", linewidth = 0.25) +
    geom_ribbon(data = tot_df,
                aes(x = bin_mid, ymin = pred_ci_lo, ymax = pred_ci_hi),
                fill = "#2c7fb8", alpha = 0.25) +
    geom_line(data = tot_df,
              aes(x = bin_mid, y = pred_median),
              colour = "#2c7fb8", linewidth = 0.85)

  if (nrow(sub_df) > 0L) {
    sub_df$component <- factor(sub_df$component, levels = c("fast", "late"))
    p <- p +
      geom_line(data = sub_df,
                aes(x = bin_mid, y = pred_median, colour = component),
                linetype = "dashed", linewidth = 0.75) +
      scale_colour_manual(values = c(fast = "#d7301f", late = "#238b45"),
                          name = "mixture component")
  }

  if (length(group_vars) > 0L && all(group_vars %in% names(density_df))) {
    rhs <- paste(group_vars, collapse = " + ")
    p <- p + facet_grid(stats::as.formula(sprintf("model ~ %s", rhs)))
  } else {
    p <- p + facet_wrap(~model)
  }

  p +
    labs(x = rt_lab,
         y = "density (1/s)",
         title = "PPC RT density distribution (step 4)",
         subtitle = paste0("Grey bars = observed; blue ribbon/line = total predictive median + 90% CI",
                           if (nrow(sub_df) > 0L) "; dashed = fast/late mixture components" else "")) +
    theme_bw(base_size = 12) +
    theme(legend.position = "bottom")
}
