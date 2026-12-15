# Specific packages instead of tidyverse (ARC does not have it installed).
suppressPackageStartupMessages({
  library(readr)
  library(dplyr)
  library(tibble)
  library(readxl)
  library(lubridate)
})

# Physical limits of the VIC parameters derived via regularization
# (superparameters INFILT_BASE/DXFRAC/EXP and DEPTH_3_BASE/DXFRAC/EXP -- see
# regularize_infilt_pc1() and regularize_depth3_bedrock() in
# 01_Update_VIC_Parameters.R). They are NOT a row in param_bounds.csv because
# read_param_bounds() explicitly forbids "INFILT"/"DEPTH_3" together with
# their own regularized triplet (to avoid ambiguity about which
# representation is being calibrated) -- this is the final physical range
# that the regularization formula must never exceed. DXFRAC lives in [0,1]
# independently of BASE (dx_real = DXFRAC*(upper-BASE) is derived in
# 01_Update_VIC_Parameters.R), so BASE+dx_real can never exceed this limit
# by construction -- unlike an old scheme of absolute delta (removed
# 2026-09-10) that could exceed it and needed a special case in
# repair_parameter_vector() so as not to waste evaluations. Single source of
# truth: if this changes, it changes for 01_Update_VIC_Parameters.R too.
PHYSICAL_PARAM_LIMITS <- list(
  INFILT  = c(lower = 0.001, upper = 0.4),
  DEPTH_3 = c(lower = 0.1,   upper = 4.0)
)

get_basin_dir <- function(root_dir,
                          opt_algorithm,
                          exp_folder,
                          hydro_model,
                          basin_id) {
  # hydro_model is no longer part of the path (only VIC for now); it is kept
  # as an argument so that the call sites need not change when other models
  # come back.
  file.path(
    root_dir,
    "08_Calibration",
    opt_algorithm,
    exp_folder,
    basin_id
  )
}

# ------------------------------------------------------------
# Reading of the periods per basin (Basin_dates_to_run_v1.xlsx). Moved from
# get_runtime_mR_config.R (which only read ti_calib/tf_calib) so that other
# scripts can ask for any period (ti_eval/tf_eval, etc.) of the same Excel
# file without duplicating the date parsing -- the same single-source logic
# as PHYSICAL_PARAM_LIMITS/read_param_bounds().
# ------------------------------------------------------------

normalize_bna <- function(x) {
  x <- trimws(as.character(x))
  x <- gsub("\\.0$", "", x)
  x
}

parse_period_date <- function(x, role = c("start", "end"), hydro_if_year_only = TRUE) {

  role <- match.arg(role)
  x <- x[1]

  if (is.na(x)) {
    stop("NA date for role = ", role)
  }

  if (inherits(x, "Date")) {
    return(as.Date(x))
  }

  if (inherits(x, "POSIXct") || inherits(x, "POSIXt")) {
    return(as.Date(x))
  }

  if (is.numeric(x)) {

    # Case 1: Excel serial date
    if (x > 30000) {
      return(as.Date(x, origin = "1899-12-30"))
    }

    # Case 2: year only, for example 1981
    if (x >= 1900 && x <= 2100 && abs(x - round(x)) < 1e-6) {

      yr <- as.integer(round(x))

      if (hydro_if_year_only) {
        if (role == "start") {
          return(as.Date(sprintf("%04d-04-01", yr)))
        } else {
          return(as.Date(sprintf("%04d-03-31", yr)))
        }
      } else {
        if (role == "start") {
          return(as.Date(sprintf("%04d-01-01", yr)))
        } else {
          return(as.Date(sprintf("%04d-12-31", yr)))
        }
      }
    }
  }

  x_chr <- trimws(as.character(x))

  # Case: text with the year only, for example "1981"
  if (grepl("^\\d{4}$", x_chr)) {

    yr <- as.integer(x_chr)

    if (hydro_if_year_only) {
      if (role == "start") {
        return(as.Date(sprintf("%04d-04-01", yr)))
      } else {
        return(as.Date(sprintf("%04d-03-31", yr)))
      }
    } else {
      if (role == "start") {
        return(as.Date(sprintf("%04d-01-01", yr)))
      } else {
        return(as.Date(sprintf("%04d-12-31", yr)))
      }
    }
  }

  parsed_date <- suppressWarnings(
    parse_date_time(
      x_chr,
      orders = c(
        "ymd", "dmy", "mdy",
        "ymd HMS", "dmy HMS", "mdy HMS",
        "ymd HM", "dmy HM", "mdy HM"
      )
    )
  )

  if (is.na(parsed_date)) {
    stop("Could not parse the date: ", x_chr)
  }

  as.Date(parsed_date)
}

