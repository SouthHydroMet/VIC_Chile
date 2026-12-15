#!/usr/bin/env Rscript

# ============================================================
# make_vic_globals.R
#
# Writes the VIC Globals_<lat>_<lon>.txt files of ONE basin, one per HRU, in
# an output folder. Replaces (phase 2, 2026-10-12) the static Globals of
# 04_Globals*/ written by the phase-1 Globals writer: it runs at the start of
# every job, on the machine where VIC will run, so the literal paths left
# inside (FORCING1, VEGPARAM, VEGLIB, SNOW_BAND) always point to where the
# inputs really are (bug #2, docs/known_issues.md).
# SOIL and RESULT_DIR are rewritten by 00_prepare_vic_inputs.R in every trial.
#
# Same content as the phase-1 writer (template Scripts/metaGlobal_calibration.csv
# + the same settings), except the final block of snow parameters:
#   - MAX_SNOW_TEMP/MIN_RAIN_TEMP with the VIC defaults (0.5/-0.5); in the
#     calibration 01_Update_VIC_Parameters.R always rewrites them.
#   - Snow albedo with the VIC defaults (0.85, 0.94, 0.58, 0.82, 0.46):
#     VIC_4.1.2.g.mod reads them from the Globals file, and ACCUM_B/THAW_B are
#     not calibrated. The phase-1 writer used 0.98/0.79/0.165/0.275/0.183,
#     which would no longer be harmless with a VIC that reads them.
#   - LIQUID_WATER_CAPACITY, LAI_SNOW_MULTIPLIER and MIN_INTERCEPTION_STORAGE
#     explicit with the VIC defaults (0.035, 0.0005, 0.005), as in the
#     Globals file of the research group (Globals_4703002_1.txt);
#     VIC_4.1.2.g.mod reads them and they are not calibrated (2026-10-20;
#     leaving them out gives identical outputs).
#   - LAI_SRC LAI_FROM_VEGPARAM (4.1.2 spelling, see below).
#   - Forcings (2026-12-06): by default those of GitHub/VIC_Chile (01_Forcings_VIC/<b>,
#     PREC AIR_TEMP QAIR PRESSURE SHORTWAVE LONGWAVE WIND); VIC_FORCINGS=group uses the
#     group's corrected forcings (01_Forcings/<b>; since 2026-10-30 with column 3, RH in %,
#     as REL_HUMID and column 7 as SKIP, without PRESSURE). Folder, columns and period of each
#     set: vic_forcings.R. Before writing, it checks the format of every file and that it
#     covers the period.
#   - WIND_H 10 (2026-11-30; 20 before, the group's value): the wind of the new forcings
#     is that of ERA5 at ~10 m. In VIC 4.1.2.g it changes no output; see below.
# Since 2026-10-20 the VIC of the thesis is VIC_4.1.2.g.mod; before, VIC 4.2.d.
#
# Usage:
#   Rscript Scripts/make_vic_globals.R <basin_id> <out_dir>
#
# Environment variables:
#   ROOT_DIR      root of the project (default: parent folder of Scripts)
#   INPUT_ROOT    where the forcings (01_Forcings_VIC or 01_Forcings), 02_SoilFiles, 03_VegParams (with the
#                 VegLib_<b>.txt of the basin) and Snowbands_CL_5bands_v2.txt are (default ROOT_DIR;
#                 on ARC, the copy on the local disk of the node)
#   PERIODS_FILE  Excel file of periods (default ROOT_DIR/Basin_dates_to_run_v2.xlsx)
#   PERIOD_NAME   period of the Excel file that is simulated (default "mod")
#   OUTVARS       output variables, separated by commas
#                 (default OUT_RUNOFF,OUT_BASEFLOW)
#   VIC_LAI_SRC   LAI_FROM_VEGPARAM (default: MODIS LAI of the VegParam) or
#                 LAI_FROM_VEGLIB (generic LAI of VegLib.txt)
#   VIC_FORCINGS  vic_chile (default) or group (vic_forcings.R)
#   VIC_FORCE_TYPES  only with VIC_FORCINGS=group: corrected (default) or group (the
#                 group's declaration of the forcings, to reproduce their runs)
# ============================================================

args <- commandArgs(trailingOnly = TRUE)

