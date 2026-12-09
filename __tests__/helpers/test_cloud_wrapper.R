#' =============================================================================
#' Level-1 tests for the AWS Batch wrapper (R/cloud/): no AWS, no network, no
#' real git. The aws_* seam (R/cloud/helpers/aws_api.R) and git_call() are
#' mocked, and all state (plans, ledger, cache) goes to temp dirs.
#' =============================================================================

library(testthat)

ROOT <- Sys.getenv("PAF_REPO_ROOT", unset = getwd())
source(file.path(ROOT, "R", "utils.R"))
source_root("R/cloud/helpers/plan.R")
source_root("R/cloud/helpers/sync.R")
source_root("R/cloud/paf_aws.R")
source(file.path(ROOT, "__tests__", "fixtures", "common.R"))   # local_mocks(), call_recorder()

T0 <- as.POSIXct("2026-11-26 10:00:00", tz = "UTC")
FAKE_SHA <- strrep("a", 40)

fake_git <- function(args) {
  if (args[[1]] == "rev-parse") return(list(status = 0L, out = FAKE_SHA))
  if (args[[1]] == "branch") return(list(status = 0L, out = "  origin/main"))
  list(status = 0L, out = character(0))
}

# Redirect all wrapper state to a temp dir and mock every external call.
# Returns the recorder of S3 copies (ledger mirror).
local_cloud_env <- function(.frame = parent.frame()) {
  dir <- withr::local_tempdir(.local_envir = .frame)
  s3 <- call_recorder()
  local_mocks(
    CLOUD_PLANS_DIR = file.path(dir, "plans"), CLOUD_LEDGER = file.path(dir, "ledger.jsonl"),
    CLOUD_CACHE_DIR = file.path(dir, "cache"),
    aws_assert_role = function() invisible(TRUE), git_call = fake_git,
    aws_spot_price = function(instance_type) 0.30, aws_cost_mtd = function(start, end) 5,
    aws_s3_cp = s3$fn, .frame = .frame)
  s3
}

fit_specs <- function(n) {
  one <- c("fit", "--model-script", "R/fit/m.R")
  parse_plan_args(unlist(lapply(seq_len(n), function(i) if (i == 1L) one else c("+", one))))
}


test_that("guard: any ambient AWS credential/profile var aborts without echoing its value", {
  # Why: only the SSO profile may be used, and a token must never reach the console.
  withr::local_envvar(AWS_ACCESS_KEY_ID = NA, AWS_SECRET_ACCESS_KEY = NA, AWS_SESSION_TOKEN = NA,
                      AWS_PROFILE = NA, AWS_DEFAULT_PROFILE = NA)
  expect_silent(aws_guard_env())
  withr::local_envvar(AWS_SESSION_TOKEN = "tok-SECRET-123")
  err <- expect_error(aws_guard_env(), "AWS_SESSION_TOKEN")
  expect_false(grepl("SECRET", conditionMessage(err)))
  withr::local_envvar(AWS_SESSION_TOKEN = NA, AWS_PROFILE = "other")
  expect_error(aws_guard_env(), "AWS_PROFILE")
})


test_that("role check: whoami exposes only role+region; a non-agent role is refused", {
  # Why: a wrong identity must stop everything, and account ids/ARNs must not leak.
  arn <- function(role) list(Arn = sprintf("arn:aws:sts::000000000000:assumed-role/%s/me", role))
  local_mocks(aws_call = function(args, parse = TRUE) arn("AWSReservedSSO_PafAgent_abc123"))
  who <- aws_whoami()
  expect_equal(who$role, "AWSReservedSSO_PafAgent_abc123")
  expect_false(grepl("000000000000", paste(unlist(who), collapse = " ")))
  expect_silent(aws_assert_role())

  local_mocks(aws_call = function(args, parse = TRUE) arn("AWSReservedSSO_AdministratorAccess_x"))
  err <- expect_error(aws_assert_role(), "Wrong AWS identity")
  expect_false(grepl("Administrator|000000000000", conditionMessage(err)))
})