get_basin_row <- function(periods_file, basin_id) {

  if (!file.exists(periods_file)) {
    stop("The Excel file of periods does not exist: ", periods_file)
  }

  # A .csv with the same columns is also accepted (2026-12-14: the periods of example_calibration/)
  df_periods <- if (grepl("\\.csv$", periods_file, ignore.case = TRUE)) read.csv(periods_file, check.names = FALSE) else read_excel(periods_file)

  if (!("BNA" %in% names(df_periods))) {
    stop(
      "The Excel file must have the column BNA. Columns found: ",
      paste(names(df_periods), collapse = ", ")
    )
  }

  basin_row <- df_periods %>%
    mutate(BNA_chr = normalize_bna(BNA)) %>%
    filter(BNA_chr == normalize_bna(basin_id))

  if (nrow(basin_row) != 1) {
    stop(
      "No single row for BNA = ", basin_id,
      ". Matches found: ", nrow(basin_row)
    )
  }

  basin_row
}

get_basin_period <- function(periods_file, basin_id, period_name) {
  # period_name: "calib" | "eval" | "mod" | any suffix with columns
  # ti_<period_name>/tf_<period_name> in the Excel file.
  start_col <- paste0("ti_", period_name)
  end_col   <- paste0("tf_", period_name)

  basin_row <- get_basin_row(periods_file, basin_id)

  if (!all(c(start_col, end_col) %in% names(basin_row))) {
    stop(
      "The Excel file does not have the columns ", start_col, "/", end_col,
      " for period_name = '", period_name, "'. Columns found: ",
      paste(names(basin_row), collapse = ", ")
    )
  }

  start_date <- parse_period_date(basin_row[[start_col]], role = "start")
  end_date   <- parse_period_date(basin_row[[end_col]], role = "end")

  if (end_date <= start_date) {
    stop(
      "Invalid period ('", period_name, "') for BNA = ", basin_id,
      ": start=", start_date, ", end=", end_date
    )
  }

  list(start_date = start_date, end_date = end_date)
}

get_bounds_file <- function(root_dir,
                            hydro_model,
                            exp_folder) {

  env_file <- Sys.getenv("PARAM_BOUNDS_FILE", unset = "")

  if (nzchar(env_file)) {
    env_file <- path.expand(env_file)

    if (!file.exists(env_file)) {
      stop("PARAM_BOUNDS_FILE is set, but it does not exist: ", env_file)
    }

    return(env_file)
  }

  # ----------------------------------------------------------
  # 1. General common file
  # ----------------------------------------------------------

  common_file <- file.path(
    root_dir,
    "08_Calibration",
    "config",
    "param_bounds.csv"
  )

  # ----------------------------------------------------------
  # 2. File specific to a model and experiment
  #    Example:
  #    08_Calibration/config/VIC/param_bounds_01_Q.csv
  # ----------------------------------------------------------

  model_exp_file <- file.path(
    root_dir,
    "08_Calibration",
    "config",
    hydro_model,
    paste0("param_bounds_", exp_folder, ".csv")
  )

  # ----------------------------------------------------------
  # 3. Old legacy file
  # ----------------------------------------------------------

  legacy_file <- file.path(
    root_dir,
    "08_Calibration",
    "DE",
    "config",
    "param_bounds.csv"
  )

  candidates <- c(
    common_file,
    model_exp_file,
    legacy_file
  )

  existing <- candidates[file.exists(candidates)]

  if (length(existing) == 0) {
    stop(
      "param_bounds.csv not found. Paths searched:\n",
      paste(candidates, collapse = "\n")
    )
  }

  existing[1]
}

