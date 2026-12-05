#' =============================================================================
#' Logging utilities (cross-cutting: used by both fit and eval code).
#'
#' Pure I/O helpers with no dependencies on EMC2 or any config. Provides
#' timestamped dual-target logging (console + file), structured error reporting
#' with stack traces, and config variable serialisation.
#'
#' Source chain: logging.R -> utils.R
#' =============================================================================

source(file.path(Sys.getenv("PAF_REPO_ROOT", getwd()), "R", "utils.R"))


# -------------------------
#' Write a timestamped message to a log file, optionally echoing to console.
#' @param msg         Character string to log.
#' @param file_path   Path to the log file (appended to), or NULL to log to the
#'   console only (as fit_to_convergence(log_file = NULL) documents).
#' @param console_print Logical; if TRUE the message is also cat()-ed to stdout.
log_msg <- function(msg, file_path, console_print = FALSE) {
  timestamped_msg <- paste0("[", Sys.time(), "] :: ", msg, "\n")
  if (is.null(file_path)) {
    cat(timestamped_msg)
    return(invisible(NULL))
  }
  if (!check_valid_string(file_path)) stop(sprintf("Invalid Log File Path: %s", file_path))
  if (console_print) {
    cat(timestamped_msg)
  }
  cat(timestamped_msg, file = file_path, append = TRUE)
}


#' Source a config file into a private environment and log all its non-function variables.
#' @param config_path Path to the R config script to introspect.
#' @param log_file    Path to the log file (appended to).
log_config_variables <- function(config_path, log_file) {
  if (!check_valid_string(config_path)) stop(sprintf("Invalid Config Path: %s", config_path))
  if (!check_valid_string(log_file))    stop(sprintf("Invalid Log File Path: %s", log_file))

  cnfg_env <- new.env()
  source(config_path, local = cnfg_env)

  log_msg("--- SESSION CONFIGURATION ---", log_file, console_print = FALSE)
  for (v in Filter(function(v) !is.function(get(v, envir = cnfg_env)), ls(cnfg_env))) {
    val_str <- paste(get(v, envir = cnfg_env), collapse = ", ")
    log_msg(sprintf("  %-25s : %s", v, val_str), log_file, console_print = FALSE)
  }
  log_msg("------------------------------\n", log_file, console_print = FALSE)
}


#' Log a structured error with message, immediate call site, and full stack trace.
#' @param err      An error condition object (from tryCatch).
#' @param log_file Path to the log file (appended to).
#' @param context  Optional string identifying where the error occurred.
log_error <- function(err, log_file, context = "") {
  failed_call <- paste(deparse(conditionCall(err)), collapse = "\n")
  stack_trace <- paste(
    lapply(sys.calls(), function(x) paste(deparse(x), collapse = "\n")),
    collapse = "\n  -> "
  )
  err_msg <- sprintf(
    "FAILED [%s]\n  Error Message: %s\n  Immediate Call: %s\n  Full Stack Trace:\n  %s",
    context, err$message, failed_call, stack_trace
  )
  log_msg(err_msg, log_file, console_print = TRUE)
}


# =============================================================================
#  Per-run delimiters for append-only fit logs.
#
#  Every fit_cloud.R run APPENDS to the model's log (spot retries and --resume
#  runs share one file). A run opens with a RUN START header and, if it ends
#  normally (converged, max_tries exhausted, or a caught error), closes with a
#  RUN SUMMARY block, so a reader only needs the bottom of the file.
#  A run killed by SIGTERM (spot reclaim) writes NO summary: a RUN START header
#  without a following RUN SUMMARY is the signal that the run was interrupted.
# =============================================================================

.RUN_START_PREFIX   <- "===== RUN START "
.RUN_SUMMARY_PREFIX <- "===== RUN SUMMARY "


.utc_stamp <- function(time = Sys.time()) format(time, "%Y-%m-%d %H:%M:%S UTC", tz = "UTC")


#' Number of RUN START headers in a log file (0 when the file is missing).
count_run_starts <- function(log_file) {
  if (!file.exists(log_file)) return(0L)
  sum(startsWith(readLines(log_file, warn = FALSE), .RUN_START_PREFIX))
}