test_that("spec validation: bad tokens, unknown kind/env and missing model scripts are rejected", {
  # Why: PAF_ARGS reaches a shell in the container, so injection must die at plan time.
  expect_silent(validate_arg_tokens(c("--model-script", "R/fit/m.R", "--n=3", "260101_m.rds")))
  for (bad in c("a;b", "$(x)", "a b", "../x", "`x`", "a|b", "")) expect_error(validate_arg_tokens(bad), "Invalid argument")

  opts <- parse_plan_args(c("fit", "--model-script", "R/fit/m.R", "+", "smoke", "--ref", "dev", "--market", "on-demand",
                            "--env", "FIT_DIR=outputs/x"))
  expect_equal(vapply(opts$specs, `[[`, "", 1L), c("fit", "smoke"))
  expect_equal(c(opts$ref, opts$market, opts$env$FIT_DIR), c("dev", "on-demand", "outputs/x"))
  expect_error(parse_plan_args(c("fit", "--market", "free")), "spot")
  expect_error(make_jobs(list(c("rm", "-rf"))), "Unknown kind")
  expect_error(validate_jobs(make_jobs(list("fit"), list(AWS_REGION = "x")), FAKE_SHA), "not allowed")

  local_mocks(git_call = function(args) list(status = if (args[[1]] == "cat-file") 1L else 0L, out = "  origin/main"))
  expect_error(validate_model_scripts(c("--model-script", "R/fit/gone.R"), FAKE_SHA), "does not exist")
})


test_that("layout: jobs run in parallel up to the vCPU cap, then serially in waves", {
  # Why: the cap (64 spot / 16 on-demand) is what bounds concurrent spend.
  expect_equal(layout_jobs(rep(16L, 4), 64L), list(1:4))
  expect_equal(layout_jobs(rep(16L, 5), 64L), list(1:4, 5L))
  expect_equal(layout_jobs(rep(16L, 3), 16L), list(1L, 2L, 3L))
  expect_equal(layout_jobs(c(16L, 4L, 4L, 16L), 20L), list(1:2, 3:4))   # order-preserving
  expect_error(layout_jobs(16L, 8L), "above the cap")
})


test_that("cost estimate: wall = sum of wave maxima, cost = sum of hours x price, unknown falls back to timeout", {
  # Why: this arithmetic is what the user approves before money is spent.
  jobs <- data.frame(wall_hours = c(10, 6, 4), timeout_hours = c(24, 24, 12), price_hr = c(0.3, 0.3, 0.5))
  est <- estimate_cost(jobs, list(1:2, 3L), overhead_hours = 0)
  expect_equal(est$est_wall_hours, 10 + 4)
  expect_equal(est$est_cost_usd, 10 * 0.3 + 6 * 0.3 + 4 * 0.5)
  expect_equal(est$max_wall_hours, 24 + 12)
  expect_equal(est$max_cost_usd, 24 * 0.3 + 24 * 0.3 + 12 * 0.5)

  # Instance start-up/idle is billed too (the smoke job ran 12 s inside ~5 min of instance time).
  oh <- estimate_cost(jobs, list(1:2, 3L), overhead_hours = 0.1)
  expect_equal(oh$est_wall_hours, 10.1 + 4.1)
  expect_equal(oh$est_cost_usd, est$est_cost_usd + 0.1 * (0.3 + 0.3 + 0.5))
  expect_equal(oh$max_cost_usd, est$max_cost_usd + 0.1 * (0.3 + 0.3 + 0.5))

  unknown <- estimate_cost(transform(jobs, wall_hours = NA_real_), list(1:3), overhead_hours = 0)
  expect_true(is.na(unknown$est_cost_usd))
  expect_equal(unknown$max_cost_usd, est$max_cost_usd)

  expect_false(budget_check(10, 5, 99, budget = 50)$over)
  over <- budget_check(40, NA_real_, 20, budget = 50)
  expect_true(over$over)
  expect_equal(c(over$basis, over$projected_usd), c("worst case", "60"))
})


