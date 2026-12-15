#!/usr/bin/env Rscript
# ============================================================
# make_example.R -- builds the reproducible example of the corrections of the inputs
# (example/, 2026-11-03): the example data from the originals, the expected
# results and the check that the example gives the same as the full project.
#
# The repository does not hold the heavy data (Kathy/, the originals of the research group).
# example/ holds the originals of one basin so that anyone can run the corrections
# with example/run_example.R and compare with what we obtained:
#   - the mizuRoute inputs of basin 4703002 as the group delivered them
#     (Kathy/mizuRoute/{mR_GIS_inputs,mR_nc_inputs}/4703002/), its raw control
#     (Kathy/VIC/4703002/4703002_distr.control), its 62 soil files (fix_mizuroute.R extends the
#     grid with the VIC cells) and Basin_dates_to_run_v1.xlsx (dates of the control);
#   - the group's VegLib of basin 4703002 (Kathy/VIC/4703002/VegLib.txt), from which
#     fix_veglib.R writes 03_VegParams/4703002/VegLib_4703002.txt (2026-12-05).
# The soil files are not the group's as is: SoilFiles.R builds them from
# Kathy/VIC/<b>/02_SoilFiles/SoilFile.RData and ID_pixel_data_v2.RData; fix_mizuroute.R only
# reads their coordinates.
#
# Steps:
#   1. Copies the files to example/data/ (at the same relative path as in the project) and
#      writes example/data/FILES.csv with the path, the md5 and the size of each one.
#   2. GENERATE_EXPECTED=1 Rscript example/run_example.R: runs the corrections on the
#      example and saves the results in example/expected/.
#   3. Rscript example/run_example.R: the verification anyone would run (it must
#      give PASS).
#   4. Compares the results of the example with those of the full project: control, mapping and
#      grid of mizuRoute (07_mizuRoute/mR_nc_inputs/4703002) and the VegLib of 4703002
#      (03_VegParams/4703002/VegLib_4703002.txt).
# Report: Reports/<YYYYMMDD>_example/{summary.md, project_comparison.csv}
#
# Usage (from the root; needs Kathy/, only on the Mac):
#   Rscript Scripts/make_example.R
# Running it again gives the same data (they come from Kathy/); the expected results are redone with the
# current scripts, so it must be run every time one of the corrections changes on purpose
# (fix_mizuroute.R, fix_veglib.R).
# ============================================================

suppressPackageStartupMessages({ library(ncdf4); library(sf) })
md5 <- function(f) unname(tools::md5sum(f))
BASIN <- "4703002"
src <- c(list.files(file.path("02_SoilFiles", BASIN), "^SoilFile_.*[.]txt$", full.names = TRUE),
         file.path("Kathy/VIC", BASIN, paste0(BASIN, "_distr.control")),
         list.files(file.path("Kathy/mizuRoute/mR_GIS_inputs", BASIN), full.names = TRUE),
         list.files(file.path("Kathy/mizuRoute/mR_nc_inputs", BASIN), full.names = TRUE),
         "Basin_dates_to_run_v1.xlsx",
         file.path("Kathy/VIC", BASIN, "VegLib.txt"))
if (!all(file.exists(src))) stop("Missing originals: ", paste(src[!file.exists(src)], collapse = ", "))

# --- 1. example/data/ ------------------------------------------
D <- file.path("example", "data"); unlink(D, recursive = TRUE); dir.create(D, recursive = TRUE)
A <- data.frame(file = src, md5 = md5(src), bytes = file.size(src))
for (k in seq_len(nrow(A))) {
  dst <- file.path(D, A$file[k]); dir.create(dirname(dst), recursive = TRUE, showWarnings = FALSE)
  file.copy(A$file[k], dst, copy.date = TRUE)
}
write.csv(A, file.path(D, "FILES.csv"), row.names = FALSE)
cat(sprintf("example/data: %d files (%.1f MB)\n", nrow(A), sum(A$bytes) / 2^20))

# --- 2 and 3. Expected results and verification ----------------
rs <- file.path(R.home("bin"), "Rscript")
Sys.setenv(GENERATE_EXPECTED = "1"); if (system2(rs, "example/run_example.R") != 0) stop("run_example.R failed (GENERATE_EXPECTED=1)")
Sys.unsetenv("GENERATE_EXPECTED"); ver <- system2(rs, "example/run_example.R", stdout = TRUE, stderr = TRUE)
cat(ver, sep = "\n")
if (!any(grepl("^RESULT: PASS", ver))) stop("The verification of the example did not pass")

