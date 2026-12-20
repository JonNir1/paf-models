#' =============================================================================
#' Data Pipeline: Loading, Filtering, and EMC2 Factor Encoding
#'
#' Entry point: load_data() reads raw experiment CSVs and returns an
#' EMC2-ready filtered tibble. Use filter_data() for custom RT cutoffs on
#' an already-loaded tibble. The closure functions below are passed to
#' EMC2::design(functions = list(...)).
#' =============================================================================

source(file.path(Sys.getenv("PAF_REPO_ROOT", getwd()), "R", "utils.R"))
source_root("R/helpers/logging.R")

library(readr)
library(tools)
library(dplyr)


#' Apply RT cutoffs and optional trial-level exclusions.
#'
#' The two bounds live on different clocks (see "Time bases" in R/config.R): the
#' lower bound is the cue-locked early/late saccade boundary, applied to
#' `cue_rt`; the upper bound truncates the search-locked race time `rt`.
#'
#' @param data               A data frame / tibble with `cue_rt` and `rt`.
#' @param experiment         1, 2, "exp_1", or "exp_2". NULL keeps all. Default NULL.
#' @param min_cue_rt         Lower bound on the cue-locked latency `cue_rt` (s,
#'   inclusive). Default `LATE_SACCADE_MIN_CUE` (so `rt` is never negative).
#' @param max_rt             Upper bound on the search-locked race time `rt` (s,
#'   inclusive). Default Inf.
#' @param allow_target_repeats If FALSE, drops repeated-target trials. Default TRUE.
#' @return Filtered tibble with constant-valued columns dropped.
filter_data <- function(data,
                        experiment           = NULL,
                        min_cue_rt           = LATE_SACCADE_MIN_CUE,
                        max_rt               = Inf,
                        allow_target_repeats = TRUE) {
  required_cols <- c("cue_rt", "rt", "is_target_repeated")
  if (!is.null(experiment)) required_cols <- c(required_cols, "experiment")
  missing_cols <- setdiff(required_cols, names(data))
  if (length(missing_cols) > 0) {
    stop(sprintf("Missing required columns: %s", paste(missing_cols, collapse = ", ")))
  }
  if (max_rt + CUE_SEARCH_SOA < min_cue_rt) {
    stop(sprintf(paste0("Invalid range: max_rt (%s, search-locked) ends before min_cue_rt ",
                        "(%s, cue-locked; = %s search-locked)"),
                 max_rt, min_cue_rt, min_cue_rt - CUE_SEARCH_SOA))
  }

  data_filtered <- data %>% filter(cue_rt >= min_cue_rt, rt <= max_rt)

  if (!is.null(experiment)) {
    target_exp <- switch(
      as.character(experiment),
      "1"     = "exp_1",
      "exp_1" = "exp_1",
      "2"     = "exp_2",
      "exp_2" = "exp_2",
      stop(sprintf("Invalid experiment argument: %s. Use 1, 2, 'exp_1', or 'exp_2'.", experiment))
    )
    data_filtered <- data_filtered %>% filter(experiment == target_exp)
  }

  if (!allow_target_repeats) {
    data_filtered <- data_filtered %>% filter(is_target_repeated == FALSE)
  }

  varying_cols  <- data_filtered %>% select(where(~ n_distinct(.) > 1))
  dropped_cols  <- setdiff(names(data_filtered), names(varying_cols))
  if (length(dropped_cols) > 0L)
    log_msg(sprintf("filter_data dropped constant columns: %s",
                    paste(dropped_cols, collapse = ", ")), NULL)
  data_filtered <- varying_cols

  # Drop factor levels left empty by row filtering. Critical for EMC2: design()
  # harvests factor levels from each data column's levels() attribute (not from
  # row contents), so an empty level (e.g. a difficulty level removed by the
  # `difficulties` subset) would otherwise seed unidentifiable structural-zero
  # parameters in the design grid.
  data_filtered <- droplevels(data_filtered)

  message(sprintf(
    "Exclusion criteria kept %.0f rows (%.1f%%) from the original %.0f rows",
    nrow(data_filtered), 100 * nrow(data_filtered) / nrow(data), nrow(data)
  ))
  return(data_filtered)
}


# -------------------------
# EMC2 Factor Closures
# These functions are passed to EMC2::design(functions = list(...)) and are
# called once per row of the data to derive accumulator-level covariates.

#' Ordinal factor "T" < "D" < "E": stimulus presented at accumulator location lR.
StimulusAtLoc <- function(df) {
  clean_S <- gsub(",", "", as.character(df$S))
  loc_idx <- as.numeric(df$lR)
  res <- substr(clean_S, loc_idx, loc_idx)
  factor(res, levels = c("T", "D", "E"))
}


