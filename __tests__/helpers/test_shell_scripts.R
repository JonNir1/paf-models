#' =============================================================================
#' Level-1 guards on the committed shell scripts (no EMC2, no research data):
#'   - git index mode 100755 for every tracked *.sh, incl. every script that
#'     batch_entrypoint.sh executes directly
#'   - no CRLF line endings in committed *.sh blobs
#' =============================================================================

library(testthat)

ROOT <- Sys.getenv("PAF_REPO_ROOT", unset = getwd())

git_out <- function(args, root = ROOT) {
  out <- tryCatch(
    suppressWarnings(system2("git", c(if (!is.null(root)) c("-C", shQuote(root)), args), stdout = TRUE, stderr = FALSE)),
    error = function(e) NULL
  )
  if (!is.null(attr(out, "status"))) return(NULL)
  out
}

tracked_sh_modes <- function() {
  lines <- git_out(c("ls-files", "-s", "--", shQuote("*.sh")))
  if (is.null(lines) || length(lines) == 0) skip("git unavailable or not a git checkout")
  parts <- strsplit(lines, "[ \t]+")
  stats::setNames(
    vapply(parts, `[`, character(1), 1),
    vapply(parts, function(p) paste(p[-(1:3)], collapse = " "), character(1))
  )
}

test_that("every tracked *.sh, including each batch_entrypoint.sh dispatch target, is mode 100755", {
  modes <- tracked_sh_modes()
  expect_identical(names(modes)[modes != "100755"], character(0))

  entry <- readLines(file.path(ROOT, "scripts", "batch_entrypoint.sh"), warn = FALSE)
  hits <- regmatches(entry, gregexpr('"\\$REPO_DIR/scripts/[A-Za-z0-9_.-]+\\.sh"', entry))
  targets <- unique(sub('^"\\$REPO_DIR/(.*)"$', "\\1", unlist(hits)))
  expect_gt(length(targets), 0)
  expect_true(all(targets %in% names(modes)[modes == "100755"]),
              info = paste("not executable or untracked:",
                           paste(setdiff(targets, names(modes)[modes == "100755"]), collapse = ", ")))
})

# `git ls-files --eol` lines look like "i/lf    w/crlf  attr/    <TAB>path"; i/ is the index side.
crlf_paths <- function(root) {
  lines <- git_out(c("-C", shQuote(root), "ls-files", "--eol", "--", shQuote("*.sh")), root = NULL)
  if (is.null(lines) || length(lines) == 0) skip("git unavailable or not a git checkout")
  index_eol <- sub("^i/(\\S+).*$", "\\1", lines)
  sub("^[^\t]*\t", "", lines)[index_eol %in% c("crlf", "mixed")]
}

test_that("no tracked *.sh has CRLF (or mixed) line endings in the index", {
  expect_identical(crlf_paths(ROOT), character(0))
})

# --- batch_entrypoint.sh dispatch, run for real with stubbed run_fit.sh / cloud CLI --------------

# Git Bash on Windows (never the WSL launcher in System32/WindowsApps); "" if none.
find_bash <- function() {
  cands <- c(Sys.which("bash"), "C:/Program Files/Git/bin/bash.exe", "C:/Program Files/Git/usr/bin/bash.exe")
  cands <- cands[nzchar(cands) & file.exists(cands)]
  cands <- cands[!grepl("system32|windowsapps", tolower(gsub("\\\\", "/", cands)))]
  if (length(cands) == 0) "" else normalizePath(cands[[1]], winslash = "/")
}

# Runs the entrypoint in a fresh stub repo; returns the argv run_fit.sh received.
run_entrypoint <- function(bash, kind, paf_args, attempt = 1, s3_ls = NULL, model_script = NULL) {
  base <- withr::local_tempdir()
  base <- normalizePath(base, winslash = "/")
  repo <- file.path(base, "repo"); bin <- file.path(base, "bin"); tmp <- file.path(base, "tmp")
  for (d in c(file.path(repo, "scripts"), file.path(repo, "R", "fit"), bin, tmp)) dir.create(d, recursive = TRUE)
  out <- file.path(base, "argv.txt")
  cli <- paste0("a", "ws")   # stub of the cloud CLI the entrypoint calls

  writeLines(c("#!/usr/bin/env bash", "printf '%s\n' \"$@\" > \"$STUB_OUT\""), file.path(repo, "scripts", "run_fit.sh"))
  writeLines(c("#!/usr/bin/env bash",
               "if [ \"$1 $2\" = \"s3 ls\" ] && [ -n \"${STUB_LS:-}\" ]; then cat \"$STUB_LS\"; fi",
               "exit 0"), file.path(bin, cli))
  Sys.chmod(c(file.path(repo, "scripts", "run_fit.sh"), file.path(bin, cli)), "755")
  if (!is.null(model_script)) writeLines(model_script, file.path(repo, "R", "fit", "m.R"))
  ls_file <- ""
  if (!is.null(s3_ls)) { ls_file <- file.path(base, "ls.txt"); writeLines(s3_ls, ls_file) }

  env <- c(
    REPO_DIR = repo, TMPDIR = tmp, STUB_OUT = out, STUB_LS = ls_file,
    PATH = paste(bin, Sys.getenv("PATH"), sep = .Platform$path.sep),
    PAF_KIND = kind, PAF_ARGS = paf_args
  )
  env[[paste0("A", "WS_BATCH_JOB_ID")]] <- "test"
  env[[paste0("A", "WS_BATCH_JOB_ATTEMPT")]] <- as.character(attempt)
  withr::local_envvar(env)
  res <- suppressWarnings(system2(bash, shQuote(file.path(ROOT, "scripts", "batch_entrypoint.sh")),
                                  stdout = TRUE, stderr = TRUE))
  list(argv = if (file.exists(out)) readLines(out, warn = FALSE) else NULL, log = res)
}

# One block covers fit and resume, flag and bare forms: all four must reach run_fit.sh as one flag.
test_that("batch_entrypoint passes run_fit.sh one flag for fit/resume, in flag or bare form", {
  bash <- find_bash()
  if (!nzchar(bash)) skip("no usable (non-WSL) bash")
  cases <- list(
    list("fit",    "--model-script R/fit/m.R", c("--model-script", "R/fit/m.R")),
    list("fit",    "R/fit/m.R",                c("--model-script", "R/fit/m.R")),
    list("resume", "--resume 260101_m.rds",    c("--resume", "260101_m.rds")),
    list("resume", "260101_m.rds",             c("--resume", "260101_m.rds"))
  )
  for (cs in cases) {
    r <- run_entrypoint(bash, cs[[1]], cs[[2]])
    expect_identical(r$argv, cs[[3]], info = paste(cs[[1]], cs[[2]], paste(r$log, collapse = "\n"), sep = " | "))
  }
})

# The attempt > 1 path derives the checkpoint stem from ARGS[1]; the flag form used to break that.
test_that("batch_entrypoint spot retry (attempt 2) resumes the newest checkpoint of the model, flag form", {
  bash <- find_bash()
  if (!nzchar(bash)) skip("no usable (non-WSL) bash")
  r <- run_entrypoint(bash, "fit", "--model-script R/fit/m.R", attempt = 2,
                      s3_ls = "2026-01-01 00:00:00 123 260102_m.rds",
                      model_script = 'MODEL_NAME <- "m"')
  expect_identical(r$argv, c("--resume", "260102_m.rds"), info = paste(r$log, collapse = "\n"))
})
