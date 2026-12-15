suppressPackageStartupMessages(library(dplyr))

root_dir   <- Sys.getenv("ROOT_DIR", unset = path.expand("~/Tesis/"))
kathy_dir  <- file.path(root_dir, "Kathy", "VIC")

basin_ids <- list.dirs(kathy_dir, full.names = FALSE, recursive = FALSE)

# ------------------------------------------------------------
# Canonical table of coordinates per pixel (ID -> lat/lon).
#
# The Lat/Lon carried by Kathy's own SoilFile.RData can have
# precision/rounding errors (confirmed in 11317001: 7 cells with a
# Lat/Lon different from that of ID_pixel_data_v2.RData for the same Grid,
# enough for 2 different cells to collide when rounded to
# 3 decimals -- 203 unique Grid values but only 198 unique lat/lon pairs).
# So the match is done by Grid <-> ID_pixel_data_v2$ID, and the
# lat/lon of ID_pixel_data_v2.RData is ALWAYS used (the same criterion
# VegParams.R already uses), not the one carried by SoilFile.RData.
# ------------------------------------------------------------

load(file.path(root_dir, "ID_pixel_data_v2.RData"))

pixel_coords <- ID %>%
  mutate(ID = as.numeric(ID)) %>%
  dplyr::select(ID, lat, lon) %>%
  distinct()

if (anyDuplicated(pixel_coords$ID) > 0) {
  stop("ID_pixel_data_v2.RData has duplicated pixel IDs with different lat/lon.")
}

cat("Writing SoilFiles for", length(basin_ids), "basins...\n")

failed <- character(0)

for (basin_id in basin_ids) {

  result <- tryCatch({

    soilfile_rdata <- file.path(kathy_dir, basin_id, "02_SoilFiles", "SoilFile.RData")

    if (!file.exists(soilfile_rdata)) {
      stop("Missing SoilFile.RData: ", soilfile_rdata)
    }

    out_dir <- file.path(root_dir, "02_SoilFiles", basin_id)
    # Clean before writing: if an earlier run with another coordinate criterion
    # left different file names, they stay as garbage mixed with the new ones,
    # and the Globals are built from every SoilFile_*.txt in the folder (that is
    # how the bug that broke 11317001 slipped in).
    unlink(out_dir, recursive = TRUE, force = TRUE)
    dir.create(out_dir, recursive = TRUE, showWarnings = FALSE)

    e <- new.env()
    load(soilfile_rdata, envir = e)
    SoilFile <- e$SoilFile

    SoilFile$Grid <- as.numeric(SoilFile$Grid)

    if (anyDuplicated(SoilFile$Grid) > 0) {
      stop(
        "There are duplicated Grid values within the same basin: ",
        paste(SoilFile$Grid[duplicated(SoilFile$Grid)], collapse = ", ")
      )
    }

    coord_match <- pixel_coords[match(SoilFile$Grid, pixel_coords$ID), c("lat", "lon")]

    no_match <- is.na(coord_match$lat) | is.na(coord_match$lon)
    if (any(no_match)) {
      stop(
        sum(no_match), " of ", nrow(SoilFile),
        " cells (Grid) were not found in ID_pixel_data_v2.RData: ",
        paste(SoilFile$Grid[no_match], collapse = ", ")
      )
    }

    n_mismatches <- sum(
      abs(SoilFile$Lat - coord_match$lat) > 0.001 |
      abs(SoilFile$Lon - coord_match$lon) > 0.001
    )

    if (n_mismatches > 0) {
      message(
        "WARN ", basin_id, ": ", n_mismatches,
        " cells with a Lat/Lon of SoilFile.RData different from the canonical one ",
        "(ID_pixel_data_v2.RData) -- the canonical one is used."
      )
    }

    # Overwrite with the canonical coordinates (same source as VegParams.R)
    SoilFile$Lat <- coord_match$lat
    SoilFile$Lon <- coord_match$lon

    key <- paste(formatC(SoilFile$Lat, format = "f", digits = 3), formatC(SoilFile$Lon, format = "f", digits = 3))

    if (anyDuplicated(key) > 0) {
      stop(
        "With the canonical coordinates, lat/lon rounded to 3 decimals still collide: ",
        paste(unique(key[duplicated(key)]), collapse = "; ")
      )
    }

    # Loop over rows (one row = one cell)
    for (i in seq_len(nrow(SoilFile))) {

      row_i <- SoilFile[i, ]

      lat_i <- formatC(row_i$Lat, format = "f", digits = 3)
      lon_i <- formatC(row_i$Lon, format = "f", digits = 3)

      file_i <- file.path(
        out_dir,
        paste0("SoilFile_", lat_i, "_", lon_i, ".txt")
      )

      write.table(
        row_i,
        file = file_i,
        sep = "\t",
        row.names = FALSE,
        col.names = FALSE,
        quote = FALSE
      )
    }

    message("OK: ", basin_id, " (", nrow(SoilFile), " cells)")
    NULL

  }, error = function(e) {
    message("FAILED: ", basin_id, " -> ", conditionMessage(e))
    basin_id
  })

  if (!is.null(result)) failed <- c(failed, result)
}

cat("\nFinished. Basins with errors:", length(failed), "\n")
if (length(failed) > 0) {
  cat(paste(failed, collapse = ", "), "\n")
}