#' Ordinal factor "NONE" < "SMALL" < "MEDIUM" < "LARGE": cue size at location lR,
#' or "NONE" when the cue was shown elsewhere.
CueAtLoc <- function(df) {
  res <- ifelse(
    df$lR == df$cue_location,
    toupper(as.character(df$cue_size)),
    "NONE"
  )
  factor(res, levels = c("NONE", "SMALL", "MEDIUM", "LARGE"))
}


#' Boolean factor "FALSE" < "TRUE": whether the previous target was at location lR.
PrevTargetAtLoc <- function(df) {
  res <- df$lR == as.numeric(df$prev_target_location)
  factor(res, levels = c("FALSE", "TRUE"))
}


#' Boolean factor "FALSE" < "TRUE": whether the TARGET is at accumulator location lR.
#' A binary collapse of StimulusAtLoc (T vs {D,E}); suited to models on a
#' difficulty subset where distractor type is redundant with the trial-level
#' SearchDifficulty factor.
TargetAtLoc <- function(df) {
  factor(StimulusAtLoc(df) == "T", levels = c("FALSE", "TRUE"))
}


# -------------------------
# Raw-CSV Pipeline (R-native, no Python intermediate)

# DistractorTypeEnum integer -> single-letter code.
# Single letters are required: StimulusAtLoc() parses S character-by-character
# via substr(clean_S, lR, lR), matching how Python builds S via name[0].
.map_distractor <- function(x) {
  map <- c(`0` = "U", `1` = "T", `2` = "D", `3` = "E")
  unname(map[as.character(as.integer(x))])
}

# reploc column: "oldloc"/"same" -> TRUE, "newloc"/"diff" -> FALSE
.parse_reploc <- function(x) as.character(x) %in% c("oldloc", "same")

# ReplocCue column: 1/"congruent" -> TRUE, 0/"incongurent"/"incongruent" -> FALSE
# (Python source has typo "incongurent"; handle both spellings)
.parse_cue_at_prev <- function(x) as.character(x) %in% c("1", "congruent")

# Read one raw experiment CSV and return the 16-column intermediate tibble.
# Applies per-experiment column renaming, cue_size logic, and S construction.
# `cue_rt` is the raw cue-locked latency; `rt` is the search-locked race time.
# Both come from the raw millisecond value, so no float drift at the boundaries.
.read_one_experiment <- function(exp_id, data_dir) {
  path <- file.path(data_dir, sprintf("exp%d", exp_id), sprintf("Exp%d_clean.csv", exp_id))
  if (!file.exists(path)) stop(sprintf("Raw data file not found: %s", path))

  # Guess types from every row: a column empty in the first 1000 rows would
  # otherwise be guessed logical and silently turn later numbers into NA.
  raw <- read_csv(path, show_col_types = FALSE, guess_max = Inf)
  issues <- readr::problems(raw)
  if (nrow(issues) > 0) {
    shown <- utils::head(issues, 3)
    stop(sprintf(
      "%d CSV parsing problem(s) in %s; first: %s",
      nrow(issues), path,
      paste(sprintf("row %s col %s (expected %s, got '%s')",
                    shown$row, shown$col, shown$expected, shown$actual),
            collapse = "; ")))
  }

  # Normalise block column (Exp1: "Block", Exp2: "block_number")
  if ("Block" %in% names(raw))        raw <- rename(raw, block = Block)
  if ("block_number" %in% names(raw)) raw <- rename(raw, block = block_number)

  # cue_size: Exp1 always "MEDIUM"; Exp2 map 1->"SMALL", 2->"LARGE"
  if (exp_id == 1) {
    if ("cue_size" %in% names(raw)) stop("Unexpected cue_size column in Experiment 1 data.")
    raw$cue_size <- "MEDIUM"
  } else {
    if (!"cue_size" %in% names(raw)) stop("Missing cue_size column in Experiment 2 data.")
    raw$cue_size <- unname(c(`1` = "SMALL", `2` = "LARGE")[as.character(as.integer(raw$cue_size))])
  }

  # S string: one letter per location (sorted 1-4), comma-separated
  dist_cols <- sort(grep("^shapes_types_vec_", names(raw), value = TRUE))
  raw$S <- apply(raw[, dist_cols, drop = FALSE], 1, function(row)
    paste(.map_distractor(as.integer(row)), collapse = ","))

  trials <- raw %>%
    rename(
      subjects             = Subject,
      trials               = Trial,
      trial_in_block       = trial_number,
      target_location      = target_location_idx,
      cue_location         = cue_location_idx,
      saccade_onset        = fixation_offset_fix1,
      saccade_location     = fixation_location_fix2,
      prev_target_location = prev_tar_loc
    ) %>%
    filter(!is.na(saccade_onset))

  n_no_landing <- sum(is.na(trials$saccade_location))
  if (n_no_landing > 0) {
    stop(sprintf(
      "Experiment %d: %d trial(s) have a saccade onset but no landing location; R must be in 1..4.",
      exp_id, n_no_landing))
  }

  trials %>%
    mutate(
      experiment            = sprintf("exp_%d", exp_id),
      search_difficulty     = toupper(search_difficulty),
      cue_rt                = as.numeric(saccade_onset) / 1000.0,
      rt                    = (as.numeric(saccade_onset) - round(CUE_SEARCH_SOA * 1000)) / 1000.0,
      R                     = as.integer(as.numeric(saccade_location)),
      is_target_repeated    = .parse_reploc(reploc),
      is_cue_at_prev_target = .parse_cue_at_prev(ReplocCue)
    ) %>%
    select(experiment, subjects, block, trial_in_block, trials,
           cue_rt, rt, R, S, search_difficulty, target_location, cue_location, cue_size,
           is_target_repeated, is_cue_at_prev_target, prev_target_location)
}

