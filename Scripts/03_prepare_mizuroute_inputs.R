#!/usr/bin/env Rscript

# ============================================================
# 03_prepare_mizuroute_inputs.R
#
# Prepares the mizuRoute inputs of one trial (one individual).
#
# Usage:
#   Rscript Scripts/03_prepare_mizuroute_inputs.R <basin_id> <run_dir>
# ============================================================

args <- commandArgs(trailingOnly = TRUE)

if (length(args) != 2) {
  stop("Usage: Rscript 03_prepare_mizuroute_inputs.R <basin_id> <run_dir>")
}

basin_id <- args[1]
run_dir  <- normalizePath(args[2], mustWork = TRUE)

suppressPackageStartupMessages(library(ncdf4))

root_dir <- Sys.getenv("ROOT_DIR", unset = path.expand("~/Tesis"))

# INPUT_ROOT (phase 2): on ARC, copy of the inputs on the local disk of the node.
input_root <- Sys.getenv("INPUT_ROOT", unset = root_dir)

# Current global folders
mr_static_base_dir <- file.path(input_root, "07_mizuRoute", "mR_nc_inputs", basin_id)

# Local folders of the individual
mr_input_run_dir  <- file.path(run_dir, "mizuroute_inputs")
mr_output_run_dir <- file.path(run_dir, "mizuroute_outputs")
log_dir           <- file.path(run_dir, "log")

dir.create(mr_input_run_dir, recursive = TRUE, showWarnings = FALSE)
dir.create(mr_output_run_dir, recursive = TRUE, showWarnings = FALSE)
dir.create(log_dir, recursive = TRUE, showWarnings = FALSE)

if (!dir.exists(mr_static_base_dir)) {
  stop("The global mizuRoute folder does not exist: ", mr_static_base_dir)
}

local_total_runoff <- file.path(
  mr_input_run_dir,
  paste0("totalRunoff_", basin_id, ".nc")
)

if (!file.exists(local_total_runoff)) {
  stop("Expected local totalRunoff does not exist: ", local_total_runoff)
}

# ------------------------------------------------------------
# 1. Copy the static mizuRoute files to the individual
# ------------------------------------------------------------

# Only the 4 files mizuRoute uses (the same in the 120 basins); the rest of
# the folder are GIS inputs that used to be copied in every trial.
files_to_copy <- file.path(mr_static_base_dir, c(
  paste0(basin_id, "_distr.control"),
  "distr_param.default",
  paste0("mapping_", basin_id, ".nc"),
  paste0("ntopo_", basin_id, ".nc")
))

missing_static <- files_to_copy[!file.exists(files_to_copy)]

if (length(missing_static) > 0) {
  stop("Static mizuRoute files are missing:\n", paste(missing_static, collapse = "\n"))
}

files_copied <- sum(file.copy(files_to_copy, mr_input_run_dir, overwrite = TRUE))

# ------------------------------------------------------------
# 2. Find the local distr.control
# ------------------------------------------------------------

control_candidates <- list.files(
  mr_input_run_dir,
  pattern = "distr\\.control$",
  full.names = TRUE
)

if (length(control_candidates) == 0) {
  stop("No *distr.control file found in: ", mr_input_run_dir)
}

if (length(control_candidates) > 1) {
  warning(
    "More than one *distr.control found. The first one is used: ",
    control_candidates[1]
  )
}

control_file <- control_candidates[1]

# ------------------------------------------------------------
# 3. Rewrite the <ancil_dir>, <input_dir>, <output_dir> lines
# ------------------------------------------------------------

ensure_trailing_slash <- function(x) {
  x <- normalizePath(x, mustWork = FALSE)
  if (!grepl("/$", x)) x <- paste0(x, "/")
  x
}

ancil_dir_new  <- ensure_trailing_slash(mr_input_run_dir)
input_dir_new  <- ensure_trailing_slash(mr_input_run_dir)
output_dir_new <- ensure_trailing_slash(mr_output_run_dir)

rewrite_control_tag <- function(line, tag, value) {

  # Leave comments alone
  if (grepl("^\\s*!", line)) {
    return(line)
  }

  line_trim <- trimws(line)

  # Lines that start exactly with the tag,
  # for example: <input_dir>/path/...
  if (!startsWith(line_trim, tag)) {
    return(line)
  }

  # Split off the comment, if any
  comment <- ""

  if (grepl("!", line, fixed = TRUE)) {
    parts <- strsplit(line, "!", fixed = TRUE)[[1]]
    comment <- paste0("!", paste(parts[-1], collapse = "!"))
  }

  # Rewrite the line keeping the comment
  if (comment == "") {
    return(paste0(tag, value))
  } else {
    return(paste0(tag, value, "    ", comment))
  }
}

