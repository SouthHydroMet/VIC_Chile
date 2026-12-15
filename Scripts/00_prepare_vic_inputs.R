#!/usr/bin/env Rscript

# ============================================================
# 00_prepare_vic_inputs.R
#
# Prepares the VIC inputs of one trial (one individual).
#
# Usage:
#   Rscript Scripts/00_prepare_vic_inputs.R <basin_id> <run_dir>
#
# Example:
#   Rscript Scripts/00_prepare_vic_inputs.R 4703002 \
#     08_Calibration/DE/01_Q/4703002/work/gen_0000/ind_0001
# ============================================================

args <- commandArgs(trailingOnly = TRUE)

if (length(args) != 2) {
  stop("Usage: Rscript 00_prepare_vic_inputs.R <basin_id> <run_dir>")
}

basin_id <- args[1]
run_dir  <- normalizePath(args[2], mustWork = TRUE)

root_dir <- Sys.getenv("ROOT_DIR", unset = path.expand("~/Tesis"))

# INPUT_ROOT (phase 2): root of the static VIC inputs (forcings, soil,
# vegetation). On ARC it is the copy on the local disk of the node; by
# default, ROOT_DIR.
input_root <- Sys.getenv("INPUT_ROOT", unset = root_dir)

# GLOBALS_DIR:
#   - absolute path (phase 2): folder with the Globals of THIS basin, written
#     at the start of the job by make_vic_globals.R.
#   - relative name (phase 1): static folder under ROOT_DIR, e.g.
#     04_Globals or 04_Globals_QET, with one subfolder per basin.
globals_dir_name <- Sys.getenv("GLOBALS_DIR", unset = "04_Globals")
globals_base_dir <- if (startsWith(globals_dir_name, "/")) {
  globals_dir_name
} else {
  file.path(root_dir, globals_dir_name, basin_id)
}
soil_base_dir    <- file.path(input_root, "02_SoilFiles", basin_id)
# Folder of the forcing set (VIC_FORCINGS, vic_forcings.R; 2026-12-06: 01_Forcings_VIC by default)
source(file.path(dirname(normalizePath(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE)[1]))), "vic_forcings.R"))
forcing_dir      <- file.path(input_root, vic_forcing_set()$dirname, basin_id)
vegparam_dir     <- file.path(input_root, "03_VegParams", basin_id)
snowband_file    <- file.path(input_root, "Snowbands_CL_5bands_v2.txt")
veglib_file      <- file.path(vegparam_dir, paste0("VegLib_", basin_id, ".txt"))   # VegLib of the basin (2026-10-28)

# Paths inside the trial
soil_run_dir    <- file.path(run_dir, "vic_inputs", "soil")
globals_run_dir <- file.path(run_dir, "vic_inputs", "globals")
exec_run_dir    <- file.path(run_dir, "vic_inputs", "executable")
outputs_run_dir <- file.path(run_dir, "vic_outputs")

dir.create(soil_run_dir, recursive = TRUE, showWarnings = FALSE)
dir.create(globals_run_dir, recursive = TRUE, showWarnings = FALSE)
dir.create(exec_run_dir, recursive = TRUE, showWarnings = FALSE)
dir.create(outputs_run_dir, recursive = TRUE, showWarnings = FALSE)

# ------------------------------------------------------------
# 1. Checks
# ------------------------------------------------------------

needed_dirs <- c(
  soil_base_dir,
  globals_base_dir,
  forcing_dir,
  vegparam_dir
)

missing_dirs <- needed_dirs[!dir.exists(needed_dirs)]

if (length(missing_dirs) > 0) {
  stop(
    "Required folders are missing:\n",
    paste(missing_dirs, collapse = "\n")
  )
}

needed_files <- c(snowband_file, veglib_file)
missing_files <- needed_files[!file.exists(needed_files)]

if (length(missing_files) > 0) {
  stop(
    "Required files are missing:\n",
    paste(missing_files, collapse = "\n")
  )
}

# ------------------------------------------------------------
# 2. Copy the SoilFiles
# ------------------------------------------------------------

soil_files <- list.files(
  soil_base_dir,
  pattern = "^SoilFile_.*\\.txt$",
  full.names = TRUE
)

if (length(soil_files) == 0) {
  stop("No SoilFile_*.txt found in: ", soil_base_dir)
}

file.copy(
  from = soil_files,
  to = soil_run_dir,
  overwrite = TRUE
)

# ------------------------------------------------------------
# 3. Copy the Globals
# ------------------------------------------------------------

global_files <- list.files(
  globals_base_dir,
  pattern = "^Globals_.*\\.txt$",
  full.names = TRUE
)

if (length(global_files) == 0) {
  stop("No Globals_*.txt found in: ", globals_base_dir)
}

file.copy(
  from = global_files,
  to = globals_run_dir,
  overwrite = TRUE
)

