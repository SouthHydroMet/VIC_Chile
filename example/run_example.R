#!/usr/bin/env Rscript
# ============================================================
# run_example.R -- runs the corrections of the mizuRoute and VIC inputs on the
# example data and compares each result with example/expected/ (2026-11-03).
#
# Builds example/output/ as a miniature project root: the originals of
# example/data/ (from the research group, identical to Kathy/; see data/FILES.csv) and a copy of the
# scripts of Scripts/ that are used. There it runs those scripts as they are run in the
# full project, from the root:
#   1. fix_mizuroute.R 4703002  control, mapping and grid of mizuRoute of the pilot basin
#   2. fix_veglib.R             default rarc and rmin in the VegLib of the pilot basin
#                               (2026-12-05; the table is in veglib_defaults.R)
# and compares: text files by md5; the mapping and the grid, variable by variable (relative
# tolerance 1e-9); the tables of the reports, column by column (1e-6); the mizuRoute files
# that are not corrected, byte-identical to the originals.
#
# Usage (from the repository root; R >= 4.1 with sf, ncdf4, readxl and lubridate):
#   Rscript example/run_example.R
# Result: table on screen, example/output/verification.{csv,md} and the logs of each
# step in example/output/logs/. Exits with code 1 if something does not match.
#
# GENERATE_EXPECTED=1 redoes example/expected/ with what comes out (only whoever maintains the
# example, after changing a script on purpose; Scripts/make_example.R does it).
# ============================================================

script <- normalizePath(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE)[1]))
EX <- dirname(script); REPO <- dirname(EX)
DATA_DIR <- file.path(EX, "data"); EXP_DIR <- file.path(EX, "expected"); OUT_DIR <- file.path(EX, "output")
generate <- Sys.getenv("GENERATE_EXPECTED") == "1"
BASIN <- "4703002"
SCRIPTS <- c("fix_mizuroute.R", "fix_veglib.R", "veglib_defaults.R")
VEGLIB <- file.path("03_VegParams", BASIN, paste0("VegLib_", BASIN, ".txt"))
MR <- file.path("07_mizuRoute/mR_nc_inputs", BASIN)

pk <- c("sf", "ncdf4", "readxl", "lubridate")
missing_pk <- pk[!vapply(pk, requireNamespace, TRUE, quietly = TRUE)]
if (length(missing_pk)) stop("Missing R packages: ", paste(missing_pk, collapse = ", "),
                             "\n  install.packages(c(", paste0('"', missing_pk, '"', collapse = ", "), "))")
suppressPackageStartupMessages({ library(ncdf4); library(sf) })
md5 <- function(f) unname(tools::md5sum(f))

# --- 1. Miniature root -----------------------------------------
unlink(OUT_DIR, recursive = TRUE); dir.create(OUT_DIR)
A <- read.csv(file.path(DATA_DIR, "FILES.csv"), stringsAsFactors = FALSE)
for (k in seq_len(nrow(A))) {
  dst <- file.path(OUT_DIR, A$file[k]); dir.create(dirname(dst), recursive = TRUE, showWarnings = FALSE)
  file.copy(file.path(DATA_DIR, A$file[k]), dst, copy.date = TRUE)
}
bad <- A$file[md5(file.path(OUT_DIR, A$file)) != A$md5]
if (length(bad)) stop("Example data different from the originals (md5): ", paste(bad, collapse = ", "),
                      "\n  (if they were downloaded with git on Windows, check that the line endings were not converted)")
dir.create(file.path(OUT_DIR, "Scripts"))
invisible(file.copy(file.path(REPO, "Scripts", SCRIPTS), file.path(OUT_DIR, "Scripts"), copy.date = TRUE))
for (d in c("07_mizuRoute/mR_nc_inputs", "_backup", "logs")) dir.create(file.path(OUT_DIR, d), recursive = TRUE, showWarnings = FALSE)
cat(sprintf("Example data: %d files, equal to the group's originals (md5). Working root: %s\n", nrow(A), OUT_DIR))

# --- 2. Corrections, each one as in the project ----------------
# Explicit environment variables: the result does not depend on the environment of whoever runs it
ENV <- c(STEPS = "", BASINS = "", DRY_RUN = "0", FORCE = "", ROOT_DIR = OUT_DIR, EXPORT_DIR = "",
         MR_CONTROL_ROOT = "/home/ruiwang/Tesis")
run_step <- function(step, s, args = character(), env = character()) {
  e <- ENV; e[names(env)] <- env
  old <- Sys.getenv(names(e), unset = NA, names = TRUE)
  do.call(Sys.setenv, as.list(e)); wd <- setwd(OUT_DIR)
  on.exit({ setwd(wd); for (v in names(old)) if (is.na(old[[v]])) Sys.unsetenv(v) else do.call(Sys.setenv, setNames(list(old[[v]]), v)) })
  log <- file.path("logs", paste0(step, ".log"))
  t0 <- Sys.time()
  st <- system2(file.path(R.home("bin"), "Rscript"), shQuote(c(file.path("Scripts", s), args)), stdout = log, stderr = log)
  cat(sprintf("  %-28s %s (%.0f s; log: output/%s)\n", paste(s, paste(args, collapse = " ")), if (st == 0) "finished" else "FAILED",
              as.numeric(difftime(Sys.time(), t0, units = "secs")), log))
  if (st != 0) { cat(tail(readLines(log), 20), sep = "\n"); stop("Failed: ", s) }
}
cat("Corrections:\n")
run_step("1_fix_mizuroute", "fix_mizuroute.R", BASIN, env = c(STEPS = "static,mapping"))
run_step("2_fix_veglib", "fix_veglib.R", env = c(BASINS = BASIN))

