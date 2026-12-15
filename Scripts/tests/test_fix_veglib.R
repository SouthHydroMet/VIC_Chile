#!/usr/bin/env Rscript
# ============================================================
# test_fix_veglib.R -- test of fix_veglib.R (default rarc and rmin, 2026-12-05).
#
# Independent check: it does not use veglib_defaults.R. It has its own copy of the values
# of the NLDAS library of UW-Hydro (Stehekin_veglib.txt of VIC_sample_data, UMD classes)
# in the equivalent IGBP class, and compares each fixed VegLib with the original of the
# research group as text:
#   - same lines and same header;
#   - in each class, every column except 3 (Rarc) and 4 (Rmin) equal as text;
#   - Rarc and Rmin equal to the defaults (or to the original in water, urban, mosaic and snow).
# Parts:
#   1. the VegLib files of the project (03_VegParams/<b>/VegLib_<b>.txt) against Kathy/VIC/<b>/VegLib.txt;
#   2. fix_veglib.R in a temporary root with 2 basins: DRY_RUN does not write, the run
#      writes and backs up, the second run changes nothing (idempotent) and a VegLib
#      changed by hand makes it abort;
#   3. mutants: the check has to detect 6 planted errors.
#
# Usage (from the root of the project, with Kathy/):
#   Rscript Scripts/tests/test_fix_veglib.R
# Exits with 1 if anything fails.
# ============================================================

script_dir <- dirname(normalizePath(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE)[1])))
scripts <- dirname(script_dir)
failures <- character()
chk <- function(ok, msg) { cat(sprintf("  [%s] %s\n", if (isTRUE(ok)) "ok" else "FAIL", msg)); if (!isTRUE(ok)) failures <<- c(failures, msg) }

# Expected values (own copy; NA = the one of the research group stays)
EXPECTED_RARC <- c(60, 60, 60, 60, 60, 50, 50, 60, 40, 25, NA, 25, NA, NA, NA)
EXPECTED_RMIN <- c(150, 150, 150, 150, 140, 135, 135, 125, 125, 50, NA, 60, NA, NA, NA)

# Compares a fixed VegLib with its original; returns "" if it is right, or the problem
compare <- function(orig, corr) {
  x <- readLines(orig, warn = FALSE); y <- readLines(corr, warn = FALSE)
  if (length(x) != length(y)) return("another number of lines")
  if (!identical(x[1], y[1])) return("another header")
  if (length(x) != 16) return("not 15 classes")
  for (k in 1:15) {
    a <- strsplit(x[k + 1], "\t", fixed = TRUE)[[1]]; b <- strsplit(y[k + 1], "\t", fixed = TRUE)[[1]]
    if (length(a) != length(b) || !identical(a[-(3:4)], b[-(3:4)])) return(sprintf("class %d: another column changes", k))
    er <- if (is.na(EXPECTED_RARC[k])) as.numeric(a[3]) else EXPECTED_RARC[k]
    em <- if (is.na(EXPECTED_RMIN[k])) as.numeric(a[4]) else EXPECTED_RMIN[k]
    if (as.numeric(b[3]) != er || as.numeric(b[4]) != em) return(sprintf("class %d: rarc/rmin %s/%s, expected %g/%g", k, b[3], b[4], er, em))
  }
  # Bytes: LF line endings and final newline, as the original
  if (!identical(readBin(corr, "raw", 1e6)[file.size(corr)], as.raw(10)) || any(readBin(corr, "raw", 1e6) == as.raw(13))) return("different line endings")
  ""
}

# --- 1. VegLib files of the project ---------------------------
cat("1. VegLib files of the project against the originals of the research group\n")
bk_basins <- basename(dirname(list.files("Kathy/VIC", "^VegLib\\.txt$", recursive = TRUE, full.names = TRUE)))
bk_basins <- bk_basins[grepl("^[0-9]+$", bk_basins)]
if (!length(bk_basins)) stop("Run from the root of the project, with Kathy/")
res <- vapply(bk_basins, function(b) {
  d <- file.path("03_VegParams", b, paste0("VegLib_", b, ".txt"))
  if (!file.exists(d)) "does not exist" else compare(file.path("Kathy/VIC", b, "VegLib.txt"), d)
}, "")
chk(all(res == ""), sprintf("%d VegLib files fixed as expected%s", sum(res == ""),
                            if (any(res != "")) paste0("; with problems: ", paste(names(res)[res != ""], res[res != ""], sep = ": ", collapse = "; ")) else ""))