# --- 4. Example against the full project -----------------------
S <- file.path("example", "output"); MR <- file.path("07_mizuRoute/mR_nc_inputs", BASIN)
nc_table <- function(f) { n <- nc_open(f); on.exit(nc_close(n))
  v <- c("polyid", "overlaps", "intersector", "weight", "regridweight", "IDmask", "i_index", "j_index", "latitude", "longitude")
  setNames(lapply(v, function(z) as.vector(ncvar_get(n, z))), v) }
gpkg_table <- function(f) { g <- st_read(f, quiet = TRUE); bb <- t(vapply(st_geometry(g), function(z) as.numeric(st_bbox(z)), numeric(4)))
  c(as.list(st_drop_geometry(g)), list(bbox = as.vector(bb))) }
diff_list <- function(a, b) {
  if (!identical(names(a), names(b)) || !identical(lengths(a), lengths(b))) return(Inf)
  max(vapply(names(a), function(v) { x <- a[[v]]; y <- b[[v]]                 # (CELLVALUE is NA in the new cells)
    if (!identical(is.na(x), is.na(y))) Inf else if (is.numeric(x)) max(abs(x - y), 0, na.rm = TRUE) else if (identical(x, y)) 0 else Inf }, 0))
}
C <- rbind(
  data.frame(result = file.path(MR, paste0(BASIN, "_distr.control")), type = "md5",
             equal = md5(file.path(S, MR, paste0(BASIN, "_distr.control"))) == md5(file.path(MR, paste0(BASIN, "_distr.control")))),
  data.frame(result = file.path(MR, paste0("mapping_", BASIN, ".nc")), type = "variables (max |diff| = 0)",
             equal = diff_list(nc_table(file.path(S, MR, paste0("mapping_", BASIN, ".nc"))), nc_table(file.path(MR, paste0("mapping_", BASIN, ".nc")))) == 0),
  data.frame(result = file.path(MR, paste0(BASIN, "_grid.gpkg")), type = "attributes and geometry (max |diff| = 0)",
             equal = diff_list(gpkg_table(file.path(S, MR, paste0(BASIN, "_grid.gpkg"))), gpkg_table(file.path(MR, paste0(BASIN, "_grid.gpkg")))) == 0),
  data.frame(result = file.path("03_VegParams", BASIN, paste0("VegLib_", BASIN, ".txt")), type = "md5",
             equal = md5(file.path(S, "03_VegParams", BASIN, paste0("VegLib_", BASIN, ".txt"))) == md5(file.path("03_VegParams", BASIN, paste0("VegLib_", BASIN, ".txt")))))
print(C, row.names = FALSE)

out <- file.path("Reports", paste0(format(Sys.Date(), "%Y%m%d"), "_example")); dir.create(out, recursive = TRUE, showWarnings = FALSE)
write.csv(C, file.path(out, "project_comparison.csv"), row.names = FALSE)
txt <- c("# Reproducible example of the corrections of the inputs", "",
  sprintf("- Date: %s. Script: `Scripts/make_example.R` (md5 %s); `example/run_example.R` (md5 %s).", Sys.Date(), md5("Scripts/make_example.R"), md5("example/run_example.R")),
  sprintf("- Data: %d files in `example/data/` (%.1f MB), copied from the originals (`example/data/FILES.csv`: path, md5, size).", nrow(A), sum(A$bytes) / 2^20),
  "- Expected: `example/expected/` (versions of R, packages and scripts in `ENVIRONMENT.txt`).",
  sprintf("- Verification (`Rscript example/run_example.R`): %s", sub("^RESULT: ", "", grep("^RESULT", ver, value = TRUE))),
  sprintf("- Example against the full project: %d of %d results equal.", sum(C$equal), nrow(C)), "", "```", capture.output(print(C, row.names = FALSE)), "```")
writeLines(txt, file.path(out, "summary.md")); cat(txt, sep = "\n")
if (!all(C$equal)) stop("The example does not reproduce the full project")
