#!/usr/bin/env Rscript

# ============================================================
# RS_Obs.R
#
# Consolidates, once per basin, the satellite observations of ALL its
# pixels/HRU (fSCA, ET, SM, LST_MOD, LST_MYD, LST, ET_GLEAM) from
# 08_Calibration/data/RS_pixel_ID_<ID>.RData. It replaced (2026-10-11) an
# earlier script that built the pixel list from
# 08_Calibration/01_Q/<b>/pixel_<b>.csv: that list turned out to be incomplete in 67
# of 120 basins (1760 HRU left out, 98 % of them with valid ET) and was missing in 7
# basins, with no relation to the availability of data.
#
# Pixel list = ALL the HRU of the basin: ID and frac from
# fracs_as_dataframes/<b>.RData (same IDs as SoilFiles and PC1.csv, same
# frac as the legacy pixel_<b>.csv); lat/lon from
# 08_Calibration/common/<b>/PC1.csv. Pixels without an RS file, with an
# unreadable file or without data of a variable are left out of that variable only.
#
# Outputs per basin, in 08_Calibration/common/<b>/ (or RS_OUT_DIR/<b>/):
#   pixel_<b>.csv             ID,BNA,frac,lat,lon -- complete list
#   et_pixel_8day_<b>.csv     ID,lat,lon,frac,date,ET -- the same format as
#                             before; read by 05_Metrics.R
#   rs_pixel_daily_<b>.csv.gz ID,lat,lon,frac,date + 7 variables, only rows
#                             with at least one non-NA variable. Columns
#                             absent from the schema of a pixel are NA;
#                             they are not harmonized (LST vs LST_MOD/LST_MYD)
# Plus a coverage summary per basin and variable:
#   08_Calibration/common/rs_obs_coverage_summary.csv (or RS_OUT_DIR/)
#
# Usage:
#   Rscript Scripts/RS_Obs.R <basin_id> [<basin_id> ...]
#   BASIN_LIST_FILE=<file> Rscript Scripts/RS_Obs.R
# ============================================================

suppressPackageStartupMessages(library(data.table))

args <- commandArgs(trailingOnly = TRUE)

root_dir  <- Sys.getenv("ROOT_DIR", unset = path.expand("~/Tesis"))
data_dir  <- file.path(root_dir, "08_Calibration", "data")
fracs_dir <- file.path(root_dir, "fracs_as_dataframes")
common_dir <- file.path(root_dir, "08_Calibration", "common")
out_root  <- Sys.getenv("RS_OUT_DIR", unset = common_dir)

VARS <- c("fSCA", "ET", "SM", "LST_MOD", "LST_MYD", "LST", "ET_GLEAM")

if (length(args) >= 1) {
  basins <- args
} else {
  basin_list_file <- Sys.getenv("BASIN_LIST_FILE", unset = "")
  if (!nzchar(basin_list_file)) {
    stop("Usage: Rscript RS_Obs.R <basin_id> ...  or  BASIN_LIST_FILE=<file> Rscript RS_Obs.R")
  }
  basins <- trimws(readLines(basin_list_file))
  basins <- basins[nzchar(basins) & !startsWith(basins, "#")]
}

read_rs <- function(id) {
  f <- file.path(data_dir, paste0("RS_pixel_ID_", id, ".RData"))
  if (!file.exists(f)) return(list(status = "missing_file"))
  e <- new.env()
  ok <- tryCatch({ load(f, envir = e); TRUE }, error = function(err) FALSE)
  if (!ok || length(ls(e)) == 0) return(list(status = "unreadable"))
  o <- get(ls(e)[1], envir = e)
  if (!"dates" %in% names(o)) return(list(status = "no_dates"))
  dt <- data.table(date = as.Date(o$dates))
  for (v in VARS) {
    x <- if (v %in% names(o)) suppressWarnings(as.numeric(o[[v]])) else rep(NA_real_, nrow(dt))
    x[!is.finite(x)] <- NA_real_
    set(dt, j = v, value = x)
  }
  list(status = "ok", schema = paste(intersect(names(o), c("dates", VARS)), collapse = ","), dt = dt)
}

summary_rows <- list()
failed <- character(0)

