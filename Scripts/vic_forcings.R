# ============================================================
# vic_forcings.R -- set of VIC forcings used by the pipeline (variable VIC_FORCINGS, 2026-12-06)
#
# Single source of the folder, the declaration of the columns (FORCE_TYPE) and the period of each set. Loaded by
# make_vic_globals.R, 00_prepare_vic_inputs.R and tests/verify_phase2_setup.R; the .sh scripts ask for the folder with
#   Rscript Scripts/vic_forcings.R dirname
# (hpc/common/prepare_basin_job.sh, hpc/common/check_inputs.sh).
#
#   vic_chile (default since 2026-12-06, decision of the user: consistent forcings for the 120 basins)
#     01_Forcings_VIC/<b>/data_<lat>_<lon>, written by Scripts/write_vic_forcings.R of Build_Forcings (trapezoid
#     method) from the hourly product of Build_Forcings (CR2MET + ERA5). 3-h blocks [T, T + 3 h) in local time
#     UTC-4, from 1981-01-01 01 h to 2021-12-30 22 h (119 792 lines). Columns: PREC (mm in the block), AIR_TEMP
#     (degC), QAIR (kg/kg), PRESSURE (kPa), SHORTWAVE and LONGWAVE (W/m2), WIND (m/s). Original on ARC:
#     /work/comphyd_lab/users/rui.wang5/Forcings_VIC (MD5SUMS there; checked by check_vic_forcings.R, RESULT: PASS).
#   group
#     01_Forcings/<b>/data_<lat>_<lon>: the research group's (Kathy/VIC/<b>/Data-Forcings), with the NA of the
#     shortwave filled and the longwave recomputed (not used by the calibration of the thesis and not distributed);
#     from 1981-01-01 01 h to 2020-04-30 22 h (114 920 lines). Columns according to
#     VIC_FORCE_TYPES: corrected (default; 2026-10-30) PREC WIND REL_HUMID SHORTWAVE LONGWAVE AIR_TEMP SKIP, or group,
#     the group's original declaration (PRESSURE in column 3 and RH as a fraction as REL_HUMID), to reproduce their runs.
#
# Both start at FORCEYEAR/MONTH/DAY 1981-01-01 and FORCEHOUR 01, with STARTHOUR 01 and off_gmt -4 in the soil (bug #18).
# VIC_FORCINGS_FIRST and VIC_FORCINGS_LAST ("YYYY-MM-DD HH:MM", local time; 2026-12-14) declare a shorter copy of a set
# (the calibration example, example_calibration/, keeps 2002-2006 of one basin): the first record at 01 h of a day,
# the last one a whole number of 3-h steps later. Unset (the default), the full set; make_vic_globals.R writes
# FORCEYEAR/MONTH/DAY/HOUR from the first record.
# check_forcing_file() checks the first line of a file (7 columns and the ranges that tell one set from the other)
# and, if asked, its number of lines: it catches a Globals file that points to the wrong folder or files of another
# format, which VIC would read without warning.
# ============================================================

vic_forcing_set <- function(name = Sys.getenv("VIC_FORCINGS", unset = "vic_chile"),
                            types_mode = Sys.getenv("VIC_FORCE_TYPES", unset = "")) {
  first <- as.POSIXct(Sys.getenv("VIC_FORCINGS_FIRST", "1981-01-01 01:00"), tz = "UTC")
  if (is.na(first) || format(first, "%H:%M") != "01:00")
    stop("VIC_FORCINGS_FIRST (", Sys.getenv("VIC_FORCINGS_FIRST"), ") must be at 01 h of a day (YYYY-MM-DD 01:00)")
  s <- switch(name,
    vic_chile = {
      if (nzchar(types_mode)) stop("VIC_FORCE_TYPES (", types_mode, ") is only valid with VIC_FORCINGS=group")
      list(dirname = "01_Forcings_VIC", last = as.POSIXct("2021-12-30 22:00", tz = "UTC"),
           force_types = c("PREC", "AIR_TEMP", "QAIR", "PRESSURE", "SHORTWAVE", "LONGWAVE", "WIND"))
    },
    group = list(dirname = "01_Forcings", last = as.POSIXct("2020-04-30 22:00", tz = "UTC"),
                 force_types = switch(if (nzchar(types_mode)) types_mode else "corrected",
                   corrected = c("PREC", "WIND", "REL_HUMID", "SHORTWAVE", "LONGWAVE", "AIR_TEMP", "SKIP"),
                   group     = c("PREC", "WIND", "PRESSURE", "SHORTWAVE", "LONGWAVE", "AIR_TEMP", "REL_HUMID"),
                   stop("VIC_FORCE_TYPES must be corrected or group"))),
    stop("VIC_FORCINGS must be vic_chile or group (it is '", name, "')"))
  if (nzchar(Sys.getenv("VIC_FORCINGS_LAST"))) s$last <- as.POSIXct(Sys.getenv("VIC_FORCINGS_LAST"), tz = "UTC")
  dh <- as.numeric(difftime(s$last, first, units = "hours"))
  if (is.na(dh) || dh <= 0) stop("VIC_FORCINGS_LAST (", format(s$last), ") must be after ", format(first))
  if (dh %% 3 != 0) stop("VIC_FORCINGS_LAST (", format(s$last), ") must be a whole number of 3-h steps after ", format(first))
  c(list(name = name, first = first,
         n_lines = as.integer(round(as.numeric(difftime(s$last, first, units = "hours")) / 3)) + 1L), s)
}

# First line: 7 numeric columns and, depending on the set,
#   vic_chile: QAIR (col. 3) in [0, 0.05) kg/kg and PRESSURE (col. 4) in (40, 110) kPa;
#   group:     RH in % (col. 3) in [0, 100] and equal to 100 times the RH as a fraction (col. 7), +-1.
# With count_lines = TRUE, also the number of lines of the set (reads the whole file, ~0.1 s).
check_forcing_file <- function(f, set, count_lines = FALSE) {
  if (!file.exists(f)) stop("The forcing does not exist: ", f)
  x <- suppressWarnings(as.numeric(strsplit(trimws(readLines(f, n = 1)), "[[:space:]]+")[[1]]))
  if (length(x) != 7 || anyNA(x)) stop("The first line of ", f, " does not have 7 numeric columns")
  ok <- if (set$name == "vic_chile") x[3] >= 0 && x[3] < 0.05 && x[4] > 40 && x[4] < 110
        else x[3] >= 0 && x[3] <= 100 && abs(x[3] / 100 - x[7]) <= 0.01
  if (!ok) stop("The first line of ", f, " does not have the format of VIC_FORCINGS=", set$name, ": ",
                paste(x, collapse = " "), if (set$name == "vic_chile") " (col. 3 QAIR in kg/kg, col. 4 PRESSURE in kPa)"
                else " (col. 3 RH in %, col. 7 RH as a fraction)")
  if (count_lines) {
    n <- length(readLines(f))
    if (n != set$n_lines) stop(f, ": ", n, " lines; VIC_FORCINGS=", set$name, " has ", set$n_lines,
                               " (", format(set$first, "%Y-%m-%d %H h"), " to ", format(set$last, "%Y-%m-%d %H h"), ")")
  }
  invisible(TRUE)
}

# From the command line: Rscript Scripts/vic_forcings.R dirname  -> folder of the set (for the .sh scripts)
if (sys.nframe() == 0L) {
  a <- commandArgs(trailingOnly = TRUE)
  if (length(a) != 1 || a != "dirname") stop("Usage: Rscript vic_forcings.R dirname")
  cat(vic_forcing_set()$dirname, "\n", sep = "")
}