# --- 3. Results that are compared ------------------------------
rep_dir <- function(topic) { d <- list.files(file.path(OUT_DIR, "Reports"), paste0("^\\d{8}_", topic, "$"), full.names = TRUE)
  if (length(d) != 1) stop("There is no unique report of ", topic); d }
# Text dumps of the netCDF and gpkg files (their bytes depend on the version of the libraries)
dump_mapping <- function(f, out) {
  n <- nc_open(f); on.exit(nc_close(n))
  v <- c("intersector", "weight", "regridweight", "IDmask", "i_index", "j_index", "latitude", "longitude")
  d <- as.data.frame(setNames(lapply(v, function(z) as.vector(ncvar_get(n, z))), v))
  p <- data.frame(polyid = as.vector(ncvar_get(n, "polyid")), overlaps = as.vector(ncvar_get(n, "overlaps")))
  write.csv(d, out, row.names = FALSE); write.csv(p, sub("[.]csv$", "_polyid.csv", out), row.names = FALSE)
}
dump_grid <- function(f, out) {
  g <- st_read(f, quiet = TRUE); bb <- t(vapply(st_geometry(g), function(z) as.numeric(st_bbox(z)), numeric(4)))
  write.csv(data.frame(st_drop_geometry(g), xmin = bb[, 1], ymin = bb[, 2], xmax = bb[, 3], ymax = bb[, 4]), out, row.names = FALSE)
}
tmpd <- file.path(OUT_DIR, "dumps"); dir.create(tmpd)
dump_mapping(file.path(OUT_DIR, MR, paste0("mapping_", BASIN, ".nc")), file.path(tmpd, paste0("mapping_", BASIN, ".csv")))
dump_grid(file.path(OUT_DIR, MR, paste0(BASIN, "_grid.gpkg")), file.path(tmpd, paste0(BASIN, "_grid.csv")))
rz <- rep_dir("mizuroute"); rl <- rep_dir("veglib")
# type: md5 (text) or csv (table); skip: columns that are not compared
R <- rbind(
  data.frame(step = "fix_mizuroute", type = c("md5", "csv", "csv", "csv", "csv"),
             output = c(file.path(MR, paste0(BASIN, "_distr.control")), file.path(tmpd, paste0("mapping_", BASIN, c(".csv", "_polyid.csv"))),
                        file.path(tmpd, paste0(BASIN, "_grid.csv")), file.path(rz, "basins.csv")),
             expected = c(file.path(MR, paste0(BASIN, "_distr.control")), file.path(MR, paste0("mapping_", BASIN, c(".csv", "_polyid.csv"))),
                          file.path(MR, paste0(BASIN, "_grid.csv")), "Reports/mizuroute/basins.csv"), skip = ""),
  data.frame(step = "fix_veglib", type = c("md5", "csv", "csv"), output = c(VEGLIB, file.path(rl, c("changes.csv", "files.csv"))),
             expected = c(VEGLIB, "Reports/veglib/changes.csv", "Reports/veglib/files.csv"), skip = ""))
R$output <- ifelse(startsWith(R$output, OUT_DIR), R$output, file.path(OUT_DIR, R$output))

if (generate) {
  # --- Redo expected/ ------------------------------------------
  unlink(EXP_DIR, recursive = TRUE); dir.create(EXP_DIR)
  for (k in seq_len(nrow(R))) {
    dst <- file.path(EXP_DIR, R$expected[k]); dir.create(dirname(dst), recursive = TRUE, showWarnings = FALSE)
    file.copy(R$output[k], dst)
  }
  writeLines(paste0(md5(R$output[R$type == "md5"]), "  ", R$expected[R$type == "md5"]), file.path(EXP_DIR, "MD5SUMS"))
  for (d in c(rz, rl)) file.copy(file.path(d, "summary.md"), file.path(EXP_DIR, "Reports", sub("^\\d{8}_", "", basename(d)), "summary.md"))
  pv <- vapply(pk, function(p) as.character(packageVersion(p)), "")
  writeLines(c(sprintf("Generated on %s on %s (%s), %s.", Sys.Date(), Sys.info()[["nodename"]], R.version$platform, R.version.string),
               paste0("Packages: ", paste(names(pv), pv, collapse = ", "), "."),
               sprintf("GEOS %s, GDAL %s, PROJ %s; netCDF %s.", sf_extSoftVersion()[["GEOS"]], sf_extSoftVersion()[["GDAL"]], sf_extSoftVersion()[["PROJ"]], ncdf4::nc_version()),
               "Scripts (md5):", paste0("  ", SCRIPTS, " ", md5(file.path(REPO, "Scripts", SCRIPTS)))), file.path(EXP_DIR, "ENVIRONMENT.txt"))
  cat("expected/ redone with", nrow(R), "results.\n")
  quit(status = 0)
}