read_param_bounds <- function(bounds_file) {

  if (!file.exists(bounds_file)) {
    stop("The bounds file does not exist: ", bounds_file)
  }

  bounds <- read_csv(bounds_file, show_col_types = FALSE) %>%
    mutate(
      parameter = as.character(parameter),
      lower = as.numeric(lower),
      upper = as.numeric(upper)
    )

  required_cols <- c("parameter", "lower", "upper")

  if (!all(required_cols %in% names(bounds))) {
    stop("param_bounds.csv must have the columns: ",
         paste(required_cols, collapse = ", "))
  }

  if (any(!is.finite(bounds$lower)) || any(!is.finite(bounds$upper))) {
    stop("Non-finite bounds in param_bounds.csv.")
  }

  if (any(bounds$upper <= bounds$lower)) {
    stop("Parameters with upper <= lower in param_bounds.csv.")
  }

  if (anyDuplicated(bounds$parameter) > 0) {
    stop("Duplicated parameters in param_bounds.csv.")
  }

  if (all(c("INFILT", "INFILT_BASE") %in% bounds$parameter)) {
    stop("Do not use homogeneous INFILT together with INFILT_BASE/INFILT_DXFRAC/INFILT_EXP.")
  }

  if (all(c("DEPTH_2", "DEPTH_2_DELTA") %in% bounds$parameter)) {
    stop("Do not use direct DEPTH_2 together with DEPTH_2_DELTA.")
  }

  if (all(c("DEPTH_3", "DEPTH_3_BASE") %in% bounds$parameter)) {
    stop("Do not use homogeneous DEPTH_3 together with DEPTH_3_BASE/DEPTH_3_DXFRAC/DEPTH_3_EXP.")
  }

  # Optional column "transform" (phase 2): scale in which the optimizer
  # explores the range -- "none" (linear) or "log10" (as Vasquez, for
  # parameters that span several orders of magnitude). The bounds of the
  # file are always in physical units. Without the column, everything is
  # linear (phase-1 files).
  if (!"transform" %in% names(bounds)) bounds$transform <- "none"
  bounds$transform[is.na(bounds$transform) | bounds$transform == ""] <- "none"

  if (!all(bounds$transform %in% c("none", "log10"))) {
    stop("transform must be none or log10 in param_bounds.csv.")
  }

  if (any(bounds$transform == "log10" & bounds$lower <= 0)) {
    stop("log10 parameters with a lower bound <= 0: ",
         paste(bounds$parameter[bounds$transform == "log10" & bounds$lower <= 0], collapse = ", "))
  }

  bounds
}

# ------------------------------------------------------------
# Record of evaluations (results/eval_history.csv), common to GA, DE and DDS:
# one row per real evaluation, with fixed columns (failed evaluations and
# those of objectives without ET carry NA).
# ------------------------------------------------------------

METRIC_COLS <- c(
  "OF", "KGE_Q", "r_Q", "beta_Q", "gamma_Q", "alpha_Q", "KGE09_Q",
  "KGEinv_Q", "r_invQ", "beta_invQ", "gamma_invQ", "eps_invQ", "N_Q",
  "ESP_ET", "r_s_ET", "gamma_ET", "alpha_ET",
  "N_PIXELS_ET", "N_PIXELS_ET_VALID", "WEIGHT_COVERAGE_ET"
)

DERIVED_COLS <- c(
  "DEPTH_2", "MAX_SNOW_TEMP",
  "INFILT_min", "INFILT_mean", "INFILT_max",
  "DEPTH_3_min", "DEPTH_3_mean", "DEPTH_3_max"
)

# Seconds per stage of the trial (log/timing.csv of run_one_trial.sh).
TIMING_COLS <- c(
  "t_started", "t_loading_runtime_config", "t_preparing_vic_inputs",
  "t_updating_vic_parameters", "t_running_vic", "t_creating_totalrunoff",
  "t_preparing_mizuroute_inputs", "t_running_mizuroute",
  "t_extracting_outlet_streamflow", "t_calculating_metrics", "t_total"
)

read_one_row <- function(file, cols) {
  out <- setNames(as.list(rep(NA_real_, length(cols))), cols)
  if (!file.exists(file)) return(out)
  x <- tryCatch(read.csv(file, stringsAsFactors = FALSE), error = function(e) NULL)
  if (is.null(x) || nrow(x) < 1) return(out)
  for (cc in intersect(cols, names(x))) out[[cc]] <- suppressWarnings(as.numeric(x[[cc]][1]))
  out
}

# Row of the record for one evaluation. vals: parameters in physical units,
# with names; run_dir: folder of the trial (metrics/ and params/).
eval_history_row <- function(eval_id, generation, t0, t1, opt_algorithm, exp_folder,
                             basin_id, status, exit_code, objective, vals, run_dir) {
  row <- c(
    list(
      eval_id = eval_id,
      generation = generation,
      started_at = format(t0, "%Y-%m-%d %H:%M:%S"),
      elapsed_seconds = round(as.numeric(difftime(t1, t0, units = "secs")), 1),
      opt_algorithm = opt_algorithm,
      exp_folder = exp_folder,
      basin_id = basin_id,
      calib_objective = Sys.getenv("CALIB_OBJECTIVE", unset = "Q"),
      status = status,
      exit_code = exit_code,
      objective = objective
    ),
    read_one_row(file.path(run_dir, "metrics", "metrics.csv"), METRIC_COLS),
    as.list(vals),
    read_one_row(file.path(run_dir, "params", "derived_params.csv"), DERIVED_COLS),
    read_one_row(file.path(run_dir, "log", "timing.csv"), TIMING_COLS)
  )
  as.data.frame(row, check.names = FALSE, stringsAsFactors = FALSE)
}