test_that("plan id is stable across re-plans; expired and tampered plans are refused", {
  # Why: launch must run exactly what was approved, and only while the quote is fresh.
  local_cloud_env()
  p1 <- plan_create(parse_plan_args("smoke"), now = T0)
  p2 <- plan_create(parse_plan_args("smoke"), now = T0 + 60)
  expect_equal(p1$id, p2$id)
  expect_false(identical(plan_id(plan_create(parse_plan_args(c("smoke", "--market", "on-demand")), now = T0)), p1$id))

  expect_equal(plan_load(p1$id, now = T0 + 600)$id, p1$id)
  expect_error(plan_load(p1$id, now = T0 + 60 + 31 * 60), "expired")

  raw <- jsonlite::fromJSON(plan_path(p1$id), simplifyVector = FALSE)
  raw$jobs[[1]]$timeout_hours <- 100
  writeLines(jsonlite::toJSON(raw, auto_unbox = TRUE, digits = NA), plan_path(p1$id))
  expect_error(plan_load(p1$id, now = T0 + 600), "modified")
  expect_error(plan_load("../../etc", now = T0), "Invalid plan id")
})


test_that("launch submits env-only overrides with the required tags, wave by wave, once", {
  # Why: the wrapper must never override the command, must tag for cost tracking, and serial waves must chain.
  local_cloud_env()
  n <- 0L
  sub <- call_recorder(function(...) { n <<- n + 1L; sprintf("job-%d", n) })
  local_mocks(aws_submit_job = sub$fn, active_vcpus = function() c(spot = 0L, ondemand = 0L))
  plan <- plan_create(fit_specs(5), now = T0)
  ids <- plan_launch(plan$id, now = T0 + 60)
  calls <- sub$calls()

  expect_equal(ids, sprintf("job-%d", 1:5))
  expect_equal(length(calls), 5L)
  expect_equal(names(calls[[1]]$env), c("PAF_GIT_SHA", "PAF_KIND", "PAF_ARGS", "PAF_RUN_ID", "BUCKET"))
  expect_equal(calls[[1]]$env$PAF_GIT_SHA, FAKE_SHA)
  expect_equal(calls[[1]]$env$PAF_ARGS, "--model-script R/fit/m.R")
  expect_equal(names(calls[[2]]$tags), c("Project", "Owner", "PlanId", "Kind"))
  expect_equal(unname(calls[[2]]$tags[c("Project", "Owner", "Kind")]), c("paf", "agent", "fit"))
  expect_equal(calls[[2]]$tags[["PlanId"]], plan$id)
  expect_equal(calls[[1]]$depends_on, character(0))
  expect_equal(calls[[5]]$depends_on, ids[1:4])
  expect_error(plan_launch(plan$id, now = T0 + 120), "already launched")
})


test_that("aws_submit_job sends only environment + resource overrides (never a command) and propagates tags", {
  # Why: the container's default command is the contract; the JSON payload is the last place to break it.
  rec <- call_recorder(function(args, parse = TRUE) list(jobId = "job-1"))
  local_mocks(aws_call = rec$fn)
  aws_submit_job("paf-smoke-x-1", "paf-spot", list(PAF_KIND = "smoke"), list(vcpu = 4L, memory_mib = 6000L),
                 c(Project = "paf", Owner = "agent"), timeout_hours = 0.5)
  args <- rec$calls()[[1]][[1]]
  overrides <- jsonlite::fromJSON(sub("^file://", "", args[which(args == "--container-overrides") + 1L]),
                                  simplifyVector = FALSE)
  expect_setequal(names(overrides), c("environment", "resourceRequirements"))
  expect_equal(overrides$environment[[1]], list(name = "PAF_KIND", value = "smoke"))
  expect_true("--propagate-tags" %in% args)
  expect_equal(args[which(args == "--tags") + 1L], "Project=paf,Owner=agent")
  expect_equal(args[which(args == "--timeout") + 1L], "attemptDurationSeconds=1800")
  expect_equal(args[which(args == "--job-definition") + 1L], BATCH_JOB_DEFINITION)
})


