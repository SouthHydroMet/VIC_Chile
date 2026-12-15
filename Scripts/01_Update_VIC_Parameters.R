#!/usr/bin/env Rscript

# ============================================================
# 01_Update_VIC_Parameters.R
#
# Updates the VIC parameters of one trial (one individual).
#
# - Changes only the local files of the individual:
#     <run_dir>/vic_inputs/soil/SoilFile_*.txt
#     <run_dir>/vic_inputs/globals/Globals_*.txt
#
# Usage:
#   Rscript Scripts/01_Update_VIC_Parameters.R <basin_id> <run_dir>
#
# Example:
#   Rscript Scripts/01_Update_VIC_Parameters.R 4703002 \
#     08_Calibration/DE/01_Q/4703002/work/gen_0000/ind_0001
# ============================================================

# Specific packages instead of tidyverse (ARC does not have it installed).
suppressPackageStartupMessages({
  library(readr)
  library(dplyr)
  library(tibble)
})

source(
  file.path(
    Sys.getenv("ROOT_DIR", unset = path.expand("~/Tesis")),
    "Scripts", "calibration_common.R"
  )
)

args <- commandArgs(trailingOnly = TRUE)

if (length(args) != 2) {
  cat("Usage: Rscript 01_Update_VIC_Parameters.R <basin_id> <run_dir>\n")
  quit(status = 1)
}

basin_id <- args[1]
run_dir  <- normalizePath(args[2], mustWork = TRUE)

params_file  <- file.path(run_dir, "params", "params.csv")
soilfile_dir <- file.path(run_dir, "vic_inputs", "soil")
globals_dir  <- file.path(run_dir, "vic_inputs", "globals")
log_dir      <- file.path(run_dir, "log")
pc1_file <- file.path(run_dir, "params", "PC1.csv")
bedrock_file <- file.path(run_dir, "params", paste0("bedrock_", basin_id, ".csv"))

dir.create(log_dir, recursive = TRUE, showWarnings = FALSE)

if (!file.exists(params_file)) {
  stop("params.csv does not exist: ", params_file)
}

if (!file.exists(pc1_file)) {
  stop("PC1.csv does not exist: ", pc1_file)
}

if (!dir.exists(soilfile_dir)) {
  stop("soilfile_dir does not exist: ", soilfile_dir)
}

if (!dir.exists(globals_dir)) {
  stop("globals_dir does not exist: ", globals_dir)
}

globalFiles <- list.files(
  path = globals_dir,
  pattern = "^Globals_.*\\.txt$",
  full.names = FALSE
)

soilFiles <- list.files(
  path = soilfile_dir,
  pattern = "^SoilFile_.*\\.txt$",
  full.names = FALSE
)

if (length(globalFiles) == 0) {
  stop("No Globals found in: ", globals_dir)
}

if (length(soilFiles) == 0) {
  stop("No SoilFiles found in: ", soilfile_dir)
}

globalFiles <- sort(globalFiles)
soilFiles   <- sort(soilFiles)

# ------------------------------------------------------------
# 1. Read the parameters from params.csv
# ------------------------------------------------------------

params_raw <- read_csv(
  params_file,
  show_col_types = FALSE,
  col_types = cols(.default = col_character())
)

if (ncol(params_raw) < 2) {
  stop("params.csv must have at least two columns: parameter,value")
}

names_lower <- tolower(names(params_raw))

param_col <- which(names_lower %in% c("parameter", "param", "name"))[1]
value_col <- which(names_lower %in% c("value", "valor"))[1]

if (is.na(param_col)) param_col <- 1
if (is.na(value_col)) value_col <- 2

param_df <- tibble(
  parameter = trimws(as.character(params_raw[[param_col]])),
  value = suppressWarnings(as.numeric(params_raw[[value_col]]))
) %>%
  filter(!is.na(parameter), parameter != "")

if (nrow(param_df) == 0) {
  stop("No parameters read from: ", params_file)
}

if (any(is.na(param_df$value))) {
  bad <- param_df %>% filter(is.na(value))
  stop(
    "Non-numeric values in params.csv:\n",
    paste(bad$parameter, collapse = ", ")
  )
}

duplicated_params <- param_df$parameter[duplicated(param_df$parameter)]

if (length(duplicated_params) > 0) {
  stop(
    "Duplicated parameters in params.csv: ",
    paste(unique(duplicated_params), collapse = ", ")
  )
}

calib_param <- as.list(param_df$value)
names(calib_param) <- param_df$parameter

# ------------------------------------------------------------
# 2. Check the allowed parameters
# ------------------------------------------------------------

global_direct_params <- c(
  "NEW_SNOW_ALB",
  "SNOW_ALB_ACCUM_A",
  "SNOW_ALB_ACCUM_B",
  "SNOW_ALB_THAW_A",
  "SNOW_ALB_THAW_B",
  "MIN_RAIN_TEMP",
  "MAX_SNOW_TEMP",
  "TEMP_RANGE"
)

soil_direct_params <- c(
  "INFILT",
  "INFILT_BASE", "INFILT_DXFRAC", "INFILT_EXP",
  "Ds",
  "Ds_MAX",
  "Ws",
  "Ksat",
  "DEPTH_1",
  "DEPTH_2",
  "DEPTH_2_DELTA",
  "DEPTH_3",
  "DEPTH_3_BASE", "DEPTH_3_DXFRAC", "DEPTH_3_EXP",
  "EXPT",
  "SNOW_ROUGHNESS"
)

