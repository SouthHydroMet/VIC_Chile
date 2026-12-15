library(terra)
library(dplyr)
library(readr)

# ============================================================
# 1. UPSCALING OF THE DEPTH TO BEDROCK TO THE CR2MET GRID
# ============================================================

bedrock <- rast("~/Tesis/Bedrock/BDTICM_M_250m_ll.tif")
cr2met  <- rast("~/Tesis/Bedrock/CR2METv2.0_Grid_005d_005d.tif")

# Crop the bedrock to the extent of CR2MET
bedrock_crop <- crop(
  bedrock,
  ext(cr2met)
)

# Upscaling by weighted average to the CR2MET grid
bedrock_cr2met <- resample(
  bedrock_crop,
  cr2met,
  method = "average"
)

# Name it explicitly in cm
names(bedrock_cr2met) <- "depth_to_bedrock_cm"

# Check that it has the geometry of CR2MET
compareGeom(
  bedrock_cr2met,
  cr2met,
  stopOnError = FALSE
)

# Save the upscaled raster
writeRaster(
  bedrock_cr2met,
  "~/Tesis/Bedrock/depth_to_bedrock_upscaled_005.tif",
  overwrite = TRUE
)

# ============================================================
# 2. LOAD THE PIXEL AND BASIN DATA
# ============================================================

rootDir <- Sys.getenv("ROOT_DIR", unset = path.expand("~/Tesis"))
expFolder <- "01_Q"

load(file.path(rootDir, "ID_pixel_data_v2.RData"))

# Read the raster written above
bedrock_cr2met <- rast("~/Tesis/Bedrock/depth_to_bedrock_upscaled_005.tif")
names(bedrock_cr2met) <- "depth_to_bedrock_cm"

# ============================================================
# 3. PREPARE THE TABLE OF PIXEL COORDINATES
# ============================================================

id_coords <- ID %>%
  mutate(ID = as.numeric(ID)) %>%
  dplyr::select(ID, lat, lon) %>%
  distinct()

if (any(is.na(id_coords$lat)) || any(is.na(id_coords$lon))) {
  stop("There are pixels in ID_pixel_data_v2.RData without lat/lon.")
}

# ============================================================
# 4. EXTRACT THE DEPTH TO BEDROCK AT THE CENTROIDS
# ============================================================

# The lat/lon coordinates are assumed to be WGS84
pts <- vect(
  id_coords,
  geom = c("lon", "lat"),
  crs = crs(bedrock_cr2met)
)

bedrock_values <- terra::extract(
  bedrock_cr2met,
  pts
)

# Join the extracted values to the coordinate table
id_bedrock <- id_coords %>%
  mutate(
    depth_to_bedrock_cm = bedrock_values$depth_to_bedrock_cm,
    depth_to_bedrock_m  = depth_to_bedrock_cm / 100
  )

# Global check
summary(id_bedrock$depth_to_bedrock_cm)
summary(id_bedrock$depth_to_bedrock_m)

if (any(is.na(id_bedrock$depth_to_bedrock_m))) {
  warning("There are pixels (over the whole grid) with depth_to_bedrock_m = NA. This does not necessarily mean that they affect the basins.")
}

# ============================================================
# 5. MIN-MAX NORMALIZATION
# ============================================================

normalize_minmax <- function(x) {

  if (all(is.na(x))) {
    return(rep(NA_real_, length(x)))
  }

  xmin <- min(x, na.rm = TRUE)
  xmax <- max(x, na.rm = TRUE)

  if (xmax == xmin) {
    warning("dmax == dmin. The min-max normalization is not defined.")
    return(rep(NA_real_, length(x)))
  }

  (x - xmin) / (xmax - xmin)
}

# ============================================================
# 6. EXPORT ONE CSV PER BASIN
# ============================================================

# ------------------------------------------------------------
# Pixels of each basin: taken from the Grid column of
# Kathy/VIC/<basin>/02_SoilFiles/SoilFile.RData, NOT by filtering
# all_cells.RData by BNA. That BNA filter turned out not to be
# reliable: 7 of 114 basins (9122002, 9123001, 9126001, 9127001,
# 9416001, 11310002, 11310003) do not appear with their own BNA in
# all_cells.RData -- their pixels exist there but were assigned
# to the BNA of a "parent"/neighbouring basin (verified). Also, when
# comparing the Grid of the 114 basins with each other, 1498
# pixels turned out to be shared by 2+ basins (nested basins that
# share drainage area) -- a single BNA per pixel in
# all_cells.RData cannot represent that correctly, so
# no attempt was made to "fix" that file: each basin is processed
# independently with its own Grid, which is valid even
# if the pixel also belongs to another basin.
# ------------------------------------------------------------

kathy_dir <- file.path(rootDir, "Kathy", "VIC")
target_basins <- list.dirs(kathy_dir, full.names = FALSE, recursive = FALSE)

get_basin_pixel_ids <- function(basin_id) {
  f <- file.path(kathy_dir, basin_id, "02_SoilFiles", "SoilFile.RData")
  if (!file.exists(f)) {
    stop("Missing SoilFile.RData for ", basin_id, ": ", f)
  }
  e <- new.env()
  load(f, envir = e)
  unique(as.numeric(e$SoilFile$Grid))
}

qc_bedrock <- list()

for (basinID in target_basins) {
 tryCatch({

  pixel_ids <- get_basin_pixel_ids(basinID)

  pixel_basin <- tibble::tibble(ID = pixel_ids) %>%
    left_join(
      id_bedrock,
      by = "ID"
    ) %>%
    mutate(
      depth_to_bedrock_norm = normalize_minmax(depth_to_bedrock_m)
    ) %>%
    dplyr::select(
      ID,
      lat,
      lon,
      depth_to_bedrock_cm,
      depth_to_bedrock_m,
      depth_to_bedrock_norm
    )

  if (any(is.na(pixel_basin$lat)) || any(is.na(pixel_basin$lon))) {
    stop("There are pixels without lat/lon for basin ", basinID, " (Grid without a match in ID_pixel_data_v2.RData)")
  }

  n_total    <- nrow(pixel_basin)
  n_na_depth <- sum(is.na(pixel_basin$depth_to_bedrock_m))
  n_na_norm  <- sum(is.na(pixel_basin$depth_to_bedrock_norm))

  basin_status <- ifelse(
    n_na_depth == 0 && n_na_norm == 0,
    "OK",
    "CHECK"
  )

  if (basin_status == "OK") {
    message("Basin ", basinID, ": OK - no NA values.")
  } else {
    warning(
      "Basin ", basinID, ": ",
      n_na_depth, " of ", n_total,
      " pixels have depth_to_bedrock_m = NA; ",
      n_na_norm, " have depth_to_bedrock_norm = NA."
    )
  }

  qc_bedrock[[basinID]] <- data.frame(
    BNA = basinID,
    n_pixels = n_total,
    n_na_depth_to_bedrock_m = n_na_depth,
    n_na_depth_to_bedrock_norm = n_na_norm,
    status = basin_status
  )

  out_dir <- file.path(
    rootDir,
    "08_Calibration",
    "common",
    basinID
  )

  dir.create(out_dir, recursive = TRUE, showWarnings = FALSE)

  write_csv(
    pixel_basin,
    file.path(out_dir, paste0("bedrock_", basinID, ".csv"))
  )

 }, error = function(e) {
   message("FAILED: ", basinID, " -> ", conditionMessage(e))
 })
}