# <sim_start>/<sim_end> (2026-10-12): the static control has the window of
# the v1 Excel file (92 basins from 1992), which does not match the period of
# phase 2 (1998-2019). They are taken from the time axis of the totalRunoff
# just written from VIC: start = first step; end = last step.
#
# 2026-10-14: the end used to be the last step minus 1 hour (21:00 with steps
# ending at 22:00, the convention of the phase-1 control). mizuRoute only
# stops when its clock matches <sim_end> EXACTLY
# (model_setup.f90::update_time), so it went one step further, failed to
# read beyond the runoff (the "FATAL ERROR: .../get_dscalar/" at the end of
# the log) and exited without closing the outputs. With netCDF-4 nothing was
# lost (HDF5 closes the file on exit), but in classic format the last year
# was lost. With the exact end it finishes cleanly ("Finished simulation")
# and the series are identical.
nc <- nc_open(local_total_runoff)
time_vals  <- ncvar_get(nc, "time")
time_units <- ncatt_get(nc, "time", "units")$value
nc_close(nc)

if (!grepl("^hours since ", time_units)) {
  stop("Unexpected time units in ", local_total_runoff, ": ", time_units)
}

t_origin  <- as.POSIXct(sub("^hours since ", "", time_units), tz = "UTC")
sim_start <- format(t_origin + 3600 * min(time_vals), "%Y-%m-%d %H:%M:%S", tz = "UTC")
sim_end   <- format(t_origin + 3600 * max(time_vals), "%Y-%m-%d %H:%M:%S", tz = "UTC")

txt <- readLines(control_file, warn = FALSE)

txt <- vapply(
  txt,
  function(line) {
    line <- rewrite_control_tag(line, "<ancil_dir>",  ancil_dir_new)
    line <- rewrite_control_tag(line, "<input_dir>",  input_dir_new)
    line <- rewrite_control_tag(line, "<output_dir>", output_dir_new)
    line <- rewrite_control_tag(line, "<sim_start>",  sim_start)
    line <- rewrite_control_tag(line, "<sim_end>",    sim_end)
    line
  },
  character(1)
)

# mizuRoute outputs (2026-10-14). Calibration only uses DWroutedRunoff
# (04_OutletStreamflow.R), so basRunoff, instRunoff and dlayRunoff are not
# written (4 times less writing), and the format is 64bit_offset instead of
# netCDF-4/HDF5 (faster to write step by step). Same values in every reach.
# MR_FULL_OUTPUT=1 (final run) keeps the four variables in netCDF-4, as
# before.
set_control_tag <- function(txt, tag, value) {
  i <- which(startsWith(trimws(txt), tag) & !grepl("^\\s*!", txt))
  line <- paste0(tag, " ", value, "    ! set by 03_prepare_mizuroute_inputs.R")
  if (length(i) == 0) return(c(txt, line))
  txt[i] <- line
  txt
}

if (Sys.getenv("MR_FULL_OUTPUT", unset = "0") != "1") {
  for (tag in c("<basRunoff>", "<instRunoff>", "<dlayRunoff>")) {
    txt <- set_control_tag(txt, tag, "F")
  }
  txt <- set_control_tag(txt, "<netcdf_format>", "64bit_offset")
}

writeLines(txt, control_file)

# ------------------------------------------------------------
# 4. Minimal checks
# ------------------------------------------------------------

required_local_files <- c(
  file.path(mr_input_run_dir, paste0("totalRunoff_", basin_id, ".nc")),
  file.path(mr_input_run_dir, paste0("mapping_", basin_id, ".nc")),
  file.path(mr_input_run_dir, paste0("ntopo_", basin_id, ".nc")),
  file.path(mr_input_run_dir, "distr_param.default")
)

missing_required <- required_local_files[!file.exists(required_local_files)]

if (length(missing_required) > 0) {
  stop(
    "Files required by mizuRoute are missing in mizuroute_inputs:\n",
    paste(missing_required, collapse = "\n")
  )
}

txt_after <- readLines(control_file, warn = FALSE)

global_patterns <- c(
  file.path(root_dir, "07_mizuRoute", "VIC_totalRunoff", basin_id),
  file.path(root_dir, "07_mizuRoute", "mR_routedSF", basin_id)
)

bad_found <- unlist(
  lapply(global_patterns, function(p) grep(p, txt_after, fixed = TRUE, value = TRUE))
)

if (length(bad_found) > 0) {
  stop(
    "The distr.control still has problematic global paths:\n",
    paste(bad_found, collapse = "\n")
  )
}

# ------------------------------------------------------------
# 5. Summary
# ------------------------------------------------------------

summary_file <- file.path(log_dir, "prepare_mizuroute_inputs_summary.txt")

cat(
  paste0("basin_id=", basin_id, "\n"),
  paste0("run_dir=", run_dir, "\n"),
  paste0("mr_static_base_dir=", mr_static_base_dir, "\n"),
  paste0("mr_input_run_dir=", mr_input_run_dir, "\n"),
  paste0("mr_output_run_dir=", mr_output_run_dir, "\n"),
  paste0("local_total_runoff=", local_total_runoff, "\n"),
  paste0("control_file=", control_file, "\n"),
  paste0("files_copied=", files_copied, "\n"),
  paste0("ancil_dir=", ancil_dir_new, "\n"),
  paste0("input_dir=", input_dir_new, "\n"),
  paste0("output_dir=", output_dir_new, "\n"),
  sep = "",
  file = summary_file
)

message("OK: mizuRoute inputs prepared in: ", mr_input_run_dir)
message("Local control file: ", control_file)
