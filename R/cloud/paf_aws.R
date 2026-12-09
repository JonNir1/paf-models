#' =============================================================================
#' Agent-facing AWS Batch wrapper CLI. Run from the repo root, normally through
#' scripts/paf-aws.ps1:
#'
#'   whoami                                   role name + region only
#'   plan <kind> <args...> [+ <kind> <args...>]... [--ref <branch>]
#'        [--market spot|on-demand] [--env NAME=VALUE]...
#'   launch <plan-id>                         re-validate, then submit
#'   status [plan-id|job-id]
#'   logs <job-id> [--tail N] [--attempt K]   last attempt by default; K is 1-based
#'   terminate <job-id|plan-id>
#'   cost                                     month-to-date vs budget
#'   sync <kind>                              S3 results -> main checkout outputs/
#'   ls [prefix] [--recursive]                key, size, last-modified under s3://jon-nir/paf-models/
#'                                            (prefix matched like `aws s3 ls`: end it with / for a folder)
#'   get <key>                                one object -> main checkout outputs/ (a sync kind's folder,
#'                                            else outputs/s3/<key>); never overwrites
#'   promote [--include-sensitivity] [--replace-newer]
#'                                            results/fit -> inputs/fit (latest per model); never overwrites
#'                                            unless --replace-newer, and then only a same-name copy whose
#'                                            source is strictly newer and whose model has no unfinished fit/resume job
#'
#' Credentials come only from the SSO profile `paf-agent`; if the session has
#' expired the user must run `aws sso login --profile paf-agent` themselves.
#' =============================================================================

source(file.path(Sys.getenv("PAF_REPO_ROOT", getwd()), "R", "utils.R"))
source_root("R/helpers/logging.R")
source_root("R/cloud/helpers/plan.R")
source_root("R/cloud/helpers/sync.R")

JOB_ID_REGEX <- "^[A-Za-z0-9-]{8,64}$"
TERMINAL_STATES <- c("SUCCEEDED", "FAILED")


say <- function(...) cat(..., "\n", sep = "")


#' Job ids of a plan's latest `launched` event (ledger).
plan_job_ids <- function(plan_id) {
  events <- Filter(function(r) identical(r$event, "launched") && identical(r$plan_id, plan_id), ledger_read())
  if (length(events) == 0L) stop(sprintf("Plan %s has no launched jobs in the ledger", plan_id), call. = FALSE)
  as.character(unlist(events[[length(events)]]$job_ids))
}


#' Hourly price a plan recorded for a kind's instance type (NA if the plan file is gone).
recorded_price <- function(plan_id, kind) {
  path <- plan_path(plan_id)
  if (!file.exists(path)) return(NA_real_)
  plan <- jsonlite::fromJSON(path, simplifyVector = FALSE)
  type <- Filter(function(j) identical(j$kind, kind), plan$jobs)[[1]]$instance_type
  as.numeric(or_default(plan$prices[[type]], NA_real_))
}


#' Hours of each attempt of a job (describe-jobs `attempts[]`), skipping attempts that never ran.
#' Falls back to the job-level times when Batch lists no attempts.
attempt_hours <- function(j) {
  spans <- lapply(or_default(j$attempts, list()), function(a) c(a$startedAt, a$stoppedAt))
  spans <- Filter(function(s) length(s) == 2L, spans)
  if (length(spans) == 0L && !is.null(j$startedAt) && !is.null(j$stoppedAt)) spans <- list(c(j$startedAt, j$stoppedAt))
  vapply(spans, function(s) (s[[2]] - s[[1]]) / 3.6e6, numeric(1))
}


#' Log one `finished` event per job that reached a terminal state and has none yet.
#'
#' Every attempt (a spot reclaim starts a fresh instance) is costed with its own overhead, so
#' `runtime_hours` is the summed attempt time, not just the last attempt's.
record_finished <- function(jobs) {
  done <- ledger_finished_jobs()
  for (j in jobs) {
    if (!j$status %in% TERMINAL_STATES || j$jobId %in% done) next
    per_attempt <- attempt_hours(j)
    if (length(per_attempt) == 0L) next
    hours <- sum(per_attempt)
    overhead <- INSTANCE_OVERHEAD_HOURS * length(per_attempt)
    plan_id <- or_default(j$tags$PlanId, "unknown")
    kind <- or_default(j$tags$Kind, "unknown")
    price <- recorded_price(plan_id, kind)
    ledger_append("finished", plan_id, list(job_id = j$jobId, kind = kind, status = j$status,
                                            n_attempts = length(per_attempt),
                                            attempt_hours = round(per_attempt, 4),
                                            runtime_hours = round(hours, 4),
                                            overhead_hours = overhead,
                                            est_actual_cost_usd = round((hours + overhead) * price, 4)))
  }
}