test_that("ledger: events mirror to a dated S3 key; only successful runs feed the wall-time median", {
  # Why: the ledger is the audit trail and the source of the unknown-wall-time estimates.
  s3 <- local_cloud_env()
  for (h in c(2, 4, 9)) ledger_append("finished", "p1", list(job_id = paste0("j", h), kind = "fit", status = "SUCCEEDED", runtime_hours = h))
  ledger_append("finished", "p1", list(job_id = "jx", kind = "fit", status = "FAILED", runtime_hours = 99))
  expect_equal(length(ledger_read()), 4L)
  expect_equal(ledger_median_hours("fit"), 4)
  expect_true(is.na(ledger_median_hours("bf")))
  expect_equal(wall_hours_for("fit"), 4)
  expect_equal(wall_hours_for("smoke"), 0.25)   # configured value wins over the ledger
  expect_match(s3$calls()[[1]][[2]], "^s3://jon-nir/paf-models/ledger/[0-9]{4}-[0-9]{2}/[0-9]{8}T[0-9]{6}Z_p1_finished_j2_[0-9]{3}\\.json$")
  # Same second, same event, different job: the mirror keys must not collide (they used to overwrite each other).
  keys <- vapply(s3$calls(), function(cl) cl[[2]], "")
  expect_equal(length(unique(keys)), length(keys))
})


H <- 3.6e6   # one hour in ms

# A terminal Batch job with one attempts[] entry per (start, stop) pair given in hours.
fake_job <- function(spans, status = "SUCCEEDED", id = "job-aaaa1111") {
  attempts <- lapply(spans, function(s) list(startedAt = s[[1]] * H, stoppedAt = s[[2]] * H,
                                             container = list(logStreamName = sprintf("paf/default/s%d", round(s[[1]])))))
  last <- spans[[length(spans)]]
  list(jobId = id, jobName = "paf-fit-x-1", status = status, attempts = attempts,
       startedAt = last[[1]] * H, stoppedAt = last[[2]] * H,
       container = list(logStreamName = attempts[[length(attempts)]]$container$logStreamName),
       tags = list(PlanId = "p1", Kind = "fit"))
}


test_that("finished: every attempt is costed (with overhead each), once per job even across status calls", {
  # Why: a spot-reclaimed attempt was costed as zero (ledger $5.40 vs real ~$6.50), and re-polling must not re-cost.
  local_cloud_env()
  local_mocks(recorded_price = function(plan_id, kind) 0.30)
  job <- fake_job(list(c(0, 2), c(3, 7)))
  record_finished(list(job))
  record_finished(list(job))
  ev <- ledger_read()
  expect_equal(length(ev), 1L)
  expect_equal(c(ev[[1]]$n_attempts, ev[[1]]$runtime_hours, ev[[1]]$overhead_hours), c(2, 6, 0.2))
  expect_equal(ev[[1]]$attempt_hours, c(2, 4))
  expect_equal(ev[[1]]$est_actual_cost_usd, (6 + 0.2) * 0.30)

  partial <- fake_job(list(c(0, 1), c(2, 3)), id = "job-cccc3333")
  partial$attempts[[1]]$startedAt <- NULL   # an attempt that never started is skipped, not a crash
  record_finished(list(partial))
  expect_equal(ledger_read()[[2]]$n_attempts, 1L)

  bare <- fake_job(list(c(0, 1)), id = "job-bbbb2222")
  bare$attempts <- list()   # no attempts[]: job-level times are used
  record_finished(list(bare))
  expect_equal(ledger_read()[[3]]$n_attempts, 1L)
  expect_equal(ledger_median_hours("fit"), median(c(6, 1, 1)))
})


