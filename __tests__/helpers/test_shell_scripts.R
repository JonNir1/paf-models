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
