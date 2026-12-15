#!/usr/bin/env Rscript
# ============================================================
# fix_veglib.R -- default rarc and rmin in the VegLib files of the basins (2026-12-05).
#
# What it fixes and why: the research group's VegLib files (Kathy/VIC/<b>/VegLib.txt, which
# VegParams.R copies to 03_VegParams/<b>/VegLib_<b>.txt) carry rarc and rmin of the canopy
# classes (1-5 and 8) calibrated per basin with the bounds swapped (rarc 50-350 s/m, rmin
# 2-50 s/m). As VIC adds rarc to the canopy resistance, in 111 of the 120 basins the forest ET
# was underestimated (veglib_defaults.R). User decision
# (2026-12-05): do not calibrate rarc or rmin, and use those of the default vegetation
# library. Detail, source and table in Scripts/veglib_defaults.R.
#
# Criterion (veglib_defaults()): rarc/rmin of the UW-Hydro NLDAS library (UMD classes)
# in the equivalent IGBP class of the group:
#   1-4 forests 60/150; 5 mixed 60/140; 8 woody savannas (woodland) 60/125;
#   6-7 shrublands 50/135, 9 savannas (wooded grassland) 40/125 and 12 cropland 25/60 (the
#   same the group already had); 10 grasslands 25/50 (the group had 25/110);
#   11 water, 13 urban, 14 mosaic and 15 snow have no UMD class: unchanged.
# Only columns 3 (Rarc) and 4 (Rmin) change; the rest of the file stays identical byte for
# byte (LAI, albedo, roughness, displacement, wind_h, RGL, attenuations, comments).
#
# Inputs: Kathy/VIC/<b>/VegLib.txt (the group's original; never modified).
# Outputs: 03_VegParams/<b>/VegLib_<b>.txt.
# Idempotent: it always starts from the original in Kathy/; a VegLib already corrected is not touched.
# Checks before writing: header, 15 classes of 58 columns with the expected names and
# OvrStry; and that the current VegLib is the group's, the corrected one or does not exist (if it is
# something else, someone changed it by hand: it aborts, unless FORCE=1).
#
# Backup: the VegLib files that are replaced are saved in
#   _backup/veglib_pre_rarc_rmin_<YYYYMMDD>.tar.gz
# (on 2026-12-05 the 120 were identical to those of Kathy/, checked with cmp).
# Revert: tar -xzf that file from the root, or copy those of Kathy/ again (VegParams.R).
# Note: VegParams.R copies the group's VegLib again; this script has to be run afterwards.
# make_vic_globals.R warns (without stopping) if a VegLib does not have these rarc/rmin.
#
# Report: Reports/<YYYYMMDD>_veglib/{summary.md, changes.csv, files.csv, values.csv}
#
# Usage (from the project root):
#   Rscript Scripts/fix_veglib.R                      # all the basins with a VegLib in Kathy/VIC
#   BASINS=4703002,8106001 Rscript Scripts/fix_veglib.R
#   DRY_RUN=1 Rscript Scripts/fix_veglib.R            # report only (report *_dryrun)
# Verify: Rscript Scripts/tests/test_fix_veglib.R (independent comparison with
# Kathy/ and mutants).
# ============================================================

script_dir <- dirname(normalizePath(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE)[1])))
source(file.path(script_dir, "veglib_defaults.R"))

dry_run <- Sys.getenv("DRY_RUN") == "1"
force <- Sys.getenv("FORCE") == "1"
today <- format(Sys.Date(), "%Y%m%d")
tab <- veglib_defaults()
md5 <- function(f) unname(tools::md5sum(f))

basins <- trimws(strsplit(Sys.getenv("BASINS"), ",")[[1]]); basins <- basins[nzchar(basins)]
if (!length(basins)) {
  basins <- basename(dirname(list.files("Kathy/VIC", "^VegLib\\.txt$", recursive = TRUE, full.names = TRUE)))
  basins <- basins[grepl("^[0-9]+$", basins)]
}
if (!length(basins)) stop("No basins with Kathy/VIC/<b>/VegLib.txt (run from the project root)")

