#!/usr/bin/env Rscript

# ============================================================
# 04_OutletStreamflow.R
#
# Extracts the simulated streamflow at the outlet from the mizuRoute
# outputs of one trial (one individual).
#
# Usage:
#   Rscript Scripts/04_OutletStreamflow.R <basin_id> <run_dir> <segID>
#
# Example:
#   Rscript Scripts/04_OutletStreamflow.R 4703002 \
#     08_Calibration/DE/01_Q/4703002/work/gen_0000/ind_0001 \
#     323
# ============================================================

# Specific packages instead of tidyverse (ARC does not have it installed).
suppressPackageStartupMessages({
  library(readr)
  library(dplyr)
  library(tibble)
  library(ncdf4)
  library(lubridate)
})

args <- commandArgs(trailingOnly = TRUE)

if (length(args) != 3) {
  cat("04_OutletStreamflow.R expected 3 arguments: <basin_id> <run_dir> <segID>\n")
  quit(status = 1)
}

basin_id <- args[1]
run_dir  <- normalizePath(args[2], mustWork = TRUE)
segID    <- as.numeric(args[3])

if (is.na(segID)) {
  stop("segID must be numeric. Value received: ", args[3])
}

routing_dir <- file.path(run_dir, "mizuroute_outputs")
calib_dir   <- file.path(run_dir, "metrics")
log_dir     <- file.path(run_dir, "log")

dir.create(calib_dir, recursive = TRUE, showWarnings = FALSE)
dir.create(log_dir, recursive = TRUE, showWarnings = FALSE)

if (!dir.exists(routing_dir)) {
  stop("routing_dir does not exist: ", routing_dir)
}

# ------------------------------------------------------------
# 1. Find the mizuRoute files
# ------------------------------------------------------------

filesToRead <- list.files(
  path = routing_dir,
  pattern = paste0("^", basin_id, "\\.h\\..*\\.nc$"),
  full.names = FALSE
)

if (length(filesToRead) == 0) {
  stop("No mizuRoute files found in: ", routing_dir)
}

filesToRead <- sort(filesToRead)

methodNames <- c(
  "DWroutedRunoff"
)

df.RO_mR <- tibble(Date = as.POSIXct(character(), tz = "UTC"))

for (method in methodNames) {
  df.RO_mR[[method]] <- numeric()
}

# ------------------------------------------------------------
# 2. Read each mizuRoute file
# ------------------------------------------------------------

for (i in seq_along(filesToRead)) {

  file_i <- file.path(routing_dir, filesToRead[i])

  nc.mR <- nc_open(file_i)

  tryCatch({

    time_vals <- ncvar_get(nc.mR, "time")
    time_units <- ncatt_get(nc.mR, "time", "units")$value

    if (is.null(time_units) || is.na(time_units)) {
      stop("No time units found in: ", filesToRead[i])
    }

    origin_str <- sub("hours since ", "", time_units)
    nc.Time <- as_datetime(origin_str) + hours(time_vals)

    nc.reachID <- ncvar_get(nc.mR, "reachID") %>% as.numeric()
    idx_reach <- which(nc.reachID == segID)

    if (length(idx_reach) != 1) {
      stop(
        "No single reachID = ", segID,
        " in file: ", filesToRead[i],
        ". Matches: ", length(idx_reach)
      )
    }

    available_vars <- names(nc.mR$var)
    missing_methods <- setdiff(methodNames, available_vars)

    if (length(missing_methods) > 0) {
      stop(
        "Routing variables missing in ", filesToRead[i], ": ",
        paste(missing_methods, collapse = ", "),
        ". Variables found: ",
        paste(available_vars, collapse = ", ")
      )
    }

    df <- tibble(Date = nc.Time)

    for (method in methodNames) {
      nc.mR_var <- ncvar_get(nc.mR, method)
      df[[method]] <- as.numeric(nc.mR_var[idx_reach, ])
    }

    df.RO_mR <<- bind_rows(df.RO_mR, df)

  }, finally = {
    nc_close(nc.mR)
  })
}

# ------------------------------------------------------------
# 3. Sort, drop duplicates and save
# ------------------------------------------------------------

df.RO_mR <- df.RO_mR %>%
  arrange(Date) %>%
  distinct(Date, .keep_all = TRUE)

if (nrow(df.RO_mR) == 0) {
  stop("The series extracted from mizuRoute is empty.")
}

out_file <- file.path(calib_dir, "runoffOut.csv")

write_csv(
  df.RO_mR,
  file = out_file
)

summary_file <- file.path(log_dir, "outlet_streamflow_summary.txt")

cat(
  paste0("basin_id=", basin_id, "\n"),
  paste0("run_dir=", run_dir, "\n"),
  paste0("routing_dir=", routing_dir, "\n"),
  paste0("segID=", segID, "\n"),
  paste0("n_files=", length(filesToRead), "\n"),
  paste0("n_records=", nrow(df.RO_mR), "\n"),
  paste0("start_date=", min(df.RO_mR$Date), "\n"),
  paste0("end_date=", max(df.RO_mR$Date), "\n"),
  paste0("out_file=", out_file, "\n"),
  sep = "",
  file = summary_file
)

message("File written: ", out_file)