# ------------------------------------------------------------
# 4. (Removed 2026-10-12) The runVIC_*.sh of 05_Executable/<basin> used to
#    be copied here, but they were only used to know which Globals existed:
#    step 6 rewrote them completely. Now they are written directly from the
#    copied Globals, and 05_Executable is no longer a required input (its
#    absence caused exit 19 on the workstation).
# ------------------------------------------------------------

# ------------------------------------------------------------
# 5. Rewrite paths inside the copied Globals
# ------------------------------------------------------------
#
# Strategy:
# - Replace old global paths with paths local to the individual.
# - Keep forcings and vegetation read-only from the global folders.
# - Send the outputs to run_dir/vic_outputs.
# ------------------------------------------------------------

globals_copied <- list.files(
  globals_run_dir,
  pattern = "^Globals_.*\\.txt$",
  full.names = TRUE
)

rewrite_global_line <- function(line, key, new_value) {

  # Keep the comment at the end of the line, if any
  comment <- ""
  line_no_comment <- line

  if (grepl("#", line, fixed = TRUE)) {
    parts <- strsplit(line, "#", fixed = TRUE)[[1]]
    line_no_comment <- parts[1]
    comment <- paste0("#", paste(parts[-1], collapse = "#"))
  }

  # Split by spaces or tabs
  tokens <- strsplit(trimws(line_no_comment), "\\s+")[[1]]

  if (length(tokens) == 0 || tokens[1] != key) {
    return(line)
  }

  if (comment == "") {
    return(paste(key, new_value, sep = "\t"))
  } else {
    return(paste(key, new_value, comment, sep = "\t"))
  }
}

for (gf in globals_copied) {

  txt <- readLines(gf, warn = FALSE)

  # Name of the Globals file: Globals_-31.875_-70.275.txt
  global_name <- basename(gf)

  # Coordinates from the name of the Globals file
  coord <- sub("^Globals_", "", global_name)
  coord <- sub("\\.txt$", "", coord)

  # Matching soil file
  soil_file_local <- file.path(
    soil_run_dir,
    paste0("SoilFile_", coord, ".txt")
  )

  if (!file.exists(soil_file_local)) {
    stop("Expected local soil file does not exist: ", soil_file_local)
  }

  # Rewrite specific lines
  txt <- vapply(
    txt,
    function(line) {
      line <- rewrite_global_line(line, "SOIL", soil_file_local)
      line <- rewrite_global_line(line, "RESULT_DIR", paste0(outputs_run_dir, "/"))
      line
    },
    character(1)
  )

  writeLines(txt, gf)
}

# ------------------------------------------------------------
# 6. One runVIC_<lat>_<lon>.sh per local Globals file of the individual
# ------------------------------------------------------------

vic_exe <- Sys.getenv(
  "VIC_EXE",
  unset = file.path(root_dir, "vicNl")
)

vic_exe <- normalizePath(vic_exe, mustWork = TRUE)

for (gf in globals_copied) {

  coord <- sub("\\.txt$", "", sub("^Globals_", "", basename(gf)))
  rf <- file.path(exec_run_dir, paste0("runVIC_", coord, ".sh"))

  writeLines(
    c("#!/bin/bash", paste(shQuote(vic_exe), "-g", shQuote(gf))),
    rf
  )
  Sys.chmod(rf, mode = "0755")
}

# ------------------------------------------------------------
# 7. Local commandLines file
# ------------------------------------------------------------

command_lines_file <- file.path(exec_run_dir, paste0("commandLines_", basin_id, ".txt"))

runvic_local <- list.files(
  exec_run_dir,
  pattern = "^runVIC_.*\\.sh$",
  full.names = TRUE
)

writeLines(
  runvic_local,
  con = command_lines_file
)

# ------------------------------------------------------------
# 8. Summary
# ------------------------------------------------------------

summary_file <- file.path(run_dir, "log", "prepare_vic_inputs_summary.txt")

cat(
  paste0("basin_id=", basin_id, "\n"),
  paste0("run_dir=", run_dir, "\n"),
  paste0("root_dir=", root_dir, "\n"),
  paste0("vic_exe=", vic_exe, "\n"),
  paste0("soil_files_copied=", length(soil_files), "\n"),
  paste0("globals_copied=", length(global_files), "\n"),
  paste0("globals_base_dir=", globals_base_dir, "\n"),
  paste0("input_root=", input_root, "\n"),
  paste0("soil_run_dir=", soil_run_dir, "\n"),
  paste0("globals_run_dir=", globals_run_dir, "\n"),
  paste0("exec_run_dir=", exec_run_dir, "\n"),
  paste0("outputs_run_dir=", outputs_run_dir, "\n"),
  file = summary_file
)

message("OK: VIC inputs prepared in: ", run_dir)