# Allowed regularized parameters -- BASE + DXFRAC (fraction in [0,1] of the
# physical range left above BASE) + EXP. dx_real = DXFRAC * (upper - BASE)
# guarantees BASE + dx_real <= upper for ANY possible combination, by
# construction -- no silent clipping, no wasted evaluations (see
# regularize_infilt_pc1()/regularize_depth3_bedrock() below, their formula
# unchanged).
#
# There was a legacy variant (INFILT_DX/DEPTH_3_DX, ABSOLUTE delta) that
# COULD exceed the physical limit and be clipped silently -- removed
# 2026-09-10 by explicit decision of the user, since only
# 08_Calibration/DE/01_Q used it (an old and incomplete experiment, which
# also had data integrity problems found separately). That folder is left
# untouched on disk but can no longer be resumed with this script -- it
# would need this change reverted first.
infilt_reg_params <- c("INFILT_BASE", "INFILT_DXFRAC", "INFILT_EXP")
depth3_reg_params <- c("DEPTH_3_BASE", "DEPTH_3_DXFRAC", "DEPTH_3_EXP")

regularized_allowed <- c(infilt_reg_params, depth3_reg_params)

regularized_detected <- names(calib_param)[
  grepl("_(BASE|DXFRAC|EXP)$", names(calib_param))
]

regularized_not_allowed <- setdiff(
  regularized_detected,
  regularized_allowed
)

if (length(regularized_not_allowed) > 0) {
  stop(
    "Regularized parameters not allowed: ",
    paste(regularized_not_allowed, collapse = ", ")
  )
}

validate_regularized_triplet <- function(direct_param, reg_params, label) {

  if (direct_param %in% names(calib_param) &&
      any(reg_params %in% names(calib_param))) {
    stop(
      "Homogeneous ", direct_param, " cannot be used together with ",
      paste(reg_params, collapse = "/"),
      ". Use a single representation for ", label, "."
    )
  }

  if (any(reg_params %in% names(calib_param)) &&
      !all(reg_params %in% names(calib_param))) {
    stop(
      "To regularize ", label, " you must give the three parameters: ",
      paste(reg_params, collapse = ", ")
    )
  }
}

validate_regularized_triplet(
  direct_param = "INFILT",
  reg_params = infilt_reg_params,
  label = "INFILT"
)

validate_regularized_triplet(
  direct_param = "DEPTH_3",
  reg_params = depth3_reg_params,
  label = "DEPTH_3"
)

infilt_regularized <- all(infilt_reg_params %in% names(calib_param))
depth3_regularized <- all(depth3_reg_params %in% names(calib_param))

if (depth3_regularized && !file.exists(bedrock_file)) {
  stop("The bedrock file required for regularized DEPTH_3 does not exist: ", bedrock_file)
}

allowed_params <- c(global_direct_params, soil_direct_params)

unknown_params <- setdiff(names(calib_param), allowed_params)

if (length(unknown_params) > 0) {
  stop(
    "Unknown parameters in params.csv: ",
    paste(unknown_params, collapse = ", ")
  )
}

if ("DEPTH_2" %in% names(calib_param) &&
    "DEPTH_2_DELTA" %in% names(calib_param)) {
  stop(
    "Direct DEPTH_2 cannot be used together with DEPTH_2_DELTA. ",
    "Use a single representation."
  )
}

if ("DEPTH_2_DELTA" %in% names(calib_param) &&
    !("DEPTH_1" %in% names(calib_param))) {
  stop("DEPTH_2_DELTA needs DEPTH_1 to compute DEPTH_2.")
}

# ------------------------------------------------------------
# Additional check against param_bounds.csv
# ------------------------------------------------------------

basin_dir <- dirname(dirname(dirname(run_dir)))
bounds_file <- Sys.getenv(
  "PARAM_BOUNDS_FILE",
  unset = file.path(
    Sys.getenv("ROOT_DIR", unset = path.expand("~/Tesis")),
    "08_Calibration", "config", "param_bounds.csv"
  )
)

# read_param_bounds() (calibration_common.R) checks the structure of the file
# (columns, duplicates, upper>lower, homogeneous vs. regularized INFILT/DEPTH_3
# exclusivity) -- the same function that 06_run_optimization_pkg.R uses, so
# the check is not implemented twice with the risk of the two diverging.
bounds_df <- read_param_bounds(bounds_file)

param_check <- tibble(
  parameter = names(calib_param),
  value = as.numeric(unlist(calib_param))
) %>%
  left_join(
    bounds_df,
    by = "parameter"
  )

missing_bounds <- param_check %>%
  filter(is.na(lower) | is.na(upper))

if (nrow(missing_bounds) > 0) {
  stop(
    "Parameters without bounds in param_bounds.csv: ",
    paste(missing_bounds$parameter, collapse = ", ")
  )
}

out_of_bounds <- param_check %>%
  filter(value < lower | value > upper)

if (nrow(out_of_bounds) > 0) {
  msg <- out_of_bounds %>%
    mutate(txt = paste0(parameter, "=", value, " outside [", lower, ", ", upper, "]")) %>%
    pull(txt) %>%
    paste(collapse = "; ")

  stop("Parameters out of bounds before running VIC: ", msg)
}

# ------------------------------------------------------------
# 3. Helpers
# ------------------------------------------------------------

