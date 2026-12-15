#!/usr/bin/env Rscript
# ============================================================
# make_calibration_example.R -- builds example_calibration/data/: the inputs of ONE small basin and a short period, so
# that anyone can run the calibration pipeline end to end (VIC by cell, mizuRoute, metrics, genetic algorithm, final
# run) without the 2 GB of data and the 40 GB of forcings (2026-12-14, requested by the user for the public repository).
#
# Basin 12586001 (Magallanes): 6 VIC cells, VIC load VB = 45 (the second smallest of the 120; make_ga_manifest.R), a
# mizuRoute network of 7 reaches, observed streamflow on 100 % of the days of water years 2001-2006 and MOD16 ET over
# the whole basin. Period: forcings from 2001-01-01 01 h to 2006-12-31 22 h (local time UTC-4), simulation 2001-04-01
# to 2006-03-31 with the same structure as the thesis (periods_example.csv, water years starting on 1 April):
#   warm-up 2001-04 to 2002-03 | eval1 2002-04 to 2003-03 | calibration 2003-04 to 2005-03 | eval2 2005-04 to 2006-03
#
# Inputs (repository root, the layout of the data release: Scripts/config/data_release_README.md):
#   01_Forcings_VIC/<b>/data_<lat>_<lon> (full forcings, 1981-01-01 01 h to 2021-12-30 22 h), 02_SoilFiles/<b>/,
#   03_VegParams/<b>/ (VegParam_* and VegLib_<b>.txt), Snowbands_CL_5bands_v2.txt, 07_mizuRoute/mR_nc_inputs/<b>/
#   (the 4 files a calibration job copies: hpc/common/prepare_basin_job.sh) and 08_Calibration/common/<b>/.
# Outputs (example_calibration/data/, ~3 MB):
#   01_Forcings_VIC/<b>/data_<lat>_<lon>.xz   the lines of FIRST..LAST of each forcing file, xz-compressed
#   forcings_md5.txt                          md5 of each decompressed file (run_example.R checks it)
#   02_SoilFiles/, 03_VegParams/, 07_mizuRoute/   copies of the files of the basin
#   Snowbands_CL_5bands_v2.txt                the rows of the 6 cells
#   08_Calibration/common/<b>/                PC1, depth to bedrock, pixel list; Q and 8-day ET cut to the forcing years
#   periods_example.csv                       the periods above (columns of Basin_dates_to_run_v2.xlsx)
#   SOURCES.txt                               md5 of every source file used, and the md5 of this script
# Checks: the forcing file has the full number of lines (vic_forcings.R) and the cut is read back identical; every
# copied file is compared with its source; the forcings and soil files are the same cells (2 of the 6 have no
# elevation bands, as in the full data).
# Usage (from the repository root, with the data release extracted there):
#   Rscript Scripts/make_calibration_example.R
# Then example_calibration/run_example.R runs it; UPDATE_EXPECTED=1 rewrites example_calibration/expected/.
# Revert: delete example_calibration/data/ (it is built only from the data release).
# ============================================================

suppressPackageStartupMessages({ library(tools) })
ROOT <- local({
  a <- grep("^--file=", commandArgs(FALSE), value = TRUE)
  if (length(a)) normalizePath(file.path(dirname(sub("^--file=", "", a[1])), "..")) else getwd()
})
BASIN <- "12586001"
FIRST <- as.POSIXct("2001-01-01 01:00", tz = "UTC")      # first record kept (must be at 01 h)
LAST  <- as.POSIXct("2006-12-31 22:00", tz = "UTC")      # last record kept
OUT   <- file.path(ROOT, "example_calibration", "data")

source(file.path(ROOT, "Scripts", "vic_forcings.R"))
full <- vic_forcing_set("vic_chile")                     # the full set: its first record and number of lines
stopifnot(format(FIRST, "%H") == "01", FIRST >= full$first, LAST <= full$last)
i0 <- as.integer(round(as.numeric(difftime(FIRST, full$first, units = "hours")) / 3)) + 1L
i1 <- as.integer(round(as.numeric(difftime(LAST,  full$first, units = "hours")) / 3)) + 1L

if (dir.exists(OUT)) unlink(OUT, recursive = TRUE)
dir.create(OUT, recursive = TRUE)
src_md5 <- character(0)
copy_one <- function(from, to_rel) {
  to <- file.path(OUT, to_rel); dir.create(dirname(to), recursive = TRUE, showWarnings = FALSE)
  if (!file.copy(from, to)) stop("Could not copy ", from)
  if (md5sum(from) != md5sum(to)) stop("Copy differs from its source: ", to_rel)
  src_md5[to_rel] <<- unname(md5sum(from))
}

# 1. Forcings: the lines of FIRST..LAST of each file, xz-compressed and read back
fdir <- file.path(ROOT, full$dirname, BASIN)
ffiles <- sort(list.files(fdir, pattern = "^data_"))
if (!length(ffiles)) stop("No forcings in ", fdir, " (extract forcings/", BASIN, ".tar.gz of the data release)")
fmd5 <- character(0)
for (f in ffiles) {
  x <- readLines(file.path(fdir, f))
  if (length(x) != full$n_lines) stop(f, ": ", length(x), " lines, expected ", full$n_lines)
  cut <- x[i0:i1]
  rel <- file.path("01_Forcings_VIC", BASIN, paste0(f, ".xz"))
  dir.create(dirname(file.path(OUT, rel)), recursive = TRUE, showWarnings = FALSE)
  con <- xzfile(file.path(OUT, rel), "w", compression = 9); writeLines(cut, con); close(con)
  back <- readLines(xzfile(file.path(OUT, rel)))
  if (!identical(back, cut)) stop("The compressed forcing does not read back identical: ", rel)
  tmp <- tempfile(); writeLines(cut, tmp); fmd5[f] <- unname(md5sum(tmp)); unlink(tmp)
  src_md5[rel] <- unname(md5sum(file.path(fdir, f)))
}
writeLines(sprintf("%s  %s/%s", fmd5, BASIN, names(fmd5)), file.path(OUT, "forcings_md5.txt"))