# Search space of the optimizer <-> physical units (see "transform" in
# read_param_bounds()). GA/DE work in the search space; everything that is
# written (params.csv, record of evaluations, best parameters) is in
# physical units.
search_bounds <- function(bounds) {
  lg <- bounds$transform == "log10"
  lower <- bounds$lower; upper <- bounds$upper
  lower[lg] <- log10(lower[lg]); upper[lg] <- log10(upper[lg])   # no log10 of negative bounds
  list(lower = lower, upper = upper)
}

to_physical <- function(x, bounds) {
  x <- as.numeric(x)
  lg <- bounds$transform == "log10"
  x[lg] <- 10^x[lg]
  setNames(x, bounds$parameter)
}

to_search <- function(x, bounds) {
  x <- as.numeric(x)
  lg <- bounds$transform == "log10"
  x[lg] <- log10(x[lg])
  setNames(x, bounds$parameter)
}

get_bound <- function(bounds, parameter, bound_name) {
  value <- bounds[[bound_name]][bounds$parameter == parameter]

  if (length(value) != 1) {
    stop("No single bound for ", parameter)
  }

  value
}

clip_value <- function(x, lower, upper) {
  min(max(x, lower), upper)
}

repair_parameter_vector <- function(x, bounds) {

  param_names <- bounds$parameter
  names(x) <- param_names

  # ----------------------------------------------------------
  # 1. General clipping
  # ----------------------------------------------------------

  for (p in param_names) {
    x[p] <- clip_value(
      x[p],
      get_bound(bounds, p, "lower"),
      get_bound(bounds, p, "upper")
    )
  }

  # ----------------------------------------------------------
  # 2. Direct DEPTH_2
  # ----------------------------------------------------------

  if (all(c("DEPTH_1", "DEPTH_2") %in% names(x))) {

    # Relative range DEPTH_2-DEPTH_1: the bound of DEPTH_2_DELTA is reused
    # (same physical constraint, whether DEPTH_2 is calibrated directly or
    # via DELTA) instead of hardcoding 0.1/4.0 again.
    d2_lower <- max(
      get_bound(bounds, "DEPTH_2", "lower"),
      x["DEPTH_1"] + get_bound(bounds, "DEPTH_2_DELTA", "lower")
    )

    d2_upper <- min(
      get_bound(bounds, "DEPTH_2", "upper"),
      x["DEPTH_1"] + get_bound(bounds, "DEPTH_2_DELTA", "upper")
    )

    if (d2_lower > d2_upper) {
      stop("Impossible constraint for DEPTH_2.")
    }

    x["DEPTH_2"] <- clip_value(x["DEPTH_2"], d2_lower, d2_upper)
  }

  # ----------------------------------------------------------
  # 3. DEPTH_2_DELTA
  # ----------------------------------------------------------

  if ("DEPTH_2_DELTA" %in% names(x)) {
    x["DEPTH_2_DELTA"] <- clip_value(
      x["DEPTH_2_DELTA"],
      get_bound(bounds, "DEPTH_2_DELTA", "lower"),
      get_bound(bounds, "DEPTH_2_DELTA", "upper")
    )
  }

  # ----------------------------------------------------------
  # 4. Regularized INFILT_BASE/DEPTH_3_BASE: no special case.
  #
  # The generic clipping per parameter (step 1, above) is already
  # ENOUGH for BASE and for DXFRAC -- unlike the old absolute DX
  # (removed 2026-09-10), DXFRAC lives in [0,1] INDEPENDENTLY of BASE
  # (dx_real = DXFRAC * (upper-BASE) is derived only in
  # 01_Update_VIC_Parameters.R, never here), so there is no combination of
  # BASE+DXFRAC that can fall outside the physical range -- no joint case
  # is needed like the one that existed for BASE+DX. If a variant of
  # absolute delta is ever reintroduced, check the history of this file
  # for the joint case that existed before.

  x
}

write_params_csv <- function(vals, file) {
  tibble(
    parameter = names(vals),
    value = as.numeric(vals)
  ) %>%
    write_csv(file)
}
