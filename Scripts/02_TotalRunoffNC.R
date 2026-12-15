#!/usr/bin/env Rscript

# ============================================================
# 02_TotalRunoffNC.R
#
# Writes totalRunoff_<basin_id>.nc for one trial (one individual).
#
# Usage:
#   Rscript Scripts/02_TotalRunoffNC.R <basin_id> <run_dir> <dTime>
#
# Example:
#   Rscript Scripts/02_TotalRunoffNC.R 4703002 \
#     08_Calibration/DE/01_Q/4703002/work/gen_0000/ind_0001 \
#     10800
#
# dTime must be in seconds:
#   daily    = 86400
#   3-hourly = 10800
# ============================================================

# Specific packages instead of tidyverse (ARC does not have it installed).
suppressPackageStartupMessages({
  library(readr)
  library(dplyr)
  library(ncdf4)
  library(lubridate)
})

args <- commandArgs(trailingOnly = TRUE)

if (length(args) != 3) {
  cat("02_TotalRunoffNC.R expected 3 arguments: <basin_id> <run_dir> <dTime>\n")
  quit(status = 1)
}

basin_id <- args[1]
run_dir  <- normalizePath(args[2], mustWork = TRUE)
dTime    <- as.numeric(args[3])

if (is.na(dTime) || dTime <= 0) {
  stop("dTime must be numeric and positive. Value received: ", args[3])
}

output_dir <- file.path(run_dir, "vic_outputs")
routing_dir <- file.path(run_dir, "mizuroute_inputs")
log_dir <- file.path(run_dir, "log")

dir.create(routing_dir, recursive = TRUE, showWarnings = FALSE)
dir.create(log_dir, recursive = TRUE, showWarnings = FALSE)

if (!dir.exists(output_dir)) {
  stop("output_dir does not exist: ", output_dir)
}

filesToRead <- list.files(
  path = output_dir,
  pattern = "^fluxes_",
  full.names = FALSE
)

if (length(filesToRead) == 0) {
  stop("No fluxes_ files found in: ", output_dir)
}

filesToRead <- sort(filesToRead)

# ------------------------------------------------------------
# 1. lat/lon grid: the one of the mizuRoute mapping
# ------------------------------------------------------------

# mizuRoute (remap_2D_runoff) takes the cell of each intersection by its
# position in this file, RUNOFF[i_index, j_index], without looking at the
# coordinates: the grid must be exactly that of mapping_<basin>.nc, with i
# from west to east and j from north to south. Until 2026-10-28 it was built
# from the VIC cells; in 10 basins whose mapping had a row to the north or a
# column to the west without a VIC cell, all the indices were shifted and
# each sub-basin read the neighbouring cell (bug #15, docs/known_issues.md). Before
# that, on 2026-08-03, the north-south order of the lat dimension had been
# fixed. The mapping (rebuilt with fix_mizuroute.R) is the source of the grid:
#   lon(i) = lon0 + (i - 1) RES,  lat(j) = lat0 - (j - 1) RES
RES <- 0.05
root_dir <- Sys.getenv("ROOT_DIR", unset = path.expand("~/Tesis"))
input_root <- Sys.getenv("INPUT_ROOT", unset = root_dir)
mapping_file <- file.path(input_root, "07_mizuRoute", "mR_nc_inputs", basin_id, paste0("mapping_", basin_id, ".nc"))
if (!file.exists(mapping_file)) stop("The mizuRoute mapping does not exist: ", mapping_file)

nc_map <- nc_open(mapping_file)
map_i <- as.integer(ncvar_get(nc_map, "i_index"))
map_j <- as.integer(ncvar_get(nc_map, "j_index"))
map_lon <- as.numeric(ncvar_get(nc_map, "longitude"))
map_lat <- as.numeric(ncvar_get(nc_map, "latitude"))
nc_close(nc_map)

lon0 <- map_lon - (map_i - 1) * RES
lat0 <- map_lat + (map_j - 1) * RES
if (any(map_i < 1) || any(map_j < 1) || diff(range(lon0)) > 1e-6 || diff(range(lat0)) > 1e-6) {
  stop("The coordinates of ", mapping_file, " do not form a regular grid of ", RES,
       " degrees with their i_index/j_index (or it has padding rows). Rebuild it with Scripts/fix_mizuroute.R.")
}
lons <- lon0[1] + (seq_len(max(map_i)) - 1) * RES
lats <- lat0[1] - (seq_len(max(map_j)) - 1) * RES