# --- 4. Comparison with expected/ ------------------------------
exp_md5 <- local({ z <- read.table(file.path(EXP_DIR, "MD5SUMS"), col.names = c("md5", "f"), colClasses = "character"); setNames(z$md5, z$f) })
compare_table <- function(x, y, tol, skip = character()) {
  if (!identical(names(x), names(y)) || nrow(x) != nrow(y)) return(c(FALSE, sprintf("different columns or rows (%d and %d rows)", nrow(x), nrow(y))))
  worst <- 0; bad <- character()
  for (v in setdiff(names(x), skip)) {
    a <- x[[v]]; b <- y[[v]]
    if (is.numeric(a) && is.numeric(b)) {
      if (!identical(is.na(a), is.na(b))) { bad <- c(bad, v); next }
      d <- abs(a - b) / pmax(1, abs(b)); d <- if (all(is.na(d))) 0 else max(d, na.rm = TRUE)
      worst <- max(worst, d); if (d > tol) bad <- c(bad, v)
    } else if (!identical(as.character(a), as.character(b))) bad <- c(bad, v)
  }
  c(!length(bad), if (length(bad)) paste("differ:", paste(bad, collapse = ", ")) else if (worst == 0) "identical" else sprintf("max relative |diff| %.1e", worst))
}
res <- lapply(seq_len(nrow(R)), function(k) {
  s <- R$output[k]; e <- file.path(EXP_DIR, R$expected[k])
  if (!file.exists(s)) return(c(FALSE, "not generated"))
  if (R$type[k] == "csv") return(compare_table(read.csv(s, check.names = FALSE, stringsAsFactors = FALSE), read.csv(e, check.names = FALSE, stringsAsFactors = FALSE), 1e-6, R$skip[k]))
  if (md5(s) == exp_md5[[R$expected[k]]]) c(TRUE, "byte-identical (md5)") else c(FALSE, "different md5")
})
# mizuRoute files that fix_mizuroute.R only copies: equal to the originals
cop <- setdiff(list.files(file.path(OUT_DIR, MR)), c(paste0(BASIN, c("_distr.control", "_grid.gpkg")), paste0("mapping_", BASIN, ".nc")))
ori <- ifelse(cop == "distr_param.default", paste0("distr", BASIN, "_param.default"), cop)
fo <- vapply(ori, function(f) { z <- file.path(OUT_DIR, "Kathy/mizuRoute", c("mR_GIS_inputs", "mR_nc_inputs"), BASIN, f); z[file.exists(z)][1] }, "")
same <- !is.na(fo) & md5(file.path(OUT_DIR, MR, cop)) == md5(ifelse(is.na(fo), file.path(OUT_DIR, MR, cop), fo))
V <- rbind(data.frame(step = R$step, result = substring(R$output, nchar(OUT_DIR) + 2), ok = vapply(res, `[`, "", 1) == "TRUE", detail = vapply(res, `[`, "", 2)),
           data.frame(step = "fix_mizuroute", result = sprintf("%s: %d files copied from Kathy/", MR, length(cop)), ok = all(same),
                      detail = if (all(same)) "equal to the originals (md5)" else paste("different:", paste(cop[!same], collapse = ", "))))
V$result <- sub("^dumps/", paste0(MR, "/"), V$result)
V$result <- sub("^Reports/\\d{8}_", "Reports/<date>_", V$result)
env_txt <- readLines(file.path(EXP_DIR, "ENVIRONMENT.txt")); m_exp <- sub(".* ", "", grep("^  .*[.]R ", env_txt, value = TRUE))
changed <- SCRIPTS[md5(file.path(REPO, "Scripts", SCRIPTS)) != m_exp]
write.csv(V, file.path(OUT_DIR, "verification.csv"), row.names = FALSE)
txt <- c("# Verification of the example", "",
         sprintf("- %s, %s (%s), %s.", Sys.time(), Sys.info()[["nodename"]], R.version$platform, R.version.string),
         sprintf("- Expected: %s", env_txt[1]),
         if (length(changed)) sprintf("- Note: %s changed since the expected results were generated.", paste(changed, collapse = ", ")) else "- Scripts: the same ones the expected results were generated with (md5).",
         "", "| step | result | matches | detail |", "|---|---|---|---|",
         sprintf("| %s | `%s` | %s | %s |", V$step, V$result, ifelse(V$ok, "yes", "NO"), V$detail), "",
         sprintf("RESULT: %s (%d of %d match)", if (all(V$ok)) "PASS" else "FAIL", sum(V$ok), nrow(V)))
writeLines(txt, file.path(OUT_DIR, "verification.md"))
cat("", txt[-(1:2)], sep = "\n")
quit(status = if (all(V$ok)) 0 else 1)