get_first_param <- function(keys) {
  hit <- keys[keys %in% names(calib_param)]
  if (length(hit) == 0) return(NULL)
  calib_param[[hit[1]]]
}

check_range <- function(value, name, lower = -Inf, upper = Inf) {

  if (!is.finite(value)) {
    stop("Non-finite value for ", name, ": ", value)
  }

  if (value < lower || value > upper) {
    stop(
      "Value out of range for ", name,
      ". Value=", value,
      ". Allowed range=[", lower, ", ", upper, "]"
    )
  }

  value
}

rewrite_global_param <- function(lines, var_name, value, file_name) {

  # Line such as:
  # VAR_NAME   value   # comment
  pattern <- paste0("^\\s*", var_name, "\\s+")
  idx <- grep(pattern, lines)

  if (length(idx) != 1) {
    stop("No single line for ", var_name, " in the Globals file: ", file_name)
  }

  line <- lines[idx]
  comment <- ""

  if (grepl("#", line, fixed = TRUE)) {
    parts <- strsplit(line, "#", fixed = TRUE)[[1]]
    comment <- paste0("#", paste(parts[-1], collapse = "#"))
  }

  if (comment == "") {
    lines[idx] <- paste(var_name, value, sep = "\t")
  } else {
    lines[idx] <- paste(var_name, value, comment, sep = "\t")
  }

  lines
}

get_col_idx <- function(colNames, var_name, soil_file) {
  idx <- which(colNames == var_name)

  if (length(idx) != 1) {
    stop("No single column for ", var_name, " in the soil file: ", soil_file)
  }

  idx
}

# ------------------------------------------------------------
# Helpers for the spatial regularization with PC1
# ------------------------------------------------------------

make_coord_key <- function(lat, lon, digits = 5) {
  paste0(
    sprintf(paste0("%.", digits, "f"), as.numeric(lat)),
    "_",
    sprintf(paste0("%.", digits, "f"), as.numeric(lon))
  )
}

prepare_pc1_lookup <- function(pc1_file, basin_id, digits_key = 5) {

  pc1_df <- read_csv(pc1_file, show_col_types = FALSE)

  required_pc1_cols <- c("ID", "BNA", "lat", "lon")

  if (!all(required_pc1_cols %in% names(pc1_df))) {
    stop(
      "PC1.csv must have the columns: ",
      paste(required_pc1_cols, collapse = ", "),
      ". Columns found: ",
      paste(names(pc1_df), collapse = ", ")
    )
  }

  pc1_df <- pc1_df %>%
    mutate(
      BNA = as.character(BNA),
      ID = as.numeric(ID),
      lat = as.numeric(lat),
      lon = as.numeric(lon)
    ) %>%
    filter(BNA == as.character(basin_id))

  if (nrow(pc1_df) == 0) {
    stop("PC1.csv has no rows for BNA = ", basin_id)
  }

  # Prefer PC1_norm if present. Otherwise normalize the raw PC1.
  if ("PC1_norm" %in% names(pc1_df)) {

    pc1_df <- pc1_df %>%
      mutate(PC1_xmap = as.numeric(PC1_norm))

  } else if ("PC1" %in% names(pc1_df)) {

    pc1_df <- pc1_df %>%
      mutate(PC1 = as.numeric(PC1))

    pc1_min <- min(pc1_df$PC1, na.rm = TRUE)
    pc1_max <- max(pc1_df$PC1, na.rm = TRUE)

    if (!is.finite(pc1_min) || !is.finite(pc1_max) || pc1_max == pc1_min) {
      stop("PC1 cannot be normalized: non-finite values or zero range.")
    }

    pc1_df <- pc1_df %>%
      mutate(PC1_xmap = (PC1 - pc1_min) / (pc1_max - pc1_min))

  } else {
    stop("PC1.csv must have PC1_norm or PC1.")
  }

  if (any(!is.finite(pc1_df$PC1_xmap))) {
    stop("PC1_xmap has non-finite values.")
  }

  pc1_df <- pc1_df %>%
    mutate(
      PC1_xmap = pmin(pmax(PC1_xmap, 0), 1),
      coord_key = make_coord_key(lat, lon, digits = digits_key)
    )

  duplicated_keys <- pc1_df$coord_key[duplicated(pc1_df$coord_key)]

  if (length(duplicated_keys) > 0) {
    stop(
      "Duplicated coordinates in PC1.csv after rounding: ",
      paste(unique(duplicated_keys), collapse = ", ")
    )
  }

  pc1_df
}

get_pc1_for_soil <- function(soilData, colNames, soil_file, pc1_lookup, digits_key = 5) {

  idx_grid <- get_col_idx(colNames, "GRID", soil_file)
  idx_lat  <- get_col_idx(colNames, "LAT", soil_file)
  idx_lon  <- get_col_idx(colNames, "LON", soil_file)

  soil_grid <- as.numeric(soilData[[idx_grid]])
  soil_lat  <- as.numeric(soilData[[idx_lat]])
  soil_lon  <- as.numeric(soilData[[idx_lon]])

  soil_key <- make_coord_key(soil_lat, soil_lon, digits = digits_key)

  pc1_match <- pc1_lookup$PC1_xmap[match(soil_key, pc1_lookup$coord_key)]

  # Fallback by GRID/ID if some cell does not match by coordinates.
  missing_idx <- which(!is.finite(pc1_match))

  if (length(missing_idx) > 0) {
    pc1_by_id <- pc1_lookup$PC1_xmap[match(soil_grid[missing_idx], pc1_lookup$ID)]
    pc1_match[missing_idx] <- pc1_by_id
  }

  missing_idx <- which(!is.finite(pc1_match))

  if (length(missing_idx) > 0) {
    example_rows <- paste(
      paste0(
        "GRID=", soil_grid[missing_idx],
        ", LAT=", soil_lat[missing_idx],
        ", LON=", soil_lon[missing_idx]
      ),
      collapse = " | "
    )

    stop(
      "Could not match the SoilFile with PC1 for: ",
      soil_file,
      ". Cells without a match: ",
      example_rows
    )
  }

  pc1_match
}

