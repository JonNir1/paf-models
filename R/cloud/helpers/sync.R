#' =============================================================================
#' Moving results between S3 and the local MAIN checkout.
#'
#'   sync_results(kind)  : S3 results/<kind>/ -> outputs/... of the main checkout
#'   promote_fits()      : latest-dated results/fit/YYMMDD_<model>.rds per model
#'                         -> inputs/fit/ (the resume/recovery/ppc/bf inputs)
#'   s3_project_key()    : validate a user-given key/prefix; only paf-models/ is reachable
#'   get_object(key)     : one S3 object -> outputs/... of the main checkout
#'
#' sync and get never overwrite an existing file. promote never overwrites by default; with
#' `replace_newer` it replaces an inputs/fit/ copy only when the results/fit/ object is
#' strictly newer (a spot retry checkpoints to inputs/fit/<same name>) and the model has no
#' unfinished fit/resume job. The agent role cannot delete or restore objects, so this is explicit.
#'
#' Source chain: sync.R -> aws_api.R
#' =============================================================================

source(file.path(Sys.getenv("PAF_REPO_ROOT", getwd()), "R", "utils.R"))
source_root("R/cloud/helpers/aws_api.R")

# kind -> S3 prefix and local destination (relative to the main checkout).
SYNC_TARGETS <- list(
  fit      = list(prefix = "results/fit/",      dir = "outputs/models/fit"),
  resume   = list(prefix = "results/fit/",      dir = "outputs/models/fit"),
  recovery = list(prefix = "results/recovery/", dir = "outputs/models/fit_recovery"),
  bf       = list(prefix = "results/bf/",       dir = "outputs/models/fit_bf"),
  ppc      = list(prefix = "results/ppc/",      dir = "outputs/models/fit_ppc"),
  smoke    = list(prefix = "results/smoke/",    dir = "outputs/smoke"),
  logs     = list(prefix = "results/logs/",     dir = "outputs/logs")
)

SENSITIVITY_PATTERN <- "_sd(?![A-Za-z])"


#' Path of the main checkout (first entry of `git worktree list`).
main_checkout_root <- function() {
  out <- suppressWarnings(system2("git", c("-C", shQuote(Sys.getenv("PAF_REPO_ROOT", getwd())), "worktree", "list", "--porcelain"),
                                  stdout = TRUE, stderr = FALSE))
  first <- grep("^worktree ", out, value = TRUE)[1]
  if (is.na(first)) stop("Could not resolve the main checkout from `git worktree list`", call. = FALSE)
  sub("^worktree ", "", first)
}


#' Download everything under a kind's S3 prefix into the main checkout, skipping existing files.
#' @return data.frame(file, status) with status "downloaded" or "exists".
sync_results <- function(kind, root = main_checkout_root()) {
  target <- SYNC_TARGETS[[kind]]
  if (is.null(target)) stop(sprintf("Unknown sync kind '%s' (allowed: %s)", kind, paste(names(SYNC_TARGETS), collapse = ", ")), call. = FALSE)
  listing <- aws_s3_ls(target$prefix)
  rel <- sub(paste0("^", target$prefix), "", listing$key)
  keep <- nzchar(rel) & !endsWith(rel, "/")
  listing <- listing[keep, , drop = FALSE]
  rel <- rel[keep]
  status <- character(length(rel))
  for (i in seq_along(rel)) {
    parts <- strsplit(rel[[i]], "/", fixed = TRUE)[[1]]
    if (!all(grepl(CLOUD_ARG_TOKEN_REGEX, parts)) || any(parts == "..")) {
      stop(sprintf("Refusing unsafe S3 object name: '%s'", rel[[i]]), call. = FALSE)
    }
    local <- file.path(root, target$dir, rel[[i]])
    if (file.exists(local)) {
      status[[i]] <- "exists"
      next
    }
    dir.create(dirname(local), recursive = TRUE, showWarnings = FALSE)
    aws_s3_cp(s3_uri(listing$key[[i]]), normalizePath(local, winslash = "/", mustWork = FALSE))
    status[[i]] <- "downloaded"
  }
  data.frame(file = rel, status = status, stringsAsFactors = FALSE)
}