if (length(args) != 2) {
  cat("Usage: Rscript make_vic_globals.R <basin_id> <out_dir>\n")
  quit(status = 1)
}

basin_id <- args[1]
out_dir  <- args[2]

script_dir <- dirname(normalizePath(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE)[1])))
root_dir   <- Sys.getenv("ROOT_DIR", unset = dirname(script_dir))
input_root <- Sys.getenv("INPUT_ROOT", unset = root_dir)
periods_file <- Sys.getenv("PERIODS_FILE", unset = file.path(root_dir, "Basin_dates_to_run_v2.xlsx"))
period_name  <- Sys.getenv("PERIOD_NAME", unset = "mod")
outvars <- trimws(strsplit(Sys.getenv("OUTVARS", unset = "OUT_RUNOFF,OUT_BASEFLOW"), ",")[[1]])
outvars <- outvars[nzchar(outvars)]

source(file.path(script_dir, "calibration_common.R"))
source(file.path(script_dir, "vic_forcings.R"))
forc_set <- vic_forcing_set()

# ------------------------------------------------------------
# 1. Paths and inputs of the basin
# ------------------------------------------------------------

soil_dir    <- file.path(input_root, "02_SoilFiles", basin_id)
veg_dir     <- file.path(input_root, "03_VegParams", basin_id)
forcing_dir <- file.path(input_root, forc_set$dirname, basin_id)
# VegLib of the basin (2026-10-28): the group's (Kathy/VIC/<b>/VegLib.txt),
# copied by VegParams.R; before, every basin used the common VegLib.txt, which
# is that of 4703002. Since 2026-12-05 with the default rarc and rmin (fix_veglib.R).
veglib      <- file.path(veg_dir, paste0("VegLib_", basin_id, ".txt"))
snowband    <- file.path(input_root, "Snowbands_CL_5bands_v2.txt")
n_snow_bands <- 5

for (p in c(soil_dir, veg_dir, forcing_dir)) if (!dir.exists(p)) stop("Does not exist: ", p)
if (!file.exists(veglib)) stop("The VegLib of the basin is missing: ", veglib, " (Scripts/VegParams.R copies it from Kathy/VIC/", basin_id, "/VegLib.txt)")
# Default rarc and rmin (2026-12-05, fix_veglib.R and veglib_defaults.R): the group's
# came calibrated with the ranges swapped. If the VegLib does not have them (e.g. one
# copied again from Kathy/ with VegParams.R, an old inputs bundle or, in the future,
# calibrated rarc/rmin) it only warns: it does not stop (decision of the user, 2026-12-06).
source(file.path(script_dir, "veglib_defaults.R"))
vchk <- check_veglib_defaults(veglib)
if (!vchk$ok) message("WARN: the VegLib does not have the default rarc/rmin of fix_veglib.R (", vchk$msg, "): ", veglib)
if (!file.exists(snowband)) stop("Does not exist: ", snowband)

soil_files <- sort(list.files(soil_dir, pattern = "^SoilFile_.*\\.txt$"))
if (length(soil_files) == 0) stop("No SoilFile_*.txt in ", soil_dir)
coords <- sub("\\.txt$", "", sub("^SoilFile_", "", soil_files))

period <- get_basin_period(periods_file, basin_id, period_name)
# The simulated period (STARTHOUR 01 of the first day to 22 h of the last one) must be within the forcings
sim <- as.POSIXct(paste(c(format(period$start_date), format(period$end_date)), c("01:00", "22:00")), tz = "UTC")
if (sim[1] < forc_set$first || sim[2] > forc_set$last)
  stop(sprintf("The period %s to %s is not within the forcings %s (%s to %s)", period$start_date, period$end_date,
               forc_set$name, format(forc_set$first, "%Y-%m-%d %H h"), format(forc_set$last, "%Y-%m-%d %H h")))

# ------------------------------------------------------------
# 2. Common template (the same as in phase 1)
# ------------------------------------------------------------

tpl <- read.csv(file.path(script_dir, "metaGlobal_calibration.csv"),
                colClasses = "character", check.names = FALSE)[, c("Type", "Parameter", "Value", "Comment")]
tpl$Comment[is.na(tpl$Comment) | tpl$Comment %in% c("", "NA")] <- NA