print_jobs <- function(jobs) {
  for (j in jobs) {
    hours <- if (!is.null(j$startedAt)) ((or_default(j$stoppedAt, as.numeric(Sys.time()) * 1000)) - j$startedAt) / 3.6e6 else NA_real_
    say(sprintf("%s  %-10s %-28s %s", j$jobId, j$status, j$jobName,
                if (is.na(hours)) "" else fmt_hours(hours)))
    if (!is.null(j$statusReason)) say("    ", substr(redact_aws_text(j$statusReason), 1L, 200L))
  }
}


cmd_whoami <- function(args) {
  who <- aws_assert_role()
  say(sprintf("role: %s\nregion: %s", who$role, who$region))
}


cmd_plan <- function(args) {
  plan <- plan_create(parse_plan_args(args))
  cat(format_plan(plan), sep = "\n")
}


cmd_launch <- function(args) {
  if (length(args) != 1L) stop("usage: launch <plan-id>", call. = FALSE)
  ids <- plan_launch(args[[1]])
  say(sprintf("Launched %d job(s) for plan %s:", length(ids), args[[1]]))
  for (id in ids) say("  ", id)
  say("Check progress with: scripts/paf-aws.ps1 status ", args[[1]])
}


cmd_status <- function(args) {
  aws_assert_role()
  target <- if (length(args) >= 1L) args[[1]] else NULL
  if (is.null(target)) {
    records <- ledger_read()
    launched <- unlist(lapply(Filter(function(r) identical(r$event, "launched"), records), function(r) r$job_ids))
    ids <- setdiff(launched, ledger_finished_jobs(records))
    if (length(ids) == 0L) return(say("No unfinished jobs in the ledger."))
  } else if (grepl(PLAN_ID_REGEX, target)) {
    ids <- plan_job_ids(target)
  } else if (grepl(JOB_ID_REGEX, target)) {
    ids <- target
  } else stop("usage: status [plan-id|job-id]", call. = FALSE)
  jobs <- aws_describe_jobs(ids)
  record_finished(jobs)
  print_jobs(jobs)
}


#' Attempts of a job as list(stream, reason, current) in order; a job without attempts[] is one attempt.
#'
#' Batch adds an `attempts[]` entry only when an attempt stops, so the live attempt of a running
#' retry shows up only as `container.logStreamName`; it is appended as a current attempt.
job_attempts <- function(job) {
  att <- or_default(job$attempts, list())
  if (length(att) == 0L) return(list(list(stream = job$container$logStreamName, reason = job$statusReason, current = FALSE)))
  out <- lapply(att, function(a) list(stream = a$container$logStreamName, reason = or_default(a$statusReason, a$container$reason),
                                      current = FALSE))
  live <- job$container$logStreamName
  if (!is.null(live) && !identical(live, out[[length(out)]]$stream)) {
    out[[length(out) + 1L]] <- list(stream = live, reason = NULL, current = TRUE)
  }
  out
}


#' Attempt (1-based) to show: `--attempt K`, default the last; errors on an invalid K.
choose_attempt <- function(args, n) {
  if (!"--attempt" %in% args) return(n)
  k <- suppressWarnings(parse_int_arg(args, "--attempt"))
  if (is.null(k) || is.na(k) || k < 1L || k > n) {
    stop(sprintf("--attempt must be an integer from 1 to %d (this job has %d attempt(s))", n, n), call. = FALSE)
  }
  k
}


cmd_logs <- function(args) {
  aws_assert_role()
  usage <- "usage: logs <job-id> [--tail N] [--attempt K]"
  if (length(args) < 1L || !grepl(JOB_ID_REGEX, args[[1]])) stop(usage, call. = FALSE)
  tail <- parse_int_arg(args, "--tail")
  tail <- if (is.null(tail) || is.na(tail)) 50L else min(max(tail, 1L), 1000L)
  job <- aws_describe_jobs(args[[1]])[[1]]
  attempts <- job_attempts(job)
  k <- choose_attempt(args, length(attempts))
  say(sprintf("Job %s: %d attempt(s), showing attempt %d%s", args[[1]], length(attempts), k,
              if (length(attempts) > 1L) " (use --attempt K for another)" else ""))
  for (i in seq_along(attempts)) {
    reason <- attempts[[i]]$reason
    say(sprintf("  %s attempt %d: %s%s%s", if (i == k) ">" else " ", i,
                if (is.null(attempts[[i]]$stream)) "no log stream" else "log stream",
                if (attempts[[i]]$current) ", running" else "",
                if (is.null(reason)) "" else paste0(", ", substr(redact_aws_text(reason), 1L, 120L))))
  }
  stream <- attempts[[k]]$stream
  if (is.null(stream)) stop(sprintf("Attempt %d has no log stream (not started?)", k), call. = FALSE)
  cat(redact_aws_text(aws_log_events(stream, tail)), sep = "\n")
}