#' Project-relative key of a user-given S3 key or prefix; errors on anything outside paf-models/.
#'
#' Accepts `results/fit/`, `paf-models/results/fit/` or `s3://jon-nir/paf-models/results/fit/`
#' (all give `results/fit/`); `""`, `paf-models` and the bare project URI give the root `""`.
#' Every path segment must match CLOUD_ARG_TOKEN_REGEX and none may be `.` or `..`.
s3_project_key <- function(x) {
  if (!check_valid_string(x)) stop("S3 key must be a non-empty string", call. = FALSE)
  project <- s3_split()$prefix
  key <- x
  if (startsWith(key, "s3://")) {
    rest <- substring(key, 6L)
    if (rest != CLOUD_BUCKET_ROOT && !startsWith(rest, paste0(CLOUD_BUCKET_ROOT, "/"))) {
      stop(sprintf("Refusing '%s': only s3://%s/ is reachable", x, CLOUD_BUCKET_ROOT), call. = FALSE)
    }
    key <- substring(rest, nchar(CLOUD_BUCKET_ROOT) + 1L)
  } else if (key == project || startsWith(key, paste0(project, "/"))) {
    key <- substring(key, nchar(project) + 1L)
  }
  key <- sub("^/", "", key)
  if (!nzchar(key)) return("")
  parts <- strsplit(sub("/$", "", key), "/", fixed = TRUE)[[1]]
  if (grepl("//", key, fixed = TRUE) || !all(grepl(CLOUD_ARG_TOKEN_REGEX, parts)) || any(parts %in% c("", ".", ".."))) {
    stop(sprintf("Refusing unsafe S3 key '%s' (allowed: %s per segment, no empty, '.' or '..' segments)",
                 x, CLOUD_ARG_TOKEN_REGEX), call. = FALSE)
  }
  key
}


#' Main-checkout-relative path for a project key: a sync kind's folder when the key is under its
#' prefix (so a later `sync` sees it as present), otherwise outputs/s3/<key>.
local_path_for_key <- function(key) {
  for (target in SYNC_TARGETS) {
    if (startsWith(key, target$prefix)) return(file.path(target$dir, substring(key, nchar(target$prefix) + 1L)))
  }
  file.path("outputs", "s3", key)
}


#' Download one S3 object into the main checkout; never overwrites.
#' @param key Project key or URI (see `s3_project_key()`); must name an object, not a folder.
#' @return list(key, path, size, status) with status "downloaded" or "exists".
get_object <- function(key, root = main_checkout_root()) {
  key <- s3_project_key(key)
  if (!nzchar(key) || endsWith(key, "/")) stop("get needs one object key, not a folder (see: ls)", call. = FALSE)
  rel <- local_path_for_key(key)
  local <- file.path(root, rel)
  if (file.exists(local)) return(list(key = key, path = rel, size = NA_real_, status = "exists"))
  hit <- aws_s3_ls(key)
  hit <- hit[hit$key == key, , drop = FALSE]
  if (nrow(hit) == 0L) {
    stop(sprintf("No object at %s (list its folder with: ls %s)", s3_uri(key), sub("[^/]*$", "", key)), call. = FALSE)
  }
  dir.create(dirname(local), recursive = TRUE, showWarnings = FALSE)
  aws_s3_cp(s3_uri(key), normalizePath(local, winslash = "/", mustWork = FALSE))
  list(key = key, path = rel, size = hit$size[[1]], status = "downloaded")
}


#' Latest-dated fit file per model from `YYMMDD_<model>[_extended].rds` names.
#'
#' Sensitivity fits (`_sd` in the model name) are dropped unless requested.
#' @param keys Character vector of file names.
#' @return The selected names, ordered by model. Stops on a same-date tie.
select_latest_per_model <- function(keys, include_sensitivity = FALSE) {
  keys <- keys[grepl("^[0-9]{6}_.+\\.rds$", keys)]
  model <- sub("(_extended)+$", "", sub("^[0-9]{6}_", "", sub("\\.rds$", "", keys)))
  if (!include_sensitivity) {
    keep <- !grepl(SENSITIVITY_PATTERN, model, perl = TRUE)
    keys <- keys[keep]
    model <- model[keep]
  }
  date <- substr(keys, 1L, 6L)
  chosen <- character(0)
  for (m in sort(unique(model))) {
    in_m <- model == m
    newest <- max(date[in_m])
    hit <- keys[in_m & date == newest]
    if (length(hit) > 1L) {
      stop(sprintf("Ambiguous latest fit for '%s': %s. Remove or rename one.", m, paste(hit, collapse = ", ")), call. = FALSE)
    }
    chosen <- c(chosen, hit)
  }
  chosen
}