# --- 1. Original, corrected and status of the current VegLib -------
analyze <- function(b) {
  orig <- file.path("Kathy/VIC", b, "VegLib.txt")
  dest <- file.path("03_VegParams", b, paste0("VegLib_", b, ".txt"))
  if (!file.exists(orig)) stop(b, ": missing ", orig)
  x <- readLines(orig, warn = FALSE)
  if (!startsWith(x[1], "Class\tOvrStry\tRarc\tRmin\t")) stop(b, ": unexpected header in ", orig)
  r <- strsplit(x[-1], "\t", fixed = TRUE)
  if (length(r) != nrow(tab) || any(lengths(r) != 58)) stop(b, ": expected 15 classes of 58 columns in ", orig)
  if (!identical(vapply(r, `[`, "", 1), as.character(tab$class)) || !identical(vapply(r, `[`, "", 58), tab$name))
    stop(b, ": classes or names different from the expected ones in ", orig)
  if (!identical(as.numeric(vapply(r, `[`, "", 2)), tab$overstory)) stop(b, ": OvrStry different from the expected one in ", orig)
  n <- r
  d <- which(!is.na(tab$rarc))
  for (k in d) { n[[k]][3] <- format(tab$rarc[k]); n[[k]][4] <- format(tab$rmin[k]) }
  y <- c(x[1], vapply(n, paste, "", collapse = "\t"))
  # Only columns 3 and 4 change
  for (k in seq_along(r)) if (!identical(r[[k]][-(3:4)], n[[k]][-(3:4)])) stop(b, ": another column would change (class ", k, ")")
  status <- if (!file.exists(dest)) "missing" else {
    a <- readLines(dest, warn = FALSE)
    if (identical(a, y)) "corrected" else if (identical(a, x)) "group" else "other"
  }
  chg <- data.frame(basin = b, class = tab$class, name = tab$name, umd_class = tab$umd_class,
                    rarc_before = as.numeric(vapply(r, `[`, "", 3)), rmin_before = as.numeric(vapply(r, `[`, "", 4)),
                    rarc_after = as.numeric(vapply(n, `[`, "", 3)), rmin_after = as.numeric(vapply(n, `[`, "", 4)))
  chg$changes <- chg$rarc_before != chg$rarc_after | chg$rmin_before != chg$rmin_after
  list(b = b, orig = orig, dest = dest, y = y, status = status, chg = chg)
}
A <- lapply(basins, analyze)
st <- vapply(A, `[[`, "", "status")
cat(sprintf("VegLib checked: %d | the group's (corrected now): %d | missing (written now): %d | already corrected: %d | other: %d\n",
            length(A), sum(st == "group"), sum(st == "missing"), sum(st == "corrected"), sum(st == "other")))
if (any(st == "other") && !force)
  stop("VegLib different from the group's original and from the corrected one (changed by hand?): ",
       paste(vapply(A[st == "other"], `[[`, "", "dest"), collapse = ", "), ". Check it; FORCE=1 replaces it anyway.")
to_write <- st != "corrected"
if (!dry_run && !any(to_write)) { cat("Nothing to change: all the VegLib files already have the default rarc/rmin (no report written).\n"); quit(status = 0) }

# --- 2. Backup and atomic writing ---------------------------
bk <- NA_character_
if (!dry_run) {
  repl <- vapply(A[to_write & st != "missing"], `[[`, "", "dest")
  if (length(repl)) {
    dir.create("_backup", showWarnings = FALSE)
    bk <- file.path("_backup", paste0("veglib_pre_rarc_rmin_", today, ".tar.gz"))
    if (file.exists(bk)) bk <- file.path("_backup", paste0("veglib_pre_rarc_rmin_", format(Sys.time(), "%Y%m%d_%H%M%S"), ".tar.gz"))
    if (system2("tar", c("-czf", bk, repl)) != 0) stop("Could not create the backup ", bk)
    cat("Backup:", bk, "(", length(repl), "files )\n")
  }
  for (a in A[to_write]) {
    dir.create(dirname(a$dest), recursive = TRUE, showWarnings = FALSE)
    tmp <- paste0(a$dest, ".tmp_", Sys.getpid())
    writeLines(a$y, tmp)
    if (!file.rename(tmp, a$dest)) { unlink(tmp); stop("Could not write ", a$dest) }
  }
}