# sub("\\.gz$", ...) is a no-op if the file is not compressed -- it only
# matters when vic_outputs/ is compressed after VIC finishes
# (fluxes_<lat>_<lon> -> fluxes_<lat>_<lon>.gz), as the phase-1 runs with
# all outputs did so as not to fill the disk with 24+ variables x 39 years x
# hundreds of HRUs. read_delim() DOES need the .gz in the real path (to
# decompress on the fly) -- that is why this sub() is only applied to get
# lat/lon from the name, never to the path given to read_delim().
filesToRead_noext <- sub("\\.gz$", "", filesToRead)

# ------------------------------------------------------------
# 2. Read the first file to build the time vector
# ------------------------------------------------------------

df0 <- read_delim(
  file.path(output_dir, filesToRead[1]),
  delim = "\t",
  escape_double = FALSE,
  trim_ws = TRUE,
  skip = 5,
  show_col_types = FALSE
)

colnames(df0)[1] <- "YEAR"

needed_cols <- c("YEAR", "MONTH", "DAY", "OUT_RUNOFF", "OUT_BASEFLOW")

if (!all(needed_cols %in% names(df0))) {
  stop(
    "The fluxes file does not have the expected columns. Columns found: ",
    paste(names(df0), collapse = ", ")
  )
}

if (dTime == 86400) {

  seqDates <- make_datetime(
    year = as.numeric(df0$YEAR),
    month = as.numeric(df0$MONTH),
    day = as.numeric(df0$DAY),
    hour = 0
  )

} else {

  if (!("HOUR" %in% names(df0))) {
    stop("dTime != 86400, but the fluxes file has no HOUR column.")
  }

  seqDates <- make_datetime(
    year = as.numeric(df0$YEAR),
    month = as.numeric(df0$MONTH),
    day = as.numeric(df0$DAY),
    hour = as.numeric(df0$HOUR)
  )
}

initialTime <- paste0(
  date(seqDates[1]), " ",
  sprintf(
    "%02d:%02d:%02d",
    hour(seqDates[1]),
    minute(seqDates[1]),
    second(seqDates[1])
  )
)

nTime <- length(seqDates)

# ------------------------------------------------------------
# 3. Array RUNOFF[lon, lat, time]
# ------------------------------------------------------------

mtx.RO <- array(
  NA_real_,
  dim = c(length(lons), length(lats), nTime)
)
n_outside <- 0

for (i in seq_along(filesToRead)) {

  file_i <- filesToRead[i]

  # Only the 2 columns used, in one thread (2026-10-14): same values, half
  # the time, and without each trial opening one thread per core of the node
  # (in a GA job 30 trials run at once).
  df <- read_delim(
    file.path(output_dir, file_i),
    delim = "\t",
    escape_double = FALSE,
    trim_ws = TRUE,
    skip = 5,
    show_col_types = FALSE,
    col_select = c("OUT_RUNOFF", "OUT_BASEFLOW"),
    col_types = cols(.default = col_double()),
    num_threads = 1,
    lazy = FALSE
  )

  file_i_noext <- sub("\\.gz$", "", file_i)
  lon_i <- stringr::str_split_i(file_i_noext, pattern = "_", i = 3) %>% as.numeric()
  lat_i <- stringr::str_split_i(file_i_noext, pattern = "_", i = 2) %>% as.numeric()

  if (is.na(lon_i) || is.na(lat_i)) {
    stop("Could not get lat/lon from the name: ", file_i)
  }

  idx_lon <- which(abs(lons - lon_i) < 1e-6)
  idx_lat <- which(abs(lats - lat_i) < 1e-6)

  # VIC cell outside the grid of the mapping: no sub-basin touches it, so
  # mizuRoute would not use it (with the rebuilt mappings there are none).
  if (length(idx_lon) != 1 || length(idx_lat) != 1) {
    n_outside <- n_outside + 1
    next
  }

  if (!all(c("OUT_RUNOFF", "OUT_BASEFLOW") %in% names(df))) {
    stop("OUT_RUNOFF or OUT_BASEFLOW missing in: ", file_i)
  }

  if (nrow(df) != nTime) {
    stop(
      "Inconsistent time length in ", file_i,
      ". Expected: ", nTime,
      ". Found: ", nrow(df)
    )
  }

  RO_i <- as.numeric(df$OUT_RUNOFF)
  BF_i <- as.numeric(df$OUT_BASEFLOW)

  mtx.RO[idx_lon, idx_lat, ] <- RO_i + BF_i
}