regularize_infilt_pc1 <- function(x_min, dx, x_exp, x_map,
                                  lower,
                                  upper) {
  # No default: lower/upper must come from PHYSICAL_PARAM_LIMITS$INFILT
  # (calibration_common.R) at the call site -- a default hardcoded here
  # would duplicate that same source of truth.

  if (!is.finite(x_min) || !is.finite(dx) || !is.finite(x_exp)) {
    stop("INFILT_BASE, dx (derived from INFILT_DXFRAC) or INFILT_EXP not finite.")
  }

  if (x_min < lower || x_min > upper) {
    stop("INFILT_BASE out of range: ", x_min)
  }

  if (dx < 0) {
    stop("dx of INFILT (derived from INFILT_DXFRAC) must be >= 0.")
  }

  # Check the maximum as in the reference code
  if ((x_min + dx) > upper) {
    dx <- upper - x_min
  }

  out <- x_min + dx * shape_map(x_map, x_exp)

  out <- pmin(pmax(out, lower), upper)

  round(out, digits = 5)
}

# Shape of the regularizing map (x in [0, 1], PC1 or bedrock normalized
# min-max per basin) according to the exponent, common to INFILT and DEPTH_3:
#   EXP >= 0: x^EXP        (EXP=1 linear; >1 most cells near BASE; <1 most
#                           near BASE+dx; EXP=0 -> all at BASE+dx, with
#                           0^0 = 1)
#   EXP <  0: (1-x)^|EXP|  (the same curve on the inverted map: EXP = -2 is
#                           the mirror of EXP = +2)
# It is the ONLY formulation (decision of the user 2026-10-12). It replaces
# the one of Vasquez's reference script used in phase 1 (1 - x^|EXP| for
# EXP < 0), which is discontinuous at EXP = 0: in 4703002, with BASE=0.05 and
# DXFRAC=0.5, the mean INFILT jumped from 0.220 (EXP=+0.01) to 0.055
# (EXP=-0.01); with this one it is 0.221. The distributed results of phase 1
# (02_Q_dist, 04_QET_dist) are reproduced only with the earlier scripts
# (_backup/scripts_pre_refactor_20261012.tar.gz).
shape_map <- function(x_map, x_exp) {
  if (x_exp < 0) (1 - x_map)^abs(x_exp) else x_map^x_exp
}

regularize_depth3_bedrock <- function(x_min, dx, x_exp, x_map,
                                      lower,
                                      upper) {
  # No default: lower/upper must come from PHYSICAL_PARAM_LIMITS$DEPTH_3
  # (calibration_common.R) at the call site -- a default hardcoded here
  # would duplicate that same source of truth.

  if (!is.finite(x_min) || !is.finite(dx) || !is.finite(x_exp)) {
    stop("DEPTH_3_BASE, dx (derived from DEPTH_3_DXFRAC) or DEPTH_3_EXP not finite.")
  }

  if (x_min < lower || x_min > upper) {
    stop("DEPTH_3_BASE out of range: ", x_min)
  }

  if (dx < 0) {
    stop("dx of DEPTH_3 (derived from DEPTH_3_DXFRAC) must be >= 0.")
  }

  # Make sure the final DEPTH_3 does not exceed the allowed maximum
  if ((x_min + dx) > upper) {
    dx <- upper - x_min
  }

  out <- x_min + dx * shape_map(x_map, x_exp)

  out <- pmin(pmax(out, lower), upper)

  round(out, digits = 5)
}

# ------------------------------------------------------------
# Helpers for the spatial regularization with depth to bedrock
# ------------------------------------------------------------

prepare_bedrock_lookup <- function(bedrock_file, digits_key = 5) {

  bedrock_df <- read_csv(bedrock_file, show_col_types = FALSE)

  required_cols <- c(
    "ID",
    "lat",
    "lon",
    "depth_to_bedrock_norm"
  )

  if (!all(required_cols %in% names(bedrock_df))) {
    stop(
      "bedrock.csv must have the columns: ",
      paste(required_cols, collapse = ", "),
      ". Columns found: ",
      paste(names(bedrock_df), collapse = ", ")
    )
  }

  bedrock_df <- bedrock_df %>%
    mutate(
      ID = as.numeric(ID),
      lat = as.numeric(lat),
      lon = as.numeric(lon),
      depth_to_bedrock_norm = as.numeric(depth_to_bedrock_norm)
    )

  if (any(!is.finite(bedrock_df$depth_to_bedrock_norm))) {
    stop("depth_to_bedrock_norm has non-finite values in: ", bedrock_file)
  }

  if (
    min(bedrock_df$depth_to_bedrock_norm, na.rm = TRUE) < -1e-8 ||
    max(bedrock_df$depth_to_bedrock_norm, na.rm = TRUE) > 1 + 1e-8
  ) {
    stop("depth_to_bedrock_norm must be between 0 and 1 in: ", bedrock_file)
  }

  bedrock_df <- bedrock_df %>%
    mutate(
      depth_to_bedrock_norm = pmin(pmax(depth_to_bedrock_norm, 0), 1),
      coord_key = make_coord_key(lat, lon, digits = digits_key)
    )

  duplicated_keys <- bedrock_df$coord_key[duplicated(bedrock_df$coord_key)]

  if (length(duplicated_keys) > 0) {
    stop(
      "Duplicated coordinates in bedrock.csv after rounding: ",
      paste(unique(duplicated_keys), collapse = ", ")
    )
  }

  bedrock_df
}