set_value <- function(df, param, value) {
  hit <- df$Parameter == param
  if (sum(hit) != 1) stop("The template has no single row for ", param)
  df$Value[hit] <- value
  df
}

tpl <- set_value(tpl, "STARTYEAR",  format(period$start_date, "%Y"))
tpl <- set_value(tpl, "STARTMONTH", format(period$start_date, "%m"))
tpl <- set_value(tpl, "STARTDAY",   format(period$start_date, "%d"))
tpl <- set_value(tpl, "STARTHOUR",  "01")
tpl <- set_value(tpl, "ENDYEAR",    format(period$end_date, "%Y"))
tpl <- set_value(tpl, "ENDMONTH",   format(period$end_date, "%m"))
tpl <- set_value(tpl, "ENDDAY",     format(period$end_date, "%d"))
# First record of the forcings (vic_forcings.R; 1981-01-01 01 h unless VIC_FORCINGS_FIRST, 2026-12-14)
tpl <- set_value(tpl, "FORCEYEAR",  format(forc_set$first, "%Y"))
tpl <- set_value(tpl, "FORCEMONTH", format(forc_set$first, "%m"))
tpl <- set_value(tpl, "FORCEDAY",   format(forc_set$first, "%d"))
tpl <- set_value(tpl, "FORCEHOUR",  format(forc_set$first, "%H"))
# WIND_H (2026-11-30): 10 m, the height of the ERA5 wind (lowest model level,
# ~10 m; decision of the user: change the Globals file and not the forcing). Before,
# 20, the group's value. In VIC 4.1.2.g the WIND_H of the Globals file only enters the
# precipitation correction (CORRPREC) and the lakes, which are not used (and solve_snow,
# which receives it without using it): it changes no output. The
# height VIC uses for the aerodynamic resistance is the wind_h of the VegLib of each
# class (full_energy.c): 10 m in the low classes, 25 m in the forests (above the
# canopy), and a fixed 10 m over bare soil (ref_veg_wind_h of global.h).
tpl <- set_value(tpl, "WIND_H",     "10")
tpl <- set_value(tpl, "OUT_STEP",   "3")
tpl <- set_value(tpl, "VEGLIB",     veglib)
tpl <- set_value(tpl, "SNOW_BAND",  paste(n_snow_bands, snowband))
tpl <- set_value(tpl, "FORCING1",   paste0(forcing_dir, "/data_"))
tpl <- set_value(tpl, "OUTFILE",    paste("fluxes", length(outvars)))
# VIC 4.1.2.g only recognizes LAI_FROM_VEGPARAM: with the FROM_VEGPARAM of the
# template (4.2 spelling, and that of the group's Globals file, Globals_4703002_1.txt)
# it reads the LAI of VegLib.txt without warning. VIC 4.2 accepts both forms.
# VIC_LAI_SRC=LAI_FROM_VEGLIB reproduces what that Globals file did in practice
# (generic LAI per class, ~1.6 times that of MODIS on average).
lai_src <- Sys.getenv("VIC_LAI_SRC", unset = "LAI_FROM_VEGPARAM")
if (!lai_src %in% c("LAI_FROM_VEGPARAM", "LAI_FROM_VEGLIB")) stop("VIC_LAI_SRC must be LAI_FROM_VEGPARAM or LAI_FROM_VEGLIB")
tpl <- set_value(tpl, "LAI_SRC",    lai_src)
tpl$Comment[tpl$Parameter == "LAI_SRC"] <- "# LAI_FROM_VEGPARAM = read LAI from veg param file, LAI_FROM_VEGLIB = read LAI from veg library file"