# Canonical factor encoding of the trial table (shared with the test fixtures).
.encode_factors <- function(df) {
  df %>%
    mutate(
      search_difficulty    = factor(search_difficulty,
                                    levels = c("EASY", "MIXED", "DIFFICULT"), ordered = TRUE),
      cue_size             = factor(cue_size,
                                    levels = c("NONE", "SMALL", "MEDIUM", "LARGE"), ordered = TRUE),
      R                    = factor(R),
      cue_location         = factor(cue_location),
      target_location      = factor(target_location),
      prev_target_location = factor(prev_target_location)
    ) %>%
    mutate(across(where(is.character), factor)) %>%
    mutate(across(where(is.logical),   factor))
}

#' Read both raw experiment CSVs, apply all transformations, and return a
#' filtered EMC2-ready tibble.
#'
#' The `search_difficulty` column is derived from the stimulus string `S` (the
#' single source of truth, classified by `.classify_difficulty()` — the same
#' logic the `SearchDifficulty()` design closure uses) and validated against the
#' raw CSV `search_difficulty` field; any disagreement is a hard error.
#'
#' @param data_dir             Root data directory (must contain exp1/ and exp2/).
#' @param min_cue_rt           Lower bound on the cue-locked latency `cue_rt` in
#'   seconds (inclusive): the early/late saccade boundary. Default
#'   `LATE_SACCADE_MIN_CUE`.
#' @param max_rt               Upper bound on the search-locked race time `rt` in
#'   seconds (inclusive). Default Inf.
#' @param allow_target_repeats If FALSE, drops repeated-target trials. Default TRUE.
#' @param difficulties         Character vector of search-difficulty levels to
#'   keep (subset of EASY/MIXED/DIFFICULT, case-insensitive). NULL (default)
#'   keeps all. E.g. `c("EASY","DIFFICULT")` drops the MIXED trials.
#' @param min_rt               PROBE ONLY. Extra lower bound on the search-locked `rt`
#'   (s, inclusive), applied after the project filters. NULL (default) = none.
#' @param rt_shift             PROBE ONLY. Constant (s) added to `rt` after all
#'   filtering, so EMC2's `t0 >= 0.05` floor sits `rt_shift` lower on the true clock.
#'   Default 0. See apply_rt_probe().
#' @return Filtered tibble ready for EMC2::design(). `rt` (search-locked) is the
#'   race clock EMC2 reads; `cue_rt` (cue-locked) is kept for the early/late split.
load_data <- function(data_dir             = DATA_DIR,
                      min_cue_rt           = LATE_SACCADE_MIN_CUE,
                      max_rt               = Inf,
                      allow_target_repeats = TRUE,
                      difficulties         = NULL,
                      min_rt               = NULL,
                      rt_shift             = 0) {
  if (max_rt + CUE_SEARCH_SOA < min_cue_rt)
    stop(sprintf(paste0("Invalid range: max_rt (%s, search-locked) ends before min_cue_rt ",
                        "(%s, cue-locked; = %s search-locked)"),
                 max_rt, min_cue_rt, min_cue_rt - CUE_SEARCH_SOA))

  data <- bind_rows(
    .read_one_experiment(1L, data_dir),
    .read_one_experiment(2L, data_dir)
  ) %>%
    arrange(experiment, subjects, trials)

  message(sprintf("Loaded %d trials from raw CSVs in: %s", nrow(data), data_dir))

  # search_difficulty: derive from the S stimulus string (single source of truth)
  # and validate against the raw CSV field — they must agree.
  raw_difficulty     <- toupper(as.character(data$search_difficulty))
  derived_difficulty <- as.character(SearchDifficulty(data))
  mismatch <- which(raw_difficulty != derived_difficulty)
  if (length(mismatch) > 0) {
    ex <- mismatch[1]
    stop(sprintf(
      paste0("search_difficulty disagreement between the raw CSV field and the ",
             "S-derived classification in %d of %d trials (e.g. row %d: S='%s', ",
             "raw='%s', S-derived='%s'). The S string is the single source of ",
             "truth; investigate the raw data."),
      length(mismatch), nrow(data), ex,
      as.character(data$S)[ex], raw_difficulty[ex], derived_difficulty[ex]))
  }
  data$search_difficulty <- derived_difficulty

  data <- .encode_factors(data)

  # Optional difficulty subset (e.g. c("EASY","DIFFICULT") to exclude MIXED).
  if (!is.null(difficulties)) {
    difficulties <- toupper(as.character(difficulties))
    valid <- c("EASY", "MIXED", "DIFFICULT")
    bad   <- setdiff(difficulties, valid)
    if (length(bad) > 0)
      stop(sprintf("Invalid difficulties: %s. Choose from %s.",
                   paste(bad, collapse = ", "), paste(valid, collapse = ", ")))
    data <- data %>% filter(search_difficulty %in% difficulties)
  }

  # Filtering — delegates to existing filter_data()
  data <- filter_data(data, min_cue_rt = min_cue_rt, max_rt = max_rt, allow_target_repeats = allow_target_repeats)
  apply_rt_probe(data, min_rt = min_rt, rt_shift = rt_shift)
}


