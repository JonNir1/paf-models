library(testthat)
ROOT <- Sys.getenv("PAF_REPO_ROOT", unset = getwd())
source(file.path(ROOT, "R", "helpers", "logging.R"))

read_all <- function(f) paste(readLines(f), collapse = "\n")


test_that("check_valid_string: only a single non-empty, non-NA string is valid", {
  invalid <- list(NULL, NA_character_, "", c("a", "b"))
  for (x in invalid) expect_false(check_valid_string(x), label = deparse(x))
  expect_true(check_valid_string("hello"))
})


test_that("log_msg: appends timestamped lines; console_print only adds a stdout echo", {
  f <- tempfile()
  log_msg("first", f)
  expect_output(log_msg("second", f, console_print = TRUE), "second")
  lines <- readLines(f)
  expect_length(lines, 2L)
  expect_match(lines, "^\\[.+\\] :: ")
  expect_equal(sub("^\\[.*?\\] :: ", "", lines), c("first", "second"))
})

test_that("log_msg: invalid path throws error; NULL path logs to the console only", {
  expect_error(log_msg("msg", ""))
  expect_error(log_msg("msg", NA_character_))
  expect_output(log_msg("console only", NULL), "console only")
})


test_that("log_error: records the error message and context, also with empty context", {
  f   <- tempfile()
  err <- tryCatch(stop("test error msg"), error = function(e) e)
  expect_output(log_error(err, f, context = "my_context"), "my_context")
  expect_match(read_all(f), "FAILED \\[my_context\\].*test error msg")

  g <- tempfile()
  expect_output(log_error(err, g, context = ""), "FAILED \\[\\]")
})


test_that("log_config_variables: logs the header and every config variable", {
  f <- tempfile()
  log_config_variables(file.path(ROOT, "R", "config.R"), f)
  content <- read_all(f)
  expect_match(content, "SESSION CONFIGURATION")
  expect_match(content, "LATE_SACCADE_MIN_CUE")
})


# One block: the append contract (a retry or resume must not wipe earlier runs).
test_that("write_run_header appends: two runs leave two headers and keep the first run's lines", {
  f <- tempfile()
  write_run_header(f, list(model = "m", job = "j1", git_sha = NA))
  log_msg("first run progress", f)
  write_run_header(f, list(model = "m", job = "j2", git_sha = "abc"))

  txt <- readLines(f)
  expect_equal(count_run_starts(f), 2L)
  expect_equal(count_run_starts(tempfile()), 0L)
  expect_true(any(grepl("first run progress", txt)))
  expect_true("git_sha: NA" %in% txt && "job: j1" %in% txt && "job: j2" %in% txt)
  expect_match(txt[1], "^===== RUN START \\d{4}-\\d{2}-\\d{2} .* UTC =====$")
})


test_that("format_run_summary: fixed layout, all three statuses, NA-safe, descriptive groups", {
  grp <- list(mu = list(max_rhat = 1.0312, min_ess = 612, max_rhat_thr = 1.05, min_ess_thr = 500),
              sigma2 = list(max_rhat = 1.4, min_ess = 30, max_rhat_thr = Inf, min_ess_thr = 0))
  worst <- c(v_a = 1.03, B_b = 1.01, t0 = 1.02, A = 1.005, v_c = 1.0, extra = 0.99)
  s <- format_run_summary("m", "CONVERGED", 3L, "job-1", 2L, 1.5, 4L, 3200L, grp, worst, "260101_m.rds")

  expect_match(s[1], "^===== RUN SUMMARY .* UTC =====$")
  expect_equal(s[length(s)], "===== END SUMMARY =====")
  expect_true("status: CONVERGED" %in% s)
  expect_true("runs_in_log: 3" %in% s)
  expect_true("this_run: job job-1 attempt 2, wall 1.50 h, tries 4" %in% s)
  expect_true("mu: max_rhat 1.0312 (target 1.05), min_ess 612 (target 500)" %in% s)
  expect_true("sigma2: max_rhat 1.4000, min_ess 30 (descriptive)" %in% s)
  expect_true("alpha: max_rhat NA, min_ess NA (descriptive)" %in% s)
  expect_true("worst_mu_params: v_a (1.0300), t0 (1.0200), B_b (1.0100), A (1.0050), v_c (1.0000)" %in% s)

  nc  <- format_run_summary("m", "NOT_CONVERGED", 1L, "local", 1L, 0.1, 20L, 500L)
  err <- format_run_summary("m", "ERROR", 1L, "local", 1L, NA, NA, NA,
                            error_message = "boom\n  twice")
  expect_true("status: NOT_CONVERGED (max_tries)" %in% nc)
  expect_true("status: ERROR: boom twice" %in% err)
  expect_true("sample_iters_total: NA" %in% err && "worst_mu_params: NA" %in% err)
})