test_that("logs: last attempt by default, --attempt K picks that attempt's stream, invalid K is refused", {
  # Why: a reclaimed spot attempt's CloudWatch stream was unreachable; the choice must be explicit and bounded.
  local_cloud_env()
  streams <- character(0)
  local_mocks(aws_describe_jobs = function(ids) list(fake_job(list(c(0, 2), c(3, 7)))),
              aws_log_events = function(stream, tail) { streams <<- c(streams, stream); "line" })
  out <- utils::capture.output(cmd_logs("job-aaaa1111"))
  expect_equal(streams, "paf/default/s3")
  expect_match(out[[1]], "2 attempt(s), showing attempt 2", fixed = TRUE)
  utils::capture.output(cmd_logs(c("job-aaaa1111", "--attempt", "1")))
  expect_equal(streams[[2]], "paf/default/s0")
  for (bad in c("0", "3", "x")) expect_error(cmd_logs(c("job-aaaa1111", "--attempt", bad)), "--attempt must be")

  # A running retry: attempts[] holds only the stopped attempt 1; the live stream is job-level only.
  running <- fake_job(list(c(0, 2)), status = "RUNNING")
  running$container$logStreamName <- "paf/default/live"
  local_mocks(aws_describe_jobs = function(ids) list(running))
  out <- utils::capture.output(cmd_logs("job-aaaa1111"))
  expect_equal(streams[[length(streams)]], "paf/default/live")
  expect_match(out[[1]], "2 attempt(s), showing attempt 2", fixed = TRUE)
  expect_true(any(grepl("attempt 2: log stream, running", out, fixed = TRUE)))
})


test_that("promote: latest date per model, sensitivity fits excluded unless asked, existing inputs never overwritten", {
  # Why: promoting the wrong fit silently changes every downstream resume/recovery/PPC input.
  keys <- c("260101_m1.rds", "260301_m1.rds", "260201_m1_extended.rds", "260101_m2.rds", "260401_m2_sd2.rds", "log_fit_m1.txt")
  expect_equal(select_latest_per_model(keys), c("260301_m1.rds", "260101_m2.rds"))
  expect_equal(select_latest_per_model(keys, include_sensitivity = TRUE),
               c("260301_m1.rds", "260101_m2.rds", "260401_m2_sd2.rds"))
  expect_error(select_latest_per_model(c("260301_m1.rds", "260301_m1_extended.rds")), "Ambiguous")

  ls_df <- function(k, t = "2026-12-01T10:00:00+00:00") data.frame(key = k, size = 1, last_modified = t)
  cp <- call_recorder()
  local_mocks(aws_s3_ls = function(prefix) if (prefix == "results/fit/") ls_df(paste0("results/fit/", keys)) else ls_df("inputs/fit/260301_m1.rds"),
              aws_s3_cp = cp$fn)
  res <- promote_fits()
  expect_equal(res$status, c("exists", "promoted"))   # same LastModified is not "strictly newer"
  expect_equal(length(cp$calls()), 1L)
  expect_equal(unlist(cp$calls()[[1]]), c("s3://jon-nir/paf-models/results/fit/260101_m2.rds", "s3://jon-nir/paf-models/inputs/fit/260101_m2.rds"))
})


