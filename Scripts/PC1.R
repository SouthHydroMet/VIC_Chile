library(tidyverse)

rootDir <- Sys.getenv("ROOT_DIR", unset = path.expand("~/Tesis"))
expFolder <- "01_Q"

load(file.path(rootDir, "ID_pixel_data_v2.RData"))

target_basins <- list.dirs(file.path(rootDir, "Kathy", "VIC"), full.names = FALSE, recursive = FALSE)

frac_dir <- file.path(rootDir, "fracs_as_dataframes")

frac_files <- list.files(
  frac_dir,
  pattern = "\\.RData$",
  full.names = TRUE
)

# Restrict to the target basins: fracs_as_dataframes has 516 basins,
# of which only the 114 of Kathy/VIC are part of this experiment.
frac_files <- frac_files[tools::file_path_sans_ext(basename(frac_files)) %in% target_basins]

cat("Writing PC1 for", length(frac_files), "of", length(target_basins), "target basins...\n")

failed <- character(0)

for (f in frac_files) {

 result <- tryCatch({

  basinID <- tools::file_path_sans_ext(basename(f))

  env <- new.env()
  load(f, envir = env)

  obj_name <- ls(env)

  if (length(obj_name) != 1) {
    stop("File with more than one object: ", f)
  }

  frac_df <- get(obj_name, envir = env)

  if (!all(c("ID", "PC1") %in% names(frac_df))) {
    stop(
      "The file ", basename(f),
      " does not have the columns ID and PC1"
    )
  }

  pc1_basin <- frac_df %>%
    mutate(
      ID = as.numeric(ID),
      BNA = basinID,
      PC1 = as.numeric(PC1)
    ) %>%
    mutate(
      PC1_min = min(PC1, na.rm = TRUE),
      PC1_max = max(PC1, na.rm = TRUE),
      PC1_norm = if_else(
        PC1_max > PC1_min,
        (PC1 - PC1_min) / (PC1_max - PC1_min),
        0.5
      )
    ) %>%
    left_join(ID, by = "ID") %>%
    dplyr::select(
      ID,
      BNA,
      PC1,
      PC1_norm,
      lat,
      lon
    )

  out_dir <- file.path(
    rootDir,
    "08_Calibration",
    "common",
    basinID
  )

  dir.create(
    out_dir,
    recursive = TRUE,
    showWarnings = FALSE
  )

  write_csv(
    pc1_basin,
    file.path(out_dir, "PC1.csv")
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

missing_basins <- setdiff(target_basins, tools::file_path_sans_ext(basename(frac_files)))
if (length(missing_basins) > 0) {
  cat("Target basins WITHOUT a file in fracs_as_dataframes/:", length(missing_basins), "\n")
  cat(paste(missing_basins, collapse = ", "), "\n")
}
