#!/usr/bin/env Rscript

# ============================================================
# get_runtime_mR_config.R
#
# Gets the runtime configuration of a basin:
# - MR_SEG_ID from ntopo_<basin_id>.nc
# - STAT_START_DATE from ti_calib of the Excel file
# - STAT_END_DATE from tf_calib of the Excel file
#
# Usage:
#   Rscript Scripts/get_runtime_mR_config.R \
#     <basin_id> <run_dir> <periods_excel>
#
# Outputs:
#   <run_dir>/log/runtime_config.env
#   <run_dir>/log/runtime_config_summary.csv
# ============================================================

suppressPackageStartupMessages({
  library(readxl)
  library(readr)
  library(dplyr)
  library(lubridate)
  library(ncdf4)
})

args <- commandArgs(trailingOnly = TRUE)

if (length(args) != 3) {
  cat("Usage: Rscript get_runtime_mR_config.R <basin_id> <run_dir> <periods_excel>\n")
  quit(status = 1)
}

basin_id     <- as.character(args[1])
run_dir      <- normalizePath(args[2], mustWork = TRUE)
periods_file <- path.expand(args[3])

root_dir <- Sys.getenv("ROOT_DIR", unset = path.expand("~/Tesis"))
log_dir  <- file.path(run_dir, "log")

dir.create(log_dir, recursive = TRUE, showWarnings = FALSE)

if (!file.exists(periods_file)) {
  stop("The Excel file of periods does not exist: ", periods_file)
}

# normalize_bna()/parse_period_date()/get_basin_period() live in
# calibration_common.R -- a single source shared with the scripts that need
# to read OTHER periods (ti_eval/tf_eval) of the same Excel file without
# duplicating the date parsing.
source(file.path(root_dir, "Scripts", "calibration_common.R"))

# ------------------------------------------------------------
# Helpers
# ------------------------------------------------------------

get_outlet_seg_id <- function(nc_file) {

  if (!file.exists(nc_file)) {
    stop("The ntopo file does not exist: ", nc_file)
  }

  nc <- nc_open(nc_file)
  on.exit(nc_close(nc), add = TRUE)

  # ----------------------------------------------------------
  # 1. Find the segId variable
  # ----------------------------------------------------------

  seg_candidates <- c(
    "segId", "segID", "seg_id", "segid",
    "reachID", "reachId", "reach_id"
  )

  seg_var <- intersect(seg_candidates, names(nc$var))[1]

  if (is.na(seg_var)) {
    stop(
      "No segId/reachID variable found in: ", nc_file,
      ". Variables found: ",
      paste(names(nc$var), collapse = ", ")
    )
  }

  # ----------------------------------------------------------
  # 2. Find the downSegId variable
  # ----------------------------------------------------------

  down_candidates <- c(
    "downSegId", "downsegId", "downSegID", "downsegID",
    "down_seg_id", "downstreamSegId", "downstreamID",
    "downstreamId", "toSegment", "tosegment"
  )

  down_var <- intersect(down_candidates, names(nc$var))[1]

  if (is.na(down_var)) {
    stop(
      "No downSegId variable found in: ", nc_file,
      ". Variables found: ",
      paste(names(nc$var), collapse = ", ")
    )
  }

  # ----------------------------------------------------------
  # 3. Read the variables
  # ----------------------------------------------------------

  seg_values_raw  <- as.vector(ncvar_get(nc, seg_var))
  down_values_raw <- as.vector(ncvar_get(nc, down_var))

  if (length(seg_values_raw) != length(down_values_raw)) {
    stop(
      "segId and downSegId have different lengths in: ", nc_file,
      ". length(segId)=", length(seg_values_raw),
      ", length(downSegId)=", length(down_values_raw)
    )
  }

  # Keep the rows where segId is valid.
  # downSegId may be -1, 0, NA, or an ID outside the network.
  valid_seg <- is.finite(seg_values_raw)

  seg_values  <- as.integer(seg_values_raw[valid_seg])
  down_values <- suppressWarnings(as.integer(down_values_raw[valid_seg]))

  if (length(seg_values) == 0) {
    stop("The variable ", seg_var, " has no valid values in: ", nc_file)
  }

  if (anyDuplicated(seg_values) > 0) {
    stop(
      "The variable ", seg_var, " has duplicated segments in: ", nc_file
    )
  }

  # ----------------------------------------------------------
  # 4. Find the outlet with a topological criterion
  # ----------------------------------------------------------
  # Rule:
  #   The outlet is the row whose downSegId is not in the set of
  #   segId of the network.
  #
  # Important:
  #   MR_SEG_ID = segId[outlet_idx]
  #   external_downSegId = downSegId[outlet_idx]
  #
  # downSegId is not used directly as MR_SEG_ID, because that value
  # may be -1, 0, NA, or an external downstream segment.
  # ----------------------------------------------------------

  outlet_idx <- which(!(down_values %in% seg_values))

  if (length(outlet_idx) == 0) {
    stop(
      "No outlet found: every downSegId is in segId. ",
      "Check the topology in: ", nc_file
    )
  }

  if (length(outlet_idx) > 1) {
    stop(
      "Several outlet segments found in: ", nc_file,
      ". Candidate segId = ",
      paste(seg_values[outlet_idx], collapse = ", "),
      ". External downSegId = ",
      paste(down_values[outlet_idx], collapse = ", ")
    )
  }

  outlet_seg_id <- as.integer(seg_values[outlet_idx])
  external_down_seg_id <- as.integer(down_values[outlet_idx])

  list(
    seg_id = outlet_seg_id,
    external_down_seg_id = external_down_seg_id,
    seg_var = seg_var,
    down_var = down_var,
    n_segments = length(seg_values),
    outlet_rule = "segId_associated_with_downSegId_not_in_segId"
  )
}