if (n_outside > 0) {
  message("Note: ", n_outside, " VIC cell(s) outside the grid of ", basename(mapping_file),
          ": no mizuRoute sub-basin touches them, they are not routed.")
}

n_na_cells <- sum(is.na(mtx.RO))

if (n_na_cells > 0) {
  message(
    "Note: ", n_na_cells, " of ", length(mtx.RO), " cells of the lon x lat x time grid ",
    "have no data (the basin does not cover the whole lon/lat rectangle -- expected ",
    "for basins of irregular shape). They are replaced by the missval before writing the netCDF."
  )
}

# ------------------------------------------------------------
# 4. Write the netCDF
# ------------------------------------------------------------

lon <- ncdim_def(
  name = "lon",
  vals = lons,
  units = "degrees_east",
  longname = "longitude"
)

lat <- ncdim_def(
  name = "lat",
  vals = lats,
  units = "degrees_north",
  longname = "latitude"
)

time <- ncdim_def(
  name = "time",
  unlim = TRUE,
  vals = seq(from = 0, by = dTime / 3600, length.out = nTime),
  longname = "time",
  units = paste0("hours since ", initialTime),
  calendar = "standard"
)

runoff <- ncvar_def(
  name = "RUNOFF",
  units = "mm/s",
  dim = list(lon, lat, time),
  longname = "Total Runoff",
  missval = -999
)

fileToSave <- paste0("totalRunoff_", basin_id, ".nc")
nc_path <- file.path(routing_dir, fileToSave)

if (file.exists(nc_path)) {
  file.remove(nc_path)
}

# force_v4=TRUE: on NLHPC (ncdf4 + netCDF-C 4.7.4 zen4), the classic format
# (default of nc_create(), force_v4=FALSE) runs ncvar_put() as if it worked
# (no error) but the resulting file is all 0.0 -- confirmed 2026-08-01 with a
# minimal reproduction (known 2x2 matrix, 11/22/33/44 written and everything
# read back as 0). The same test with force_v4=TRUE (netCDF-4/HDF5 format)
# DOES write and read back the right values. The exact cause inside
# ncdf4/netCDF-C was not found, but forcing netCDF-4 avoids the bug
# completely -- mizuRoute reads either format without problems, so there is
# no downside in using netCDF-4 here.
nc.runoff <- nc_create(
  filename = nc_path,
  vars = list(runoff),
  force_v4 = TRUE
)

# Explicit replacement of NA by the declared missval (-999) BEFORE writing.
#
# Reason (found 2026-08-01 on NLHPC, basin 12586001): with the new
# combination of ncdf4/netCDF-C (zen4, netCDF-C 4.7.4), giving ncvar_put() an
# array with NA_real_ (expected and normal for basins of irregular shape that
# do not fill the whole lon x lat rectangle) corrupts the WHOLE file to pure
# 0.0 -- not only the cells with NA -- instead of netCDF/ncdf4 converting
# each NA to the missval automatically as one would expect. Confirmed by
# reading the resulting .nc with ncdf4 (raw_datavals=TRUE): the 607744
# cells, including those that DID have real VIC data, were 0.0. Replacing
# the NA by hand before ncvar_put() avoids relying on that automatic
# conversion.
mtx.RO.write <- mtx.RO / dTime
mtx.RO.write[is.na(mtx.RO.write)] <- -999

ncvar_put(nc.runoff, runoff, mtx.RO.write)
nc_close(nc.runoff)

# ------------------------------------------------------------
# 5. Summary
# ------------------------------------------------------------

summary_file <- file.path(log_dir, "totalrunoff_summary.txt")

cat(
  paste0("basin_id=", basin_id, "\n"),
  paste0("run_dir=", run_dir, "\n"),
  paste0("output_dir=", output_dir, "\n"),
  paste0("routing_dir=", routing_dir, "\n"),
  paste0("n_fluxes=", length(filesToRead), "\n"),
  paste0("n_lons=", length(lons), "\n"),
  paste0("n_lats=", length(lats), "\n"),
  paste0("n_time=", nTime, "\n"),
  paste0("dTime_seconds=", dTime, "\n"),
  paste0("initial_time=", initialTime, "\n"),
  paste0("nc_path=", nc_path, "\n"),
  sep = "",
  file = summary_file
)

message("File written: ", nc_path)