get_bedrock_for_soil <- function(soilData, colNames, soil_file,
                                 bedrock_lookup, digits_key = 5) {

  idx_grid <- get_col_idx(colNames, "GRID", soil_file)
  idx_lat  <- get_col_idx(colNames, "LAT", soil_file)
  idx_lon  <- get_col_idx(colNames, "LON", soil_file)

  soil_grid <- as.numeric(soilData[[idx_grid]])
  soil_lat  <- as.numeric(soilData[[idx_lat]])
  soil_lon  <- as.numeric(soilData[[idx_lon]])

  soil_key <- make_coord_key(soil_lat, soil_lon, digits = digits_key)

  bedrock_match <- bedrock_lookup$depth_to_bedrock_norm[
    match(soil_key, bedrock_lookup$coord_key)
  ]

  # Fallback by GRID/ID if some cell does not match by coordinates.
  missing_idx <- which(!is.finite(bedrock_match))

  if (length(missing_idx) > 0) {
    bedrock_by_id <- bedrock_lookup$depth_to_bedrock_norm[
      match(soil_grid[missing_idx], bedrock_lookup$ID)
    ]
    bedrock_match[missing_idx] <- bedrock_by_id
  }

  missing_idx <- which(!is.finite(bedrock_match))

  if (length(missing_idx) > 0) {
    example_rows <- paste(
      paste0(
        "GRID=", soil_grid[missing_idx],
        ", LAT=", soil_lat[missing_idx],
        ", LON=", soil_lon[missing_idx]
      ),
      collapse = " | "
    )

    stop(
      "Could not match the SoilFile with bedrock for: ",
      soil_file,
      ". Cells without a match: ",
      example_rows
    )
  }

  bedrock_match
}

# Columns of the VIC soil file
colNames <- c(
  "#RUN", "GRID", "LAT", "LON", "INFILT", "Ds", "Ds_MAX", "Ws",
  "C", "EXPT_1", "EXPT_2", "EXPT_3", "Ksat_1", "Ksat_2", "Ksat_3",
  "PHI_1", "PHI_2", "PHI_3", "MOIST_1", "MOIST_2", "MOIST_3",
  "ELEV", "DEPTH_1", "DEPTH_2", "DEPTH_3", "AVG_T", "DP",
  "BUBLE1", "BUBLE2", "BUBLE3", "QUARZ1", "QUARZ2", "QUARZ3",
  "BULKDN1", "BULKDN2", "BULKDN3", "PARTDN1", "PARTDN2",
  "PARTDN3", "OFF_GMT", "WcrFT1", "WcrFT2", "WcrFT3",
  "WpFT1", "WpFT2", "WpFT3", "Z0_SOIL", "Z0_SNOW", "PRCP",
  "RESM1", "RESM2", "RESM3", "FS_ACTV"
)

# ------------------------------------------------------------
# Read PC1 and bedrock for the spatial regularization
# ------------------------------------------------------------

digits_key <- as.integer(Sys.getenv("PC1_COORD_DIGITS", "5"))

pc1_lookup <- prepare_pc1_lookup(
  pc1_file = pc1_file,
  basin_id = basin_id,
  digits_key = digits_key
)

bedrock_lookup <- NULL

if (depth3_regularized) {
  bedrock_lookup <- prepare_bedrock_lookup(
    bedrock_file = bedrock_file,
    digits_key = digits_key
  )
}

# ------------------------------------------------------------
# 4. Homogeneous soil values
# ------------------------------------------------------------

soil_updates <- list()

# NOTE: the check_range() calls below read the bounds from bounds_df
# (param_bounds.csv) instead of literals -- single source of truth. INFILT and
# DEPTH_3 here are the "direct" mode (not regularized via BASE/DX/EXP); they
# are reachable only if param_bounds.csv has a literal "INFILT"/"DEPTH_3" row
# (today it does not, so these 2 lines are dormant -- the generic check above
# would already have failed before getting here if calib_param had
# "INFILT"/"DEPTH_3" without a matching row).

v <- get_first_param(c("INFILT"))
if (!is.null(v)) soil_updates$INFILT <- check_range(v, "INFILT", get_bound(bounds_df, "INFILT", "lower"), get_bound(bounds_df, "INFILT", "upper"))

v <- get_first_param(c("Ds"))
if (!is.null(v)) soil_updates$Ds <- check_range(v, "Ds", get_bound(bounds_df, "Ds", "lower"), get_bound(bounds_df, "Ds", "upper"))