cmd_terminate <- function(args) {
  aws_assert_role()
  if (length(args) != 1L) stop("usage: terminate <job-id|plan-id>", call. = FALSE)
  ids <- if (grepl(PLAN_ID_REGEX, args[[1]])) plan_job_ids(args[[1]]) else if (grepl(JOB_ID_REGEX, args[[1]])) args[[1]] else
    stop("usage: terminate <job-id|plan-id>", call. = FALSE)
  jobs <- aws_describe_jobs(ids)
  for (j in jobs) {
    if (j$status %in% TERMINAL_STATES) next
    aws_terminate_job(j$jobId)
    ledger_append("terminated", or_default(j$tags$PlanId, "unknown"), list(job_id = j$jobId, kind = or_default(j$tags$Kind, "unknown")))
    say("terminated ", j$jobId)
  }
  say("Done (jobs already finished were left alone).")
}


cmd_cost <- function(args) {
  aws_assert_role()
  mtd <- month_to_date_spend()
  say(sprintf("Month-to-date account spend: %s of %s budget (%s)", fmt_usd(mtd$amount), fmt_usd(MONTHLY_BUDGET_USD),
              if (mtd$cached) sprintf("cached, fetched %s", format(mtd$fetched_at, PLAN_TIME_FORMAT, tz = "UTC")) else "fresh"))
  month <- format(Sys.time(), "%Y-%m", tz = "UTC")
  finished <- Filter(function(r) identical(r$event, "finished") && startsWith(r$ts, month), ledger_read())
  est <- sum(vapply(finished, function(r) as.numeric(or_default(r$est_actual_cost_usd, 0)), numeric(1)), na.rm = TRUE)
  say(sprintf("Ledger: %d finished job(s) this month, est. compute cost %s", length(finished), fmt_usd(est)))
}


cmd_sync <- function(args) {
  aws_assert_role()
  if (length(args) != 1L) stop(sprintf("usage: sync <%s>", paste(names(SYNC_TARGETS), collapse = "|")), call. = FALSE)
  res <- sync_results(args[[1]])
  say(sprintf("%d downloaded, %d already present (never overwritten).", sum(res$status == "downloaded"), sum(res$status == "exists")))
  for (f in res$file[res$status == "downloaded"]) say("  + ", f)
}


cmd_ls <- function(args) {
  usage <- "usage: ls [prefix] [--recursive]"
  recursive <- "--recursive" %in% args
  rest <- setdiff(args, "--recursive")
  if (length(rest) > 1L || any(startsWith(rest, "--"))) stop(usage, call. = FALSE)
  prefix <- if (length(rest) == 1L) s3_project_key(rest[[1]]) else ""   # validate before any AWS call
  aws_assert_role()
  res <- aws_s3_ls(prefix, recursive = recursive)
  is_dir <- is.na(res$size)
  say(sprintf("%s%s: %d object(s), %d folder(s), %.0f bytes%s", s3_uri(""), prefix, sum(!is_dir), sum(is_dir),
              sum(res$size, na.rm = TRUE), if (recursive) " (recursive)" else ""))
  for (i in seq_len(nrow(res))) {
    say(sprintf("  %-24s %14s  %s", if (is_dir[[i]]) "" else res$last_modified[[i]],
                if (is_dir[[i]]) "DIR" else sprintf("%.0f", res$size[[i]]), res$key[[i]]))
  }
}


cmd_get <- function(args) {
  if (length(args) != 1L || startsWith(args[[1]], "--")) stop("usage: get <key>", call. = FALSE)
  s3_project_key(args[[1]])   # validate before any AWS call
  aws_assert_role()
  res <- get_object(args[[1]])
  if (res$status == "exists") return(say("Already present, not overwritten: ", res$path))
  say(sprintf("Downloaded %s (%.0f bytes) -> %s", s3_uri(res$key), res$size, res$path))
}