#' S3 `LastModified` text (e.g. "2026-12-03T10:00:00+00:00" or "...Z") as POSIXct; NA if unparsable.
parse_s3_time <- function(x) {
  x <- sub("Z$", "+0000", sub("([+-][0-9]{2}):([0-9]{2})$", "\\1\\2", sub("\\.[0-9]+", "", x)))
  as.POSIXct(x, format = "%Y-%m-%dT%H:%M:%S%z", tz = "UTC")
}


#' Model name of a fit file name `YYMMDD_<model>[_extended].rds`.
fit_file_model <- function(file) sub("(_extended)+$", "", sub("^[0-9]{6}_", "", sub("\\.rds$", "", file)))


#' Copy the latest fit per model from results/fit/ to inputs/fit/ inside the bucket.
#'
#' A same-name inputs/fit/ copy is never touched unless `replace_newer` is TRUE, the results/fit/
#' object has a strictly newer S3 LastModified (an equal, older or unparsable time keeps it),
#' and the model is not busy.
#' @param replace_newer Allow replacing a stale same-name copy.
#' @param busy list(models = character, jobs = character, unknown = character) of unfinished
#'   fit/resume jobs (see `unfinished_fit_models()`); `unknown` jobs block every replacement.
#' @param on_replace Optional function(file, old_modified, new_modified) called right after each replacing copy.
#' @return data.frame(file, status, src_modified, dst_modified, note). status: "promoted" (new),
#'   "replaced", "exists" (kept, source not newer), "stale" (newer source, flag not given) or
#'   "blocked" (newer source, flag given, but an unfinished job may still write the model).
promote_fits <- function(include_sensitivity = FALSE, replace_newer = FALSE,
                         busy = list(models = character(0), jobs = character(0), unknown = character(0)),
                         on_replace = NULL) {
  results <- aws_s3_ls("results/fit/")
  flat <- sub("^results/fit/", "", results$key)
  keep <- nzchar(flat) & !grepl("/", flat, fixed = TRUE)
  flat <- flat[keep]
  src_time <- stats::setNames(results$last_modified[keep], flat)
  chosen <- select_latest_per_model(flat, include_sensitivity)
  inputs <- aws_s3_ls("inputs/fit/")
  dst_time <- stats::setNames(inputs$last_modified, sub("^inputs/fit/", "", inputs$key))
  n <- length(chosen)
  status <- note <- character(n)
  src_mod <- dst_mod <- rep(NA_character_, n)
  for (i in seq_len(n)) {
    name <- chosen[[i]]
    exists <- name %in% names(dst_time)
    if (exists) {
      if (!isTRUE(parse_s3_time(src_time[[name]]) > parse_s3_time(dst_time[[name]]))) {
        status[[i]] <- "exists"
        next
      }
      src_mod[[i]] <- src_time[[name]]
      dst_mod[[i]] <- dst_time[[name]]
      if (!replace_newer) {
        status[[i]] <- "stale"
        next
      }
      model <- fit_file_model(name)
      hit <- startsWith(model, busy$models)   # prefix match: over-blocking (e.g. an unseen suffix) is the safe direction
      if (length(busy$unknown) > 0L || any(hit)) {
        status[[i]] <- "blocked"
        note[[i]] <- if (any(hit)) {
          sprintf("unfinished job(s) %s for model %s", paste(busy$jobs[hit], collapse = ", "), model)
        } else {
          sprintf("cannot tell which model unfinished job(s) %s write (plan or script unreadable); run status, then retry",
                  paste(busy$unknown, collapse = ", "))
        }
        next
      }
    }
    aws_s3_cp(s3_uri(paste0("results/fit/", name)), s3_uri(paste0("inputs/fit/", name)))
    status[[i]] <- if (exists) "replaced" else "promoted"
    if (exists && is.function(on_replace)) on_replace(name, dst_mod[[i]], src_mod[[i]])
  }
  data.frame(file = chosen, status = status, src_modified = src_mod, dst_modified = dst_mod, note = note,
             stringsAsFactors = FALSE)
}