#' Format the header block that opens a run (pure).
#' @param fields Named list of key: value pairs; NULL / NA values render as "NA".
format_run_header <- function(fields, time = Sys.time()) {
  val <- function(x) if (length(x) == 0L || all(is.na(x))) "NA" else paste(x, collapse = ", ")
  c(sprintf("%s%s =====", .RUN_START_PREFIX, .utc_stamp(time)),
    sprintf("%s: %s", names(fields), vapply(fields, val, character(1))))
}


#' Append a RUN START header (no timestamp prefix, so it stays grep-able).
write_run_header <- function(log_file, fields, time = Sys.time()) {
  if (!check_valid_string(log_file)) stop(sprintf("Invalid Log File Path: %s", log_file))
  cat(format_run_header(fields, time), "", sep = "\n", file = log_file, append = TRUE)
}


#' Format the RUN SUMMARY block that closes a run (pure; NA-safe).
#'
#' @param status        "CONVERGED", "NOT_CONVERGED" or "ERROR".
#' @param error_message Message shown after "ERROR: " (collapsed to one line).
#' @param groups        Named list (mu, alpha, sigma2, correlation) of
#'   list(max_rhat, min_ess, max_rhat_thr, min_ess_thr); a group without
#'   thresholds (NULL / NA) is printed as descriptive. NULL / missing groups
#'   print NA.
#' @param worst_mu      Named numeric of the largest mu Rhats (first 5 shown).
format_run_summary <- function(model, status, runs_in_log, job, attempt, wall_hours,
                               tries, sample_iters, groups = list(), worst_mu = NULL,
                               output = NA_character_, error_message = NULL,
                               time = Sys.time()) {
  num <- function(x, d) if (length(x) == 0L) "NA" else ifelse(is.na(x), "NA", formatC(x, format = "f", digits = d))
  str <- function(x)    if (length(x) == 0L) "NA" else ifelse(is.na(x), "NA", as.character(x))
  status_str <- switch(match.arg(status, c("CONVERGED", "NOT_CONVERGED", "ERROR")),
    CONVERGED     = "CONVERGED",
    NOT_CONVERGED = "NOT_CONVERGED (max_tries)",
    ERROR         = paste0("ERROR: ", gsub("[[:space:]]+", " ", paste(str(error_message), collapse = " "))))

  group_line <- function(key) {
    g <- groups[[key]]
    rhat_thr <- g$max_rhat_thr; ess_thr <- g$min_ess_thr
    has_thr  <- length(rhat_thr) == 1L && !is.na(rhat_thr) && is.finite(rhat_thr) &&
                length(ess_thr)  == 1L && !is.na(ess_thr)  && ess_thr > 0
    paste0(sprintf("%s: max_rhat %s%s, min_ess %s%s", key,
                   num(g$max_rhat, 4), if (has_thr) sprintf(" (target %s)", num(rhat_thr, 2)) else "",
                   num(g$min_ess, 0),  if (has_thr) sprintf(" (target %s)", num(ess_thr, 0)) else ""),
           if (!has_thr) " (descriptive)" else "")
  }
  worst <- if (length(worst_mu) == 0L) "NA" else {
    w <- head(worst_mu[order(worst_mu, decreasing = TRUE)], 5L)
    nm <- if (is.null(names(w))) seq_along(w) else names(w)
    paste(sprintf("%s (%s)", nm, num(unname(w), 4)), collapse = ", ")
  }

  c(sprintf("%s%s =====", .RUN_SUMMARY_PREFIX, .utc_stamp(time)),
    sprintf("model: %s", str(model)),
    sprintf("status: %s", status_str),
    sprintf("runs_in_log: %s", str(runs_in_log)),
    sprintf("this_run: job %s attempt %s, wall %s h, tries %s",
            str(job), str(attempt), num(wall_hours, 2), str(tries)),
    sprintf("sample_iters_total: %s", str(sample_iters)),
    group_line("mu"),
    group_line("alpha"),
    group_line("sigma2"),
    group_line("correlation"),
    sprintf("worst_mu_params: %s", worst),
    sprintf("output: %s", str(output)),
    "===== END SUMMARY =====")
}