for (b in basins) {

  res <- tryCatch({

    fe <- new.env()
    load(file.path(fracs_dir, paste0(b, ".RData")), envir = fe)
    fr <- get(ls(fe)[1], envir = fe)
    pc1 <- fread(file.path(common_dir, b, "PC1.csv"))

    px <- data.table(ID = fr$ID, frac = as.numeric(fr$frac))
    px <- merge(px, pc1[, .(ID, lat, lon)], by = "ID", sort = FALSE, all.x = TRUE)
    if (anyNA(px$lat)) stop("IDs of fracs without lat/lon in PC1.csv: ", paste(px$ID[is.na(px$lat)], collapse = ","))
    px[, BNA := b]

    out_dir <- file.path(out_root, b)
    dir.create(out_dir, recursive = TRUE, showWarnings = FALSE)
    fwrite(px[, .(ID, BNA, frac, lat, lon)], file.path(out_dir, paste0("pixel_", b, ".csv")))

    st <- character(nrow(px)); sch <- character(nrow(px)); L <- vector("list", nrow(px))
    for (i in seq_len(nrow(px))) {
      r <- read_rs(px$ID[i])
      st[i] <- r$status
      if (r$status != "ok") next
      sch[i] <- r$schema
      L[[i]] <- cbind(px[i, .(ID, lat, lon, frac)], r$dt)
    }
    all <- rbindlist(L)

    et <- all[!is.na(ET), .(ID, lat, lon, frac, date, ET)]
    if (nrow(et) == 0) stop("No pixel with valid ET")
    fwrite(et, file.path(out_dir, paste0("et_pixel_8day_", b, ".csv")))

    daily <- all[rowSums(!is.na(all[, ..VARS])) > 0]
    fwrite(daily, file.path(out_dir, paste0("rs_pixel_daily_", b, ".csv.gz")), compress = "gzip")

    frac_tot <- sum(px$frac)
    row <- data.table(basin_id = b, n_pixels = nrow(px), frac_total = round(frac_tot, 4),
                      n_missing_file = sum(st == "missing_file"), n_unreadable = sum(st == "unreadable"),
                      unreadable_ids = paste(px$ID[st == "unreadable"], collapse = ";"),
                      schemas = paste(names(table(sch[st == "ok"])), table(sch[st == "ok"]), sep = " x", collapse = " | "))
    for (v in VARS) {
      ids_v <- unique(all$ID[!is.na(all[[v]])])
      d_v <- all$date[!is.na(all[[v]])]
      row[[paste0(v, "_n_pixels")]] <- length(ids_v)
      row[[paste0(v, "_area_frac")]] <- round(sum(px$frac[px$ID %in% ids_v]) / frac_tot, 4)
      row[[paste0(v, "_date_min")]] <- if (length(d_v)) as.character(min(d_v)) else NA_character_
      row[[paste0(v, "_date_max")]] <- if (length(d_v)) as.character(max(d_v)) else NA_character_
    }
    summary_rows[[b]] <- row
    message("OK ", b, ": ", nrow(px), " pixels | ET in ", row$ET_n_pixels, " (area ", row$ET_area_frac, ")",
            if (row$n_unreadable > 0) paste0(" | unreadable: ", row$unreadable_ids) else "")
    NULL
  }, error = function(e) {
    message("FAILED ", b, ": ", conditionMessage(e))
    b
  })

  if (!is.null(res)) failed <- c(failed, res)
}

if (length(summary_rows) > 0) {
  summary_file <- file.path(out_root, "rs_obs_coverage_summary.csv")
  new_rows <- rbindlist(summary_rows, fill = TRUE)
  if (file.exists(summary_file)) {
    old <- fread(summary_file, colClasses = list(character = "basin_id"))
    new_rows <- rbindlist(list(old[!basin_id %in% new_rows$basin_id], new_rows), fill = TRUE)
  }
  fwrite(new_rows, summary_file)
  cat("Coverage summary:", summary_file, "\n")
}

cat("Finished. Basins with errors:", length(failed), if (length(failed)) paste(failed, collapse = ", ") else "", "\n")
if (length(failed) > 0) quit(status = 1)