# 2. Soil, vegetation and library of the basin
soil <- sort(list.files(file.path(ROOT, "02_SoilFiles", BASIN), "^SoilFile_.*\\.txt$", full.names = TRUE))
veg  <- sort(list.files(file.path(ROOT, "03_VegParams", BASIN), "^(VegParam_.*|VegLib_.*)\\.txt$", full.names = TRUE))
for (f in soil) copy_one(f, file.path("02_SoilFiles", BASIN, basename(f)))
for (f in veg)  copy_one(f, file.path("03_VegParams", BASIN, basename(f)))
coords <- sub("\\.txt$", "", sub("^SoilFile_", "", basename(soil)))
if (!setequal(paste0("data_", coords), ffiles)) stop("Soil files and forcings are not the same cells")
grid <- vapply(soil, function(x) scan(x, nmax = 2, quiet = TRUE)[2], 0)

# 3. Elevation bands of the cells (rows of Snowbands_CL_5bands_v2.txt, unchanged)
sbf <- file.path(ROOT, "Snowbands_CL_5bands_v2.txt"); sb <- readLines(sbf)
keep <- sb[as.numeric(sub("^\\s*([0-9]+).*", "\\1", sb)) %in% grid]
# A cell without a row runs with one band (VIC 4.1.2 read_snowband.c warns and goes on): 2410 of the 7035 basin cells
# have none (docs/known_issues.md), 2 of the 6 of this basin
n_nb <- length(grid) - length(keep); if (n_nb < 0) stop("Snowbands: repeated rows for the cells of ", BASIN)
writeLines(keep, file.path(OUT, "Snowbands_CL_5bands_v2.txt")); src_md5["Snowbands_CL_5bands_v2.txt"] <- unname(md5sum(sbf))

# 4. mizuRoute: the files a calibration job uses
mr <- file.path(ROOT, "07_mizuRoute", "mR_nc_inputs", BASIN)
for (f in c(paste0(BASIN, "_distr.control"), "distr_param.default", paste0("mapping_", BASIN, ".nc"), paste0("ntopo_", BASIN, ".nc")))
  copy_one(file.path(mr, f), file.path("07_mizuRoute", "mR_nc_inputs", BASIN, f))

# 5. Observations: Q and 8-day ET cut to the years of the forcings; the rest as they are
cm <- file.path(ROOT, "08_Calibration", "common", BASIN); cm_out <- file.path("08_Calibration", "common", BASIN)
for (f in c("PC1.csv", paste0("bedrock_", BASIN, ".csv"), paste0("pixel_", BASIN, ".csv"))) copy_one(file.path(cm, f), file.path(cm_out, f))
cut_dates <- function(f, col) {
  d <- read.csv(file.path(cm, f), check.names = FALSE, colClasses = "character")
  t <- as.Date(d[[col]]); d <- d[t >= as.Date(FIRST) & t <= as.Date(LAST), ]
  dir.create(file.path(OUT, cm_out), recursive = TRUE, showWarnings = FALSE)
  write.csv(d, file.path(OUT, cm_out, f), row.names = FALSE, quote = FALSE)
  src_md5[file.path(cm_out, f)] <<- unname(md5sum(file.path(cm, f)))
  nrow(d)
}
nq  <- cut_dates(paste0("obs_basin_daily_", BASIN, ".csv"), "Date")
net <- cut_dates(paste0("et_pixel_8day_", BASIN, ".csv"), "date")

# 6. Periods (year only = water year from 1 April: calibration_common.R)
per <- data.frame(BNA = as.integer(BASIN), ti_calib = 2003, tf_calib = 2005, ti_eval = 2002, tf_eval = 2003,
                  ti_eval2 = 2005, tf_eval2 = 2006, ti_mod = 2001, tf_mod = 2006, years_calib = 2, years_eval = 2,
                  porc_calib = 0.5, Run = 1)
write.csv(per, file.path(OUT, "periods_example.csv"), row.names = FALSE, quote = FALSE)

# 7. Record of the sources
writeLines(c(sprintf("# make_calibration_example.R (md5 %s), %s, basin %s, forcings %s to %s",
                     unname(md5sum(file.path(ROOT, "Scripts", "make_calibration_example.R"))), format(Sys.Date()),
                     BASIN, format(FIRST, "%Y-%m-%d %H:%M"), format(LAST, "%Y-%m-%d %H:%M")),
             "# <md5 of the source file>  <file of example_calibration/data built from it>",
             sprintf("%s  %s", src_md5, names(src_md5))), file.path(OUT, "SOURCES.txt"))

sz <- sum(file.size(list.files(OUT, recursive = TRUE, full.names = TRUE)))
cat(sprintf("example_calibration/data: %d files, %.1f MB | %d cells (%d without bands), %d forcing records each (lines %d-%d of the full files) | Q %d days, ET %d rows\n",
            length(list.files(OUT, recursive = TRUE)), sz / 1e6, length(ffiles), n_nb, i1 - i0 + 1L, i0, i1, nq, net))