test_that("promote: a newer same-name source is stale by default; --replace-newer replaces it unless the model has an unfinished job", {
  # Why: overwriting inputs/fit is unrecoverable for the agent, so it needs a flag, a strictly newer source and no running job.
  local_cloud_env()
  cp <- call_recorder()
  local_mocks(aws_s3_cp = function(src, dst) { cp$fn(src, dst); invisible(NULL) })
  copies <- function() Filter(function(cl) startsWith(cl[[1]], "s3://"), cp$calls())   # the rest is ledger mirroring
  ls_df <- function(k, t) data.frame(key = k, size = 1, last_modified = t)
  listing <- function(src_time) function(prefix) {
    if (prefix == "results/fit/") ls_df("results/fit/260301_m1.rds", src_time) else ls_df("inputs/fit/260301_m1.rds", "2026-12-01T10:00:00+00:00")
  }
  local_mocks(aws_s3_ls = listing("2026-12-02T09:30:00.000Z"))

  out <- utils::capture.output(cmd_promote(character(0)))
  expect_equal(length(copies()), 0L)
  expect_true(any(grepl("stale: newer source in results/fit", out, fixed = TRUE)))
  expect_true(any(grepl("--replace-newer", out, fixed = TRUE)))

  # An unfinished resume job of the same model (matched through the plan args) blocks the replacement.
  plan <- plan_create(parse_plan_args(c("resume", "--resume", "260301_m1.rds")), now = T0)
  ledger_append("launched", plan$id, list(job_ids = "job-zzzz9999", kinds = "resume"))
  out <- utils::capture.output(cmd_promote("--replace-newer"))
  expect_equal(length(copies()), 0L)
  expect_true(any(grepl("refused: unfinished job(s) job-zzzz9999 for model m1", out, fixed = TRUE)))

  ledger_append("finished", plan$id, list(job_id = "job-zzzz9999", kind = "resume", status = "SUCCEEDED", runtime_hours = 1))
  out <- utils::capture.output(cmd_promote("--replace-newer"))
  expect_equal(unlist(copies()[[1]]), c("s3://jon-nir/paf-models/results/fit/260301_m1.rds", "s3://jon-nir/paf-models/inputs/fit/260301_m1.rds"))
  expect_true(any(grepl("replaced inputs/fit/260301_m1.rds", out, fixed = TRUE)))
  ev <- Filter(function(r) identical(r$event, "promote_replaced"), ledger_read())
  expect_equal(c(ev[[1]]$file, ev[[1]]$old_modified), c("260301_m1.rds", "2026-12-01T10:00:00+00:00"))

  # An unfinished job whose plan is gone cannot be matched to a model: refuse (safe direction).
  ledger_append("launched", "deadbeef00", list(job_ids = "job-yyyy8888", kinds = "fit"))
  out <- utils::capture.output(cmd_promote("--replace-newer"))
  expect_equal(length(copies()), 1L)
  expect_true(any(grepl("cannot tell which model", out, fixed = TRUE)))

  # A running suffixed job writes <model><suffix>, and a --model-script job is resolved via its MODEL_NAME.
  local_cloud_env()
  repo <- withr::local_tempdir()
  dir.create(file.path(repo, "R", "fit"), recursive = TRUE)
  writeLines('MODEL_NAME <- "mq"', file.path(repo, "R", "fit", "mq.R"))
  withr::local_envvar(PAF_REPO_ROOT = repo)
  two <- ls_df(c("results/fit/260301_m1_sd2.rds", "results/fit/260301_mq.rds"), "2026-12-02T09:30:00+00:00")
  local_mocks(aws_s3_ls = function(prefix) if (prefix == "results/fit/") two else
    ls_df(sub("results", "inputs", two$key), "2026-12-01T10:00:00+00:00"))
  p1 <- plan_create(parse_plan_args(c("resume", "--resume", "260301_m1.rds", "--suffix", "_sd2")), now = T0)
  ledger_append("launched", p1$id, list(job_ids = "job-sfx00001", kinds = "resume"))
  p2 <- plan_create(parse_plan_args(c("fit", "--model-script", "R/fit/mq.R")), now = T0)
  ledger_append("launched", p2$id, list(job_ids = "job-scr00002", kinds = "fit"))
  busy <- unfinished_fit_models()
  expect_setequal(busy$models, c("m1_sd2", "mq"))
  res <- promote_fits(include_sensitivity = TRUE, replace_newer = TRUE, busy = busy)
  expect_equal(res$status, c("blocked", "blocked"))
  expect_equal(length(Filter(function(cl) startsWith(cl[[1]], "s3://"), cp$calls())), 1L)   # no new copy

  # Equal or older or unparsable source: kept even with the flag.
  for (t in c("2026-12-01T10:00:00+00:00", "2026-11-30T09:30:00+00:00", "garbage")) {
    local_mocks(aws_s3_ls = listing(t))
    expect_equal(promote_fits(replace_newer = TRUE)$status, "exists")
  }
})