# ------------------------------------------------------------
# 1. Read the Excel file of periods (via calibration_common.R::get_basin_period()
#    -- a pure refactor, the same result as before for the "calib" period)
# ------------------------------------------------------------

calib_period    <- get_basin_period(periods_file, basin_id, "calib")
stat_start_date <- calib_period$start_date
stat_end_date   <- calib_period$end_date

# ------------------------------------------------------------
# 2. Outlet segID from ntopo
# ------------------------------------------------------------

ntopo_file <- file.path(
  Sys.getenv("INPUT_ROOT", unset = root_dir),
  "07_mizuRoute",
  "mR_nc_inputs",
  basin_id,
  paste0("ntopo_", basin_id, ".nc")
)

seg_info <- get_outlet_seg_id(ntopo_file)

# ------------------------------------------------------------
# 3. .env file for bash
# ------------------------------------------------------------

env_file <- file.path(log_dir, "runtime_config.env")

writeLines(
  c(
    paste0("MR_SEG_ID=", seg_info$seg_id),
    paste0("STAT_START_DATE=", format(stat_start_date, "%Y-%m-%d")),
    paste0("STAT_END_DATE=", format(stat_end_date, "%Y-%m-%d"))
  ),
  env_file
)

# ------------------------------------------------------------
# 4. Readable summary
# ------------------------------------------------------------

summary_df <- tibble(
  basin_id = basin_id,
  MR_SEG_ID = seg_info$seg_id,
  external_down_seg_id = seg_info$external_down_seg_id,
  outlet_rule = seg_info$outlet_rule,
  seg_variable = seg_info$seg_var,
  down_variable = seg_info$down_var,
  n_segments = seg_info$n_segments,
  STAT_START_DATE = format(stat_start_date, "%Y-%m-%d"),
  STAT_END_DATE = format(stat_end_date, "%Y-%m-%d"),
  periods_file = periods_file,
  ntopo_file = ntopo_file,
  run_dir = run_dir
)

write_csv(
  summary_df,
  file.path(log_dir, "runtime_config_summary.csv")
)

message("OK: runtime config written to: ", env_file)
message("MR_SEG_ID=", seg_info$seg_id)
message("STAT_START_DATE=", format(stat_start_date, "%Y-%m-%d"))
message("STAT_END_DATE=", format(stat_end_date, "%Y-%m-%d"))