# --- 2. fix_veglib.R in a temporary root ----------------------
cat("2. fix_veglib.R in a temporary root (2 basins)\n")
tmp <- tempfile("veglib_"); dir.create(tmp)
two <- head(bk_basins, 2)
for (b in two) {
  dir.create(file.path(tmp, "Kathy/VIC", b), recursive = TRUE); dir.create(file.path(tmp, "03_VegParams", b), recursive = TRUE)
  file.copy(file.path("Kathy/VIC", b, "VegLib.txt"), file.path(tmp, "Kathy/VIC", b, "VegLib.txt"))
  file.copy(file.path("Kathy/VIC", b, "VegLib.txt"), file.path(tmp, "03_VegParams", b, paste0("VegLib_", b, ".txt")))
}
run_fix <- function(env = character()) {
  wd <- setwd(tmp); on.exit(setwd(wd))
  out <- suppressWarnings(system2(file.path(R.home("bin"), "Rscript"), file.path(scripts, "fix_veglib.R"), stdout = TRUE, stderr = TRUE,
                                  env = c(paste0("BASINS=", paste(two, collapse = ",")), env)))
  list(st = if (is.null(attr(out, "status"))) 0L else attr(out, "status"), out = out)
}
dest <- file.path(tmp, "03_VegParams", two, paste0("VegLib_", two, ".txt"))
m0 <- tools::md5sum(dest)
r <- run_fix("DRY_RUN=1")
chk(r$st == 0 && identical(tools::md5sum(dest), m0) && dir.exists(file.path(tmp, "Reports", paste0(format(Sys.Date(), "%Y%m%d"), "_veglib_dryrun"))),
    "DRY_RUN=1 writes nothing and leaves the *_dryrun report")
r <- run_fix()
ok2 <- vapply(seq_along(two), function(i) compare(file.path(tmp, "Kathy/VIC", two[i], "VegLib.txt"), dest[i]) == "", TRUE)
bk <- list.files(file.path(tmp, "_backup"), "^veglib_pre_rarc_rmin_.*\\.tar\\.gz$", full.names = TRUE)
chk(r$st == 0 && all(ok2), "the run fixes the 2 VegLib files")
chk(length(bk) == 1 && setequal(system2("tar", c("-tzf", bk), stdout = TRUE), file.path("03_VegParams", two, paste0("VegLib_", two, ".txt"))),
    "backs up the 2 replaced VegLib files")
m1 <- tools::md5sum(dest)
r <- run_fix()
chk(r$st == 0 && identical(tools::md5sum(dest), m1) && any(grepl("Nothing to change", r$out)), "the second run changes nothing (idempotent)")
x <- readLines(dest[1]); x[3] <- sub("\t60\t150\t", "\t61\t150\t", x[3]); writeLines(x, dest[1])
r <- run_fix()
chk(r$st != 0 && any(grepl("changed by hand", r$out)), "aborts if a VegLib was changed by hand")
unlink(tmp, recursive = TRUE)

# --- 3. Mutants -----------------------------------------------
cat("3. Mutants (the check has to detect them)\n")
b <- bk_basins[1]; orig <- file.path("Kathy/VIC", b, "VegLib.txt")
good <- file.path("03_VegParams", b, paste0("VegLib_", b, ".txt"))
if (compare(orig, good) != "") stop("The VegLib of ", b, " is not fixed: the mutants cannot be built")
y <- readLines(good)
mut <- function(name, f) { z <- tempfile(); f(z); r <- compare(orig, z); unlink(z)
  chk(r != "", sprintf("mutant '%s' detected (%s)", name, if (r == "") "not detected" else r)) }
set_field <- function(line, k, v) { a <- strsplit(line, "\t", fixed = TRUE)[[1]]; a[k] <- v; paste(a, collapse = "\t") }
mut("rarc and rmin swapped in class 1", function(z) { w <- y; w[2] <- set_field(set_field(w[2], 3, "150"), 4, "60"); writeLines(w, z) })
mut("woody savanna (8) with the calibrated values", function(z) { w <- y; o <- strsplit(readLines(orig)[9], "\t")[[1]]; w[9] <- set_field(set_field(w[9], 3, o[3]), 4, o[4]); writeLines(w, z) })
mut("grassland (10) at 25/110", function(z) { w <- y; w[11] <- set_field(w[11], 4, "110"); writeLines(w, z) })
mut("changes the January LAI of class 2", function(z) { w <- y; w[3] <- set_field(w[3], 5, "9.9"); writeLines(w, z) })
mut("CRLF line endings", function(z) writeBin(charToRaw(paste0(paste(y, collapse = "\r\n"), "\r\n")), z))
mut("class 15 is missing", function(z) writeLines(y[-16], z))

cat(if (length(failures)) sprintf("RESULT: FAIL (%d)\n", length(failures)) else "RESULT: PASS\n")
quit(status = if (length(failures)) 1 else 0)