test_that("S3 keys: a listing strips the bucket-root prefix exactly once, so sync downloads the real object", {
  # Why: the prefix was stripped as 'paf-models//', so every key kept it and sync/promote addressed
  # s3://jon-nir/paf-models/paf-models/... (404 for sync, and promote silently found nothing).
  expect_equal(s3_split()$prefix, "paf-models")
  expect_equal(s3_split("results/smoke/")$prefix, "paf-models/results/smoke/")
  seen <- NULL
  local_mocks(aws_call = function(args, parse = TRUE) {
    seen <<- args
    list(Contents = list(list(Key = "paf-models/results/smoke/r.txt", Size = 9, LastModified = "t")))
  })
  ls <- aws_s3_ls("results/smoke/")
  expect_equal(seen[match("--prefix", seen) + 1L], "paf-models/results/smoke/")
  expect_equal(ls$key, "results/smoke/r.txt")

  root <- withr::local_tempdir()
  cp <- call_recorder()
  local_mocks(aws_s3_cp = cp$fn)
  res <- sync_results("smoke", root = root)
  expect_equal(res$status, "downloaded")
  expect_equal(unlist(cp$calls()[[1]])[[1]], "s3://jon-nir/paf-models/results/smoke/r.txt")
  expect_match(unlist(cp$calls()[[1]])[[2]], "outputs/smoke/r\\.txt$")
})


test_that("ls/get keys: only paf-models/ is reachable, in any spelling; unsafe keys are refused before any AWS call", {
  # Why: the prefix restriction is the wrapper's own safety contract for ls/get (IAM is the second line, not the first).
  for (x in c("results/fit/", "paf-models/results/fit/", "s3://jon-nir/paf-models/results/fit/")) {
    expect_equal(s3_project_key(x), "results/fit/")
  }
  for (x in c("paf-models", "paf-models/", "s3://jon-nir/paf-models", "s3://jon-nir/paf-models/")) expect_equal(s3_project_key(x), "")
  expect_equal(s3_project_key("results/fit/2612"), "results/fit/2612")
  for (x in c("s3://jon-nir/other/x", "s3://jon-nir/paf-models-old/x", "s3://evil/paf-models/x")) {
    expect_error(s3_project_key(x), "only s3://jon-nir/paf-models/")
  }
  for (x in c("results/../../other", "./x", "results//x", "results//", "a\\b", "C:/x", "a b", "")) expect_error(s3_project_key(x))
  called <- FALSE
  local_mocks(aws_assert_role = function() called <<- TRUE)
  expect_error(cmd_ls("s3://jon-nir/other/"), "only")
  expect_error(cmd_get("../x"), "unsafe")
  expect_error(cmd_ls(c("a/", "b/")), "usage")
  expect_false(called)
})


test_that("ls: the root lists 'paf-models/' (never bare), one level uses a delimiter, folders print as DIR", {
  # Why: a bare 'paf-models' prefix also matches sibling prefixes (paf-models-old/), and folders have no size/time.
  seen <- list()
  local_mocks(aws_assert_role = function() invisible(TRUE),
              aws_call = function(args, parse = TRUE) {
                seen[[length(seen) + 1L]] <<- args
                list(Contents = list(list(Key = "paf-models/README.txt", Size = 12, LastModified = "2026-12-01T10:00:00+00:00")),
                     CommonPrefixes = list(list(Prefix = "paf-models/results/")))
              })
  out <- capture.output(cmd_ls(character(0)))
  expect_equal(seen[[1]][match("--prefix", seen[[1]]) + 1L], "paf-models/")
  expect_equal(seen[[1]][match("--delimiter", seen[[1]]) + 1L], "/")
  expect_match(out[[1]], "s3://jon-nir/paf-models/: 1 object\\(s\\), 1 folder\\(s\\), 12 bytes$")
  expect_match(out[[2]], "2026-12-01T10:00:00\\+00:00 +12  README\\.txt$")
  expect_match(out[[3]], "DIR  results/$")
  capture.output(cmd_ls(c("--recursive", "s3://jon-nir/paf-models/results/fit/")))
  expect_false("--delimiter" %in% seen[[2]])
  expect_equal(seen[[2]][match("--prefix", seen[[2]]) + 1L], "paf-models/results/fit/")
})