#' Probe-only RT adjustments for the t0-floor probes (R/fit/probe_*.R).
#'
#' LBA depends on `rt - t0` only, so adding `rt_shift` to every `rt` leaves the
#' likelihood unchanged but moves EMC2's `t0 >= 0.05` floor to `true t0 >= 0.05 - rt_shift`
#' (true t0 = fitted t0 - rt_shift). `rt_shift = 0.05` makes the floor `true t0 >= 0`
#' (race cannot start before search onset); larger shifts would permit a race that
#' starts before the display, so the value is capped at the EMC2 floor. `min_rt` drops
#' trials faster than the cut BEFORE the shift. The production pipeline never sets
#' either (both default to no-op), and simulation windows are NOT adjusted, so
#' probe fits are for fitting only (no recovery, PPC or BF).
#'
#' @param data     Tibble with search-locked `rt`.
#' @param min_rt   NULL, or lower bound on `rt` (s, inclusive).
#' @param rt_shift Constant in [0, 0.05] (s) added to `rt`.
#' @return `data` filtered and shifted; the shift is recorded in `attr(, "rt_shift")`.
apply_rt_probe <- function(data, min_rt = NULL, rt_shift = 0) {
  t0_floor <- 0.05   # EMC2::LBA()$bound for t0 (same constant as EMC2_LBA_MIN_T0 in fit_config.R)
  if (!is.numeric(rt_shift) || length(rt_shift) != 1L || !is.finite(rt_shift) ||
      rt_shift < 0 || rt_shift > t0_floor)
    stop(sprintf("rt_shift must be a single number in [0, %s] (EMC2's t0 floor)", t0_floor), call. = FALSE)
  if (!is.null(min_rt)) {
    if (!is.numeric(min_rt) || length(min_rt) != 1L || !is.finite(min_rt))
      stop("min_rt must be NULL or a single finite number", call. = FALSE)
    n_before <- nrow(data)
    data     <- data[data$rt >= min_rt, , drop = FALSE]
    message(sprintf("PROBE min_rt = %s dropped %d of %d rows (%.1f%%)",
                    min_rt, n_before - nrow(data), n_before, 100 * (n_before - nrow(data)) / n_before))
  }
  if (rt_shift > 0) {
    data$rt <- data$rt + rt_shift
    message(sprintf("PROBE rt_shift = %s added to rt (race clock now %s s after search onset)", rt_shift, rt_shift))
  }
  attr(data, "rt_shift") <- rt_shift
  data
}


# -------------------------
# Per-model data subset: a model script may declare a top-level
# `MODEL_DATA_ARGS <- list(difficulties = c("EASY", "DIFFICULT"))`, i.e. extra
# load_data() arguments, read WITHOUT executing the script (same contract as
# STRUCTURAL_UNIDENTIFIABLE_PATTERN: top-level assignment, self-contained RHS).
# The runners own the data location, RT cutoffs and target-repeat rule (project
# config), so declaring any of those is an error; no declaration = list().
MODEL_DATA_RESERVED_ARGS <- c("data_dir", "min_cue_rt", "max_rt", "allow_target_repeats")