v <- get_first_param(c("Ds_MAX"))
if (!is.null(v)) soil_updates$Ds_MAX <- check_range(v, "Ds_MAX", get_bound(bounds_df, "Ds_MAX", "lower"), get_bound(bounds_df, "Ds_MAX", "upper"))

v <- get_first_param(c("Ws"))
if (!is.null(v)) soil_updates$Ws <- check_range(v, "Ws", get_bound(bounds_df, "Ws", "lower"), get_bound(bounds_df, "Ws", "upper"))

v <- get_first_param(c("Ksat"))
if (!is.null(v)) soil_updates$Ksat <- check_range(v, "Ksat", get_bound(bounds_df, "Ksat", "lower"), get_bound(bounds_df, "Ksat", "upper"))

v <- get_first_param(c("DEPTH_1"))
if (!is.null(v)) soil_updates$DEPTH_1 <- check_range(v, "DEPTH_1", get_bound(bounds_df, "DEPTH_1", "lower"), get_bound(bounds_df, "DEPTH_1", "upper"))

v <- get_first_param(c("DEPTH_2"))
if (!is.null(v)) {
  # "Direct" mode of DEPTH_2 (without DELTA): a dead path today -- it is
  # mutually exclusive with DEPTH_2_DELTA (checked above) and
  # param_bounds.csv only has the DEPTH_2_DELTA row, not an absolute
  # "DEPTH_2" row. If this mode is ever revived, add a "DEPTH_2" row to
  # param_bounds.csv and replace the 0.11/4.5 below with
  # get_bound(bounds_df, "DEPTH_2", ...).
  soil_updates$DEPTH_2 <- check_range(v, "DEPTH_2", 0.11, 4.5)
}

v <- get_first_param(c("DEPTH_2_DELTA"))
if (!is.null(v)) {

  depth2_delta <- check_range(
    v, "DEPTH_2_DELTA",
    get_bound(bounds_df, "DEPTH_2_DELTA", "lower"),
    get_bound(bounds_df, "DEPTH_2_DELTA", "upper")
  )

  if (!("DEPTH_1" %in% names(soil_updates))) {
    stop("DEPTH_2_DELTA needs DEPTH_1 in soil_updates.")
  }

  soil_updates$DEPTH_2 <- soil_updates$DEPTH_1 + depth2_delta
}

v <- get_first_param(c("DEPTH_3"))
if (!is.null(v)) soil_updates$DEPTH_3 <- check_range(v, "DEPTH_3", get_bound(bounds_df, "DEPTH_3", "lower"), get_bound(bounds_df, "DEPTH_3", "upper"))

v <- get_first_param(c("EXPT"))
if (!is.null(v)) soil_updates$EXPT <- check_range(v, "EXPT", get_bound(bounds_df, "EXPT", "lower"), get_bound(bounds_df, "EXPT", "upper"))

v <- get_first_param(c("SNOW_ROUGHNESS"))
if (!is.null(v)) soil_updates$SNOW_ROUGHNESS <- check_range(v, "SNOW_ROUGHNESS", get_bound(bounds_df, "SNOW_ROUGHNESS", "lower"), get_bound(bounds_df, "SNOW_ROUGHNESS", "upper"))

# Additional check of the depths if both are updated
if (all(c("DEPTH_1", "DEPTH_2") %in% names(soil_updates))) {

  depth1 <- soil_updates$DEPTH_1
  depth2 <- soil_updates$DEPTH_2

  depth2_delta_lower <- get_bound(bounds_df, "DEPTH_2_DELTA", "lower")
  depth2_delta_upper <- get_bound(bounds_df, "DEPTH_2_DELTA", "upper")

  if (depth2 < depth1 + depth2_delta_lower) {
    stop("DEPTH_2 must be at least DEPTH_1 + ", depth2_delta_lower)
  }

  if (depth2 > depth1 + depth2_delta_upper) {
    stop("DEPTH_2 must be at most DEPTH_1 + ", depth2_delta_upper)
  }
}

# ------------------------------------------------------------
# 5. Update the local Globals
# ------------------------------------------------------------

global_params_to_update <- intersect(
  names(calib_param),
  c(
    "NEW_SNOW_ALB",
    "SNOW_ALB_ACCUM_A",
    "SNOW_ALB_ACCUM_B",
    "SNOW_ALB_THAW_A",
    "SNOW_ALB_THAW_B"
  )
)

# Temperature case:
# Option A: MIN_RAIN_TEMP + TEMP_RANGE => MAX_SNOW_TEMP = MIN_RAIN_TEMP + TEMP_RANGE
# Option B: MIN_RAIN_TEMP + MAX_SNOW_TEMP directly
# TEMP_RANGE and MAX_SNOW_TEMP are not allowed together, to avoid ambiguity.

if ("TEMP_RANGE" %in% names(calib_param) && "MAX_SNOW_TEMP" %in% names(calib_param)) {
  stop("Use TEMP_RANGE or MAX_SNOW_TEMP, but not both.")
}

if ("TEMP_RANGE" %in% names(calib_param) && !("MIN_RAIN_TEMP" %in% names(calib_param))) {
  stop("TEMP_RANGE needs MIN_RAIN_TEMP to compute MAX_SNOW_TEMP.")
}

temperature_updates <- list()

