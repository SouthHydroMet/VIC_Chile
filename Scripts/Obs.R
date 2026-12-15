library(tidyverse)

# ============================================================
# Writes obs_basin_daily_<basin>.csv (Q_obs only) for each basin.
#
# NOTE: the original version of this script also aggregated
# remote-sensing variables per pixel (fSCA, ET, SM, LST,
# ET_GLEAM) from 08_Calibration/data/RS_pixel_ID_<id>.RData.
# When it was generalized to the 114 basins, 62 of them failed because
# of schema inconsistencies in those RS files (missing
# columns, empty 0-byte files) - a data-quality problem
# independent of this adaptation. As the experiment of that
# time (01_Q, KGE on streamflow) only needed Q_obs (confirmed
# in the phase-1 streamflow metrics script, which
# never read fSCA/ET/SM/LST), that block was removed so as not to
# block the 114 basins over data that were not used then. The
# satellite observations are now consolidated by RS_Obs.R, which
# leaves out only the unreadable files or missing variables of each pixel.
# ============================================================

rootDir <- Sys.getenv("ROOT_DIR", unset = path.expand("~/Tesis"))

target_basins <- list.dirs(file.path(rootDir, "Kathy", "VIC"), full.names = FALSE, recursive = FALSE)

data_dir <- file.path(rootDir, "08_Calibration", "data")
q_file <- file.path(data_dir, "q_m3s_day.csv")
q <- read_csv(q_file, show_col_types = FALSE)

cat("Writing obs_basin_daily (Q_obs) for", length(target_basins), "basins...\n")

failed <- character(0)

for (basinID in target_basins) {

  result <- tryCatch({

    if (!(basinID %in% names(q))) {
      stop("No observed streamflow column for BNA = ", basinID, " in ", q_file)
    }

    obs_basin <- q %>%
      transmute(
        Date = as.Date(date),
        Q_obs = as.numeric(.data[[basinID]])
      ) %>%
      arrange(Date)

    out_dir <- file.path(rootDir, "08_Calibration", "common", basinID)
    dir.create(out_dir, recursive = TRUE, showWarnings = FALSE)

    write_csv(
      obs_basin,
      file.path(out_dir, paste0("obs_basin_daily_", basinID, ".csv"))
    )

    message("OK: ", basinID)
    NULL

  }, error = function(e) {
    message("FAILED: ", basinID, " -> ", conditionMessage(e))
    basinID
  })

  if (!is.null(result)) failed <- c(failed, result)
}

cat("\nFinished. Basins with errors:", length(failed), "\n")
if (length(failed) > 0) {
  cat(paste(failed, collapse = ", "), "\n")
}