#' Extra load_data() arguments a model script declares via `MODEL_DATA_ARGS`.
#'
#' @param model_script Path of the model script (parsed, never executed).
#' @return Named list (possibly empty) of load_data() arguments.
model_data_args <- function(model_script) {
  fail <- function(why) stop(sprintf("Model script %s: %s", model_script, why), call. = FALSE)

  declaration <- read_top_level(parse(model_script, keep.source = FALSE), "MODEL_DATA_ARGS", fail)
  if (is.null(declaration)) return(list())

  args <- declaration$value
  if (!is.list(args)) fail("MODEL_DATA_ARGS must be a list of load_data() arguments")
  if (length(args) == 0L) return(list())
  if (is.null(names(args)) || anyNA(names(args)) || !all(nzchar(names(args))) || anyDuplicated(names(args)))
    fail("MODEL_DATA_ARGS must have a unique, non-empty name for every entry")

  reserved <- intersect(names(args), MODEL_DATA_RESERVED_ARGS)
  if (length(reserved) > 0L)
    fail(sprintf("MODEL_DATA_ARGS may not set %s (project config owns them)", paste(reserved, collapse = ", ")))
  unknown <- setdiff(names(args), names(formals(load_data)))
  if (length(unknown) > 0L)
    fail(sprintf("MODEL_DATA_ARGS has unknown load_data() argument(s): %s", paste(unknown, collapse = ", ")))
  args
}


#' load_data() with the project RT bounds (LATE_SACCADE_MIN_CUE on the cue-locked
#' latency, RT_MAX_SEARCH on the search-locked race time) and target-repeat rule plus a model's
#' declared MODEL_DATA_ARGS. The one call every runner uses to load a model's data.
#'
#' @param model_script Path of the model script (see model_data_args()).
#' @return Filtered tibble, as load_data().
load_model_data <- function(model_script) {
  extra <- model_data_args(model_script)
  if (length(extra) > 0L)
    message(sprintf("MODEL_DATA_ARGS of %s: %s", basename(model_script), paste(deparse(extra), collapse = "")))
  do.call(load_data, c(list(min_cue_rt = LATE_SACCADE_MIN_CUE, max_rt = RT_MAX_SEARCH,
                            allow_target_repeats = ALLOW_TARGET_REPEAT),
                       extra))
}


# -------------------------
#' Classify one stimulus string S into a difficulty label (single source of
#' truth, used by BOTH load_data() and the SearchDifficulty() design closure).
#' T=target, D=distractor, E=easy-distractor; exactly 4 stimuli, 1 target.
.classify_difficulty <- function(s) {
  elements <- trimws(unlist(strsplit(s, ",")))
  counts   <- table(factor(elements, levels = c("T", "D", "E")))
  n_T <- counts["T"]; n_D <- counts["D"]; n_E <- counts["E"]
  if (n_T + n_D + n_E != 4) stop(paste("Unexpected number of stimuli in string:", s))
  if (n_T != 1)             stop(paste("Invalid number of Targets (T) in string:", s))
  if      (n_E == 3)             return("EASY")
  else if (n_D == 3)             return("DIFFICULT")
  else if (n_D == 1 && n_E == 2) return("MIXED")
  else if (n_D == 2 && n_E == 1) stop(paste("Unsupported distractor combination (2D, 1E):", s))
  else                           stop(paste("String does not match any difficulty criteria:", s))
}

#' Ordinal factor "EASY" < "MIXED" < "DIFFICULT": derived from the stimulus string S
#' (T=target, D=distractor, E=easy-distractor; 4 stimuli per display).
#' droplevels() removes any of the three levels absent from the data (e.g. MIXED
#' when a model's data subset excludes MIXED trials): EMC2 design() reads
#' the returned factor's levels() attribute, so a hardcoded-but-empty level would
#' seed unidentifiable structural-zero parameters. Order of remaining levels is
#' preserved. Classifies each distinct S once: design() calls this on grids of
#' ~200k rows holding only a handful of distinct strings.
SearchDifficulty <- function(df) {
  s        <- as.character(df$S)
  unique_s <- unique(s)
  labels   <- vapply(unique_s, .classify_difficulty, character(1), USE.NAMES = FALSE)
  droplevels(factor(labels[match(s, unique_s)], levels = c("EASY", "MIXED", "DIFFICULT")))
}