if ("MIN_RAIN_TEMP" %in% names(calib_param)) {
  min_rain_temp <- calib_param[["MIN_RAIN_TEMP"]]
  temperature_updates$MIN_RAIN_TEMP <- min_rain_temp

  if ("TEMP_RANGE" %in% names(calib_param)) {
    temperature_updates$MAX_SNOW_TEMP <- min_rain_temp + calib_param[["TEMP_RANGE"]]
  }
}

if ("MAX_SNOW_TEMP" %in% names(calib_param)) {
  temperature_updates$MAX_SNOW_TEMP <- calib_param[["MAX_SNOW_TEMP"]]
}

for (gf in globalFiles) {

  global_path <- file.path(globals_dir, gf)
  globalLines <- readLines(global_path, warn = FALSE)

  for (var_name in global_params_to_update) {
    globalLines <- rewrite_global_param(
      lines = globalLines,
      var_name = var_name,
      value = calib_param[[var_name]],
      file_name = gf
    )
  }

  for (var_name in names(temperature_updates)) {
    globalLines <- rewrite_global_param(
      lines = globalLines,
      var_name = var_name,
      value = temperature_updates[[var_name]],
      file_name = gf
    )
  }

  writeLines(globalLines, global_path)
}

# ------------------------------------------------------------
# 6. Update the local SoilFiles
# ------------------------------------------------------------

applied_infilt <- numeric(0)
applied_depth3 <- numeric(0)

for (sf in soilFiles) {

  soil_path <- file.path(soilfile_dir, sf)

  soilData <- read_table(
    soil_path,
    col_names = FALSE,
    show_col_types = FALSE,
    progress = FALSE
  )

  if (ncol(soilData) != length(colNames)) {
    stop(
      "Unexpected number of columns in ", sf,
      ". Expected: ", length(colNames),
      ". Found: ", ncol(soilData)
    )
  }

  # ----------------------------------------------------------
  # INFILT regularized in space with PC1
  # ----------------------------------------------------------

  if (infilt_regularized) {

    idx_infilt <- get_col_idx(colNames, "INFILT", sf)

    pc1_xmap <- get_pc1_for_soil(
      soilData = soilData,
      colNames = colNames,
      soil_file = sf,
      pc1_lookup = pc1_lookup,
      digits_key = digits_key
    )

    infilt_upper <- unname(PHYSICAL_PARAM_LIMITS$INFILT["upper"])
    infilt_base  <- calib_param[["INFILT_BASE"]]

    # dx_real = fraction * range left up to the physical limit -- by
    # construction it never exceeds infilt_upper, so
    # regularize_infilt_pc1() never needs to clip it (its own internal safety
    # if stays as defence in depth; it should never trigger with this
    # derivation).
    infilt_dx <- calib_param[["INFILT_DXFRAC"]] * (infilt_upper - infilt_base)

    infilt_new <- regularize_infilt_pc1(
      x_min = infilt_base,
      dx    = infilt_dx,
      x_exp = calib_param[["INFILT_EXP"]],
      x_map = pc1_xmap,
      lower = unname(PHYSICAL_PARAM_LIMITS$INFILT["lower"]),
      upper = infilt_upper
    )

    soilData[[idx_infilt]] <- infilt_new
  }

  # ----------------------------------------------------------
  # DEPTH_3 regularized in space with depth to bedrock
  # ----------------------------------------------------------

  if (depth3_regularized) {

    idx_depth3 <- get_col_idx(colNames, "DEPTH_3", sf)

    bedrock_xmap <- get_bedrock_for_soil(
      soilData = soilData,
      colNames = colNames,
      soil_file = sf,
      bedrock_lookup = bedrock_lookup,
      digits_key = digits_key
    )

    depth3_upper <- unname(PHYSICAL_PARAM_LIMITS$DEPTH_3["upper"])
    depth3_base  <- calib_param[["DEPTH_3_BASE"]]

    # See the equivalent comment in the INFILT block above.
    depth3_dx <- calib_param[["DEPTH_3_DXFRAC"]] * (depth3_upper - depth3_base)

    depth3_new <- regularize_depth3_bedrock(
      x_min = depth3_base,
      dx    = depth3_dx,
      x_exp = calib_param[["DEPTH_3_EXP"]],
      x_map = bedrock_xmap,
      lower = unname(PHYSICAL_PARAM_LIMITS$DEPTH_3["lower"]),
      upper = depth3_upper
    )

    soilData[[idx_depth3]] <- depth3_new
  }

  # Direct scalar parameters
  if ("INFILT" %in% names(soil_updates)) {
    soilData[[get_col_idx(colNames, "INFILT", sf)]] <- soil_updates$INFILT
  }

  if ("Ds" %in% names(soil_updates)) {
    soilData[[get_col_idx(colNames, "Ds", sf)]] <- soil_updates$Ds
  }

  if ("Ds_MAX" %in% names(soil_updates)) {
    soilData[[get_col_idx(colNames, "Ds_MAX", sf)]] <- soil_updates$Ds_MAX
  }

  if ("Ws" %in% names(soil_updates)) {
    soilData[[get_col_idx(colNames, "Ws", sf)]] <- soil_updates$Ws
  }

  if ("DEPTH_1" %in% names(soil_updates)) {
    soilData[[get_col_idx(colNames, "DEPTH_1", sf)]] <- soil_updates$DEPTH_1
  }

  if ("DEPTH_2" %in% names(soil_updates)) {
    soilData[[get_col_idx(colNames, "DEPTH_2", sf)]] <- soil_updates$DEPTH_2
  }

  if ("DEPTH_3" %in% names(soil_updates)) {
    soilData[[get_col_idx(colNames, "DEPTH_3", sf)]] <- soil_updates$DEPTH_3
  }

  # Homogeneous Ksat in the 3 layers
  if ("Ksat" %in% names(soil_updates)) {
    soilData[[get_col_idx(colNames, "Ksat_1", sf)]] <- soil_updates$Ksat
    soilData[[get_col_idx(colNames, "Ksat_2", sf)]] <- soil_updates$Ksat
    soilData[[get_col_idx(colNames, "Ksat_3", sf)]] <- soil_updates$Ksat
  }

  # Homogeneous EXPT in the 3 layers
  if ("EXPT" %in% names(soil_updates)) {
    soilData[[get_col_idx(colNames, "EXPT_1", sf)]] <- soil_updates$EXPT
    soilData[[get_col_idx(colNames, "EXPT_2", sf)]] <- soil_updates$EXPT
    soilData[[get_col_idx(colNames, "EXPT_3", sf)]] <- soil_updates$EXPT
  }

  # Snow roughness
  if ("SNOW_ROUGHNESS" %in% names(soil_updates)) {
    soilData[[get_col_idx(colNames, "Z0_SNOW", sf)]] <- soil_updates$SNOW_ROUGHNESS
  }

  # Initial moisture consistent with the calibrated thicknesses (phase 2,
  # INIT_MOIST_FROM_DEPTH=1 in Scripts/experiments/*.env). Same formula as
  # Vasquez's reference script (00_REF_Set_VIC_params_files_*.R), with which
  # the a priori soils were built (checked 2026-10-12: layers 1 and 3 exact
  # in the 7035 cells): 30 % of a porosity of 0.39 times the layer
  # thickness, in mm. Without this, the initial moisture stayed that of the a
  # priori thicknesses (VIC only clips it if it exceeds the capacity). Off by
  # default so that phase 1 does not change.
  if (Sys.getenv("INIT_MOIST_FROM_DEPTH", unset = "0") == "1") {
    for (layer in 1:3) {
      soilData[[get_col_idx(colNames, paste0("MOIST_", layer), sf)]] <-
        round(0.39 * 1000 * 0.3 * as.numeric(soilData[[get_col_idx(colNames, paste0("DEPTH_", layer), sf)]]), 2)
    }
  }

  write_delim(
    x = soilData,
    file = soil_path,
    delim = "\t",
    append = FALSE,
    col_names = FALSE
  )

  applied_infilt <- c(applied_infilt, soilData[[get_col_idx(colNames, "INFILT", sf)]])
  applied_depth3 <- c(applied_depth3, soilData[[get_col_idx(colNames, "DEPTH_3", sf)]])
}