#' Model (plus `--suffix`) a fit/resume job writes, from its plan args (`--resume <file>.rds` or
#' `--model-script <path>`); NA if unknown. fit_cloud.R names its output `<model><suffix>`.
job_model <- function(args) {
  resume <- parse_str_arg(args, "--resume")
  script <- parse_str_arg(args, "--model-script")
  base <- if (!is.null(resume)) fit_file_model(basename(resume)) else if (!is.null(script)) {
    tryCatch(model_script_name(file.path(Sys.getenv("PAF_REPO_ROOT", getwd()), script)), error = function(e) NA_character_)
  } else NA_character_
  if (is.na(base)) return(NA_character_)
  paste0(base, or_default(parse_str_arg(args, "--suffix"), ""))
}


#' Launched fit/resume jobs without a `finished` event, with the model each writes.
#'
#' The `launched` event records only job ids and kinds, so each job's args come from the plan file
#' (same position as in the event) and a `--model-script` is resolved to its MODEL_NAME in the current
#' checkout. Anything that cannot be resolved is returned in `unknown` (the safe direction: it blocks).
#' @return list(models, jobs, unknown): models/jobs are parallel vectors.
unfinished_fit_models <- function(records = ledger_read()) {
  finished <- ledger_finished_jobs(records)
  out <- list(models = character(0), jobs = character(0), unknown = character(0))
  for (r in Filter(function(r) identical(r$event, "launched"), records)) {
    ids <- as.character(unlist(r$job_ids))
    kinds <- as.character(unlist(r$kinds))
    todo <- which(!ids %in% finished & kinds %in% c("fit", "resume"))
    if (length(todo) == 0L) next
    path <- plan_path(r$plan_id)
    plan_jobs <- if (file.exists(path)) jobs_of_plan(path) else list()
    for (i in todo) {
      same <- length(plan_jobs) >= i && identical(plan_jobs[[i]]$kind, kinds[[i]])
      model <- if (same) job_model(as.character(unlist(plan_jobs[[i]]$args))) else NA_character_
      if (is.na(model)) {
        out$unknown <- c(out$unknown, ids[[i]])
      } else {
        out$models <- c(out$models, model)
        out$jobs <- c(out$jobs, ids[[i]])
      }
    }
  }
  out
}


jobs_of_plan <- function(path) tryCatch(jsonlite::fromJSON(path, simplifyVector = FALSE)$jobs, error = function(e) list())


cmd_promote <- function(args) {
  aws_assert_role()
  replace <- "--replace-newer" %in% args
  busy <- if (replace) unfinished_fit_models() else list(models = character(0), jobs = character(0), unknown = character(0))
  log_replace <- function(file, old, new) {
    ledger_append("promote_replaced", "promote", list(file = file, old_modified = old, new_modified = new))
  }
  res <- promote_fits(include_sensitivity = "--include-sensitivity" %in% args, replace_newer = replace,
                      busy = busy,
                      on_replace = log_replace)
  count <- function(s) sum(res$status == s)
  say(sprintf("%d promoted, %d replaced, %d kept (inputs/fit/ copy not older), %d stale, %d blocked.",
              count("promoted"), count("replaced"), count("exists"), count("stale"), count("blocked")))
  for (i in seq_len(nrow(res))) {
    st <- res$status[[i]]
    say(sprintf("  %-9s %s", st, res$file[[i]]))
    times <- sprintf("results/fit modified %s, inputs/fit modified %s", res$src_modified[[i]], res$dst_modified[[i]])
    if (st == "replaced") say("            replaced inputs/fit/", res$file[[i]], " (", times, ")")
    if (st == "stale") say("            stale: newer source in results/fit (", times, ")")
    if (st == "blocked") say("            refused: ", res$note[[i]])
  }
  if (count("stale") > 0L) say("Stale copies were left alone. If the newer results/fit file is the one you want, re-run with --replace-newer.")
}


COMMANDS <- list(whoami = cmd_whoami, plan = cmd_plan, launch = cmd_launch, status = cmd_status, logs = cmd_logs,
                 terminate = cmd_terminate, cost = cmd_cost, sync = cmd_sync, ls = cmd_ls, get = cmd_get,
                 promote = cmd_promote)


main <- function(argv) {
  tryCatch({
    aws_guard_env()
    if (length(argv) == 0L || !argv[[1]] %in% names(COMMANDS)) {
      stop(sprintf("usage: paf-aws <%s> ...", paste(names(COMMANDS), collapse = "|")), call. = FALSE)
    }
    COMMANDS[[argv[[1]]]](argv[-1])
  }, error = function(e) {
    cat("ERROR: ", conditionMessage(e), "\n", sep = "", file = stderr())
    quit(status = 1L)
  })
}


if (sys.nframe() == 0L) main(commandArgs(trailingOnly = TRUE))