# --- 3. Verification -----------------------------------------
ver <- if (dry_run) NULL else vapply(A, function(a) {
  ch <- check_veglib_defaults(a$dest, tab)
  ok <- ch$ok && identical(readLines(a$dest, warn = FALSE), a$y)
  if (!ok) message("FAIL ", a$dest, ": ", ch$msg)
  ok
}, TRUE)
if (!dry_run && !all(ver)) stop("The verification failed in ", sum(!ver), " VegLib files")

# --- 4. Report -----------------------------------------------
out <- file.path("Reports", paste0(today, "_veglib", if (dry_run) "_dryrun"))
dir.create(out, recursive = TRUE, showWarnings = FALSE)
C <- do.call(rbind, lapply(A, `[[`, "chg"))
write.csv(C, file.path(out, "changes.csv"), row.names = FALSE)
F <- data.frame(basin = basins, file = vapply(A, `[[`, "", "dest"), status_before = st, written = to_write & !dry_run,
                md5_original = md5(vapply(A, `[[`, "", "orig")),
                md5_current = if (dry_run) NA else md5(vapply(A, `[[`, "", "dest")))
write.csv(F, file.path(out, "files.csv"), row.names = FALSE)
write.csv(tab, file.path(out, "values.csv"), row.names = FALSE, na = "")
cs <- C[C$changes, ]
range_str <- function(cl) { z <- C[C$class %in% cl, ]; sprintf("rarc %s-%s, rmin %s-%s", format(min(z$rarc_before)), format(max(z$rarc_before)),
                                                          format(min(z$rmin_before)), format(max(z$rmin_before))) }
txt <- c("# Default rarc and rmin in the VegLib files (fix_veglib.R)", "",
  sprintf("- Date: %s. Machine: %s. Command: `%sRscript Scripts/fix_veglib.R`%s.", Sys.time(), Sys.info()[["nodename"]],
          if (nzchar(Sys.getenv("BASINS"))) paste0("BASINS=", Sys.getenv("BASINS"), " ") else "", if (dry_run) " (DRY_RUN=1: nothing was written)" else ""),
  sprintf("- Scripts: `Scripts/fix_veglib.R` (md5 %s), `Scripts/veglib_defaults.R` (md5 %s).",
          md5(file.path(script_dir, "fix_veglib.R")), md5(file.path(script_dir, "veglib_defaults.R"))),
  "- Criterion: rarc/rmin of the UW-Hydro NLDAS library (VIC_sample_data, classic/Stehekin/parameters/Stehekin_veglib.txt) in the equivalent IGBP class; table in `values.csv` and in `Scripts/veglib_defaults.R`. Only columns 3 and 4 change.",
  sprintf("- VegLib: %d basins; the group's %d, missing %d, already corrected %d, other %d. Written: %d.", length(A), sum(st == "group"),
          sum(st == "missing"), sum(st == "corrected"), sum(st == "other"), sum(F$written)),
  sprintf("- Backup: %s.", if (is.na(bk)) "none (nothing to replace)" else paste0("`", bk, "`")),
  sprintf("- Values that change: %d of %d (class x basin). Before, in the canopy classes (1-5 and 8): %s; grasslands (10): %s.",
          nrow(cs), nrow(C), range_str(c(1:5, 8)), range_str(10)),
  sprintf("- Classes that change in some basin: %s.", paste(sort(unique(cs$class)), collapse = ", ")),
  sprintf("- Verification (structure, default rarc/rmin and file identical to the expected one): %s.",
          if (dry_run) "not applicable (DRY_RUN)" else if (all(ver)) sprintf("OK in the %d VegLib files", length(ver)) else "FAIL"),
  "- Detail: `changes.csv` (every class of every basin, before and after), `files.csv` (status and md5 of every VegLib).",
  "- Independent test: `Rscript Scripts/tests/test_fix_veglib.R`.")
writeLines(txt, file.path(out, "summary.md")); cat(txt, sep = "\n")