test_that("get: a sync kind's key lands in its folder, others under outputs/s3/; never overwrites; a missing object copies nothing", {
  # Why: get writes into the main checkout, where an overwritten fit or eval output is unrecoverable.
  root <- withr::local_tempdir()
  cp <- call_recorder()
  ls_df <- function(k) data.frame(key = k, size = 7, last_modified = "t")
  local_mocks(aws_s3_cp = cp$fn,
              aws_s3_ls = function(prefix, recursive = TRUE) ls_df(c(prefix, paste0(prefix, ".bak"))))
  res <- get_object("s3://jon-nir/paf-models/results/fit/261201_m1.rds", root = root)
  expect_equal(res$status, "downloaded")
  expect_equal(res$path, file.path("outputs/models/fit", "261201_m1.rds"))
  expect_equal(unlist(cp$calls()[[1]])[[1]], "s3://jon-nir/paf-models/results/fit/261201_m1.rds")
  expect_equal(get_object("inputs/fit/261201_m1.rds", root = root)$path, file.path("outputs", "s3", "inputs/fit/261201_m1.rds"))

  dir.create(file.path(root, "outputs/models/fit"), recursive = TRUE, showWarnings = FALSE)
  writeLines("keep", file.path(root, "outputs/models/fit/261201_m2.rds"))
  expect_equal(get_object("results/fit/261201_m2.rds", root = root)$status, "exists")
  expect_equal(readLines(file.path(root, "outputs/models/fit/261201_m2.rds")), "keep")
  expect_error(get_object("results/fit/", root = root), "not a folder")
  local_mocks(aws_s3_ls = function(prefix, recursive = TRUE) ls_df("results/fit/261201_m3.rds.bak"))
  expect_error(get_object("results/fit/261201_m3.rds", root = root), "No object")
  expect_equal(length(cp$calls()), 2L)
})


test_that("CLI output: UTF-8 is forced for each call and restored after; non-Latin log text survives", {
  # Why: on Windows the CLI printed in cp1252 and crashed on testthat's spinner glyphs in job logs.
  withr::local_envvar(PYTHONUTF8 = NA, PYTHONIOENCODING = "cp1252")
  during <- NULL
  local_mocks(system2 = function(command, args, stdout, stderr) {
    during <<- Sys.getenv(c("PYTHONUTF8", "PYTHONIOENCODING"))
    '{"events": [{"message": "⠏ | 3 | io"}]}'
  })
  res <- aws_call(c("logs", "get-log-events"))
  expect_equal(unname(during), c("1", "utf-8"))
  expect_equal(res$events[[1]]$message, "⠏ | 3 | io")
  expect_equal(Sys.getenv("PYTHONUTF8", unset = NA), NA_character_)
  expect_equal(Sys.getenv("PYTHONIOENCODING"), "cp1252")
})


test_that("display: short runtimes in minutes, no negative zero cost, plan points to the shim", {
  # Why: a 12 s job printed as '0.00 h', a tiny credit as '$-0.00', and the launch hint bypassed the hook's shim.
  expect_equal(fmt_hours(0.0033), "0.2 min")
  expect_equal(fmt_hours(2.5), "2.50 h")
  expect_equal(fmt_hours(NA_real_), "unknown")
  expect_equal(fmt_usd(-0.0001), "$0.00")
  expect_equal(fmt_usd(1.234), "$1.23")

  local_cloud_env()
  block <- format_plan(plan_create(parse_plan_args("smoke"), now = T0))
  expect_true(any(grepl("^Launch: +scripts/paf-aws\\.ps1 launch [0-9a-f]{10}$", block)))
  expect_false(any(grepl("Rscript", block)))
})