# Columns of the forcings (vic_forcings.R).
# - vic_chile (2026-12-06): PREC AIR_TEMP QAIR PRESSURE SHORTWAVE LONGWAVE WIND. With QAIR and
#   PRESSURE, VIC computes vp = QAIR * PRESSURE / 0.62196 (capped at saturation,
#   initialize_atmos.c) and does not estimate the pressure from the elevation.
# - group (2026-10-30): the files have PREC, WIND, RH in %, SW, LW, AIR_TEMP and RH as a
#   fraction; they have no pressure. VIC 4.1.2.g (and 4.2.d) computes vp = REL_HUMID * svp(T) / 100
#   (initialize_atmos.c:794), that is, it expects RH in %: column 3 goes as REL_HUMID, column 7
#   is skipped and, without PRESSURE, VIC computes the pressure from the elevation. The template
#   (the group's) declared column 3 as PRESSURE and column 7 (fraction) as REL_HUMID: pressure =
#   RH in kPa and vp 100 times smaller. VIC_FORCE_TYPES=group reproduces it.
force_types <- forc_set$force_types
if (sum(tpl$Parameter == "FORCE_TYPE") != length(force_types)) stop("The template does not have ", length(force_types), " FORCE_TYPE")
tpl$Value[tpl$Parameter == "FORCE_TYPE"] <- force_types
tpl$Comment[tpl$Parameter == "FORCE_TYPE"] <- NA                    # VIC reads what follows the type as SIGNED/multiplier

snow_params <- c(
  MAX_SNOW_TEMP    = 0.5,
  MIN_RAIN_TEMP    = -0.5,
  # Explicit as in the group's Globals file; they are the VIC defaults (not calibrated)
  LIQUID_WATER_CAPACITY    = 0.035,
  LAI_SNOW_MULTIPLIER      = 0.0005,
  MIN_INTERCEPTION_STORAGE = 0.005,
  NEW_SNOW_ALB     = 0.85,
  SNOW_ALB_ACCUM_A = 0.94,
  SNOW_ALB_ACCUM_B = 0.58,
  SNOW_ALB_THAW_A  = 0.82,
  SNOW_ALB_THAW_B  = 0.46
)

sep_line <- strrep("#", 71)

format_rows <- function(df) {
  ifelse(is.na(df$Comment),
         paste0(df$Parameter, "\t", df$Value),
         paste0(df$Parameter, "\t", df$Value, "\t", df$Comment))
}

# ------------------------------------------------------------
# 3. One Globals file per HRU
# ------------------------------------------------------------

dir.create(out_dir, recursive = TRUE, showWarnings = FALSE)
old <- list.files(out_dir, pattern = "^Globals_.*\\.txt$", full.names = TRUE)
if (length(old) > 0) file.remove(old)

for (xy in coords) {

  soil_path <- file.path(soil_dir, paste0("SoilFile_", xy, ".txt"))
  veg_path  <- file.path(veg_dir, paste0("VegParam_", xy, ".txt"))
  forc_path <- file.path(forcing_dir, paste0("data_", xy))

  if (!file.exists(veg_path))  stop("The vegparam does not exist: ", veg_path)
  if (!file.exists(forc_path)) stop("The forcing does not exist: ", forc_path)
  check_forcing_file(forc_path, forc_set, count_lines = xy == coords[1])   # format; lines in the first HRU

  g <- tpl
  g <- set_value(g, "SOIL", soil_path)
  g <- set_value(g, "VEGPARAM", veg_path)
  g <- set_value(g, "RESULT_DIR", paste0(out_dir, "/"))

  section <- function(type, banner) {
    c(sep_line, paste0("# ", banner), sep_line, format_rows(g[g$Type == type, ]), "")
  }

  lines <- c(
    sep_line, paste0("# VIC 4.1.2.g.mod -- basin ", basin_id, ", HRU ", xy,
                     " (written by make_vic_globals.R)"), sep_line, "",
    section("Simulation", "Simulation Parameters"),
    section("Forcing", "Forcing Files"),
    section("Land Surface", "Land Surface Parameters"),
    section("Output", "Output Files and Parameters"),
    paste0("OUTFILE\t", g$Value[g$Parameter == "OUTFILE"]),
    paste0("OUTVAR\t", outvars),
    "",
    sep_line, "# Snow Parameters (read by VIC_4.1.2.g.mod from the Globals file)", sep_line,
    sprintf("%-20s %s", names(snow_params), format(snow_params, nsmall = 2, trim = TRUE)),
    ""
  )

  writeLines(lines, file.path(out_dir, paste0("Globals_", xy, ".txt")))
}

cat(sprintf("OK %s: %d Globals in %s | period %s to %s | forcings %s | OUTVARS %s\n",
            basin_id, length(coords), out_dir, period$start_date, period$end_date, forc_set$name,
            paste(outvars, collapse = ",")))
