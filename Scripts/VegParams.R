library(readr)
library(dplyr)

# ------------------------------------------------------------
# 1. Inputs
# ------------------------------------------------------------

root_dir     <- Sys.getenv("ROOT_DIR", unset = path.expand("~/Tesis/"))
kathy_dir    <- file.path(root_dir, "Kathy", "VIC")
coord_rdata  <- file.path(root_dir, "ID_pixel_data_v2.RData")

basin_ids <- list.dirs(kathy_dir, full.names = FALSE, recursive = FALSE)

# ------------------------------------------------------------
# 2. Load coordinates (generic, once for all the basins)
# ------------------------------------------------------------

load(coord_rdata)

# The loaded object is called ID and has columns: ID, lat, lon
coords <- ID %>%
  dplyr::mutate(
    ID = as.integer(ID),
    lat = as.numeric(lat),
    lon = as.numeric(lon)
  )

# ------------------------------------------------------------
# 3. Process each basin
# ------------------------------------------------------------

cat("Writing VegParams for", length(basin_ids), "basins...\n")

failed <- character(0)

for (basin_id in basin_ids) {

  result <- tryCatch({

    vegparam_file <- file.path(
      kathy_dir, basin_id, "03_VegParams",
      paste0("VegParam_", basin_id, "_1.txt")
    )

    if (!file.exists(vegparam_file)) {
      stop("Missing source VegParam: ", vegparam_file)
    }

    out_dir <- file.path(root_dir, "03_VegParams", basin_id)
    unlink(out_dir, recursive = TRUE, force = TRUE)
    dir.create(out_dir, recursive = TRUE, showWarnings = FALSE)

    lines <- readLines(vegparam_file)
    lines <- lines[nchar(trimws(lines)) > 0]

    i <- 1
    n_written <- 0

    while (i <= length(lines)) {

      header <- trimws(lines[i])
      header_split <- strsplit(header, "\\s+")[[1]]

      pixel_id <- as.integer(header_split[1])
      n_tiles  <- as.integer(header_split[2])

      n_block_lines <- 1 + 2 * n_tiles
      block_lines <- lines[i:(i + n_block_lines - 1)]

      coord_i <- coords[coords$ID == pixel_id, ]

      if (nrow(coord_i) != 1) {
        stop("No single coordinate found for ID: ", pixel_id)
      }

      lat_i <- formatC(coord_i$lat, format = "f", digits = 3)
      lon_i <- formatC(coord_i$lon, format = "f", digits = 3)

      out_file <- file.path(
        out_dir,
        paste0("VegParam_", lat_i, "_", lon_i, ".txt")
      )

      writeLines(block_lines, out_file)

      i <- i + n_block_lines
      n_written <- n_written + 1
    }

    # Note (2026-12-05): this copies the research group's VegLib as it is; afterwards run
    # Scripts/fix_veglib.R (default rarc and rmin). make_vic_globals.R warns otherwise.
    # VegLib of the basin (2026-10-28): every basin of the group has its own,
    # different in the rarc and rmin of the forests. It goes next to its VegParam files (this
    # script deletes and rebuilds the folder) and make_vic_globals.R and
    # 00_prepare_vic_inputs.R use it.
    veglib_src <- file.path(kathy_dir, basin_id, "VegLib.txt")
    if (!file.exists(veglib_src)) stop("Missing source VegLib: ", veglib_src)
    if (!file.copy(veglib_src, file.path(out_dir, paste0("VegLib_", basin_id, ".txt")), overwrite = TRUE)) stop("Could not copy ", veglib_src)

    message("OK: ", basin_id, " (", n_written, " cells + VegLib)")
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