# ------------------------------------------------------------
# 7. Summary of the applied parameters
# ------------------------------------------------------------

param_out <- tibble(
  parameter = names(calib_param),
  value = unlist(calib_param)
)

write_csv(param_out, file.path(run_dir, "params", "calib_params.csv"))

# Effective values VIC receives (for the record of iterations): those derived
# from the superparameters and the per-cell range of INFILT/DEPTH_3
# (constant if homogeneous, different per cell if regularized).
derived <- tibble(
  DEPTH_2 = if ("DEPTH_2" %in% names(soil_updates)) soil_updates$DEPTH_2 else NA_real_,
  MAX_SNOW_TEMP = if ("MAX_SNOW_TEMP" %in% names(temperature_updates)) temperature_updates$MAX_SNOW_TEMP else NA_real_,
  INFILT_min = min(applied_infilt), INFILT_mean = mean(applied_infilt), INFILT_max = max(applied_infilt),
  DEPTH_3_min = min(applied_depth3), DEPTH_3_mean = mean(applied_depth3), DEPTH_3_max = max(applied_depth3)
)

write_csv(derived, file.path(run_dir, "params", "derived_params.csv"))

summary_file <- file.path(log_dir, "update_vic_parameters_summary.txt")

cat(
  paste0("basin_id=", basin_id, "\n"),
  paste0("run_dir=", run_dir, "\n"),
  paste0("params_file=", params_file, "\n"),
  paste0("bounds_file=", bounds_file, "\n"),
  paste0("soilfile_dir=", soilfile_dir, "\n"),
  paste0("globals_dir=", globals_dir, "\n"),
  paste0("n_soil_files=", length(soilFiles), "\n"),
  paste0("n_global_files=", length(globalFiles), "\n"),
  paste0("n_params=", length(calib_param), "\n"),
  paste0("soil_updates=", paste(names(soil_updates), collapse = ","), "\n"),
  paste0("global_updates=", paste(c(global_params_to_update, names(temperature_updates)), collapse = ","), "\n"),
  paste0("pc1_file=", pc1_file, "\n"),
  paste0("pc1_coord_digits=", digits_key, "\n"),
  paste0("pc1_n_rows=", nrow(pc1_lookup), "\n"),
  paste0("infilt_regularized=", infilt_regularized, "\n"),
  paste0("bedrock_file=", bedrock_file, "\n"),
  paste0("bedrock_n_rows=", ifelse(is.null(bedrock_lookup), 0, nrow(bedrock_lookup)), "\n"),
  paste0("depth3_regularized=", depth3_regularized, "\n"),
  sep = "",
  file = summary_file
)

message("OK: VIC parameters updated locally in: ", run_dir)
