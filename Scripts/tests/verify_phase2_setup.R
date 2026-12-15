#!/usr/bin/env Rscript
# ============================================================
# verify_phase2_setup.R -- check of the calibration set-up of
# phase 2 with real trials (2026-10-15, requested by the user).
#
# Usage (from ~/Tesis; the .sh loads machine.env and experiment E2):
#   bash Scripts/tests/verify_phase2_setup.sh [BASIN] [HRU_JOBS]
#
# 1. Periods of the 120 basins (v2 Excel file against v1 and against what was decided).
# 2. Bounds: param_bounds_phase2_dist.csv against the decided table
#    (Sepulveda et al. 2022, Table 3; the B of the albedo, from Vasquez) and the
#    log10 search space. If the GA record of the basin exists,
#    that everything evaluated is within the bounds and consistent.
# 2b. mizuRoute mappings of the 120 basins (2026-10-28): every
#    sub-basin of the network, no padding rows, weights that sum to 1, regular
#    grid and every VIC cell routed; in the trial, that the grid of
#    totalRunoff matches the mapping.
# 3. Real trials of the basin (run_one_trial.sh): one base set and 7
#    variants (each of the 5 albedos; superparameters of INFILT; of
#    DEPTH_3). Checks that:
#    - each parameter reaches its column of the soil file or its line of the Globals file,
#      and the other columns do not change;
#    - INFILT and DEPTH_3 per cell follow the regularization formula, with
#      PC1 and bedrock normalized here independently;
#    - changing each parameter changes the VIC outputs and the metric.
# 4. Periods inside the pipeline: Globals, VIC outputs, mizuRoute config
#    and metrics, and 09_final_metrics.R.
# Exits with code 1 if any check fails.
# ============================================================

root <- Sys.getenv("ROOT_DIR")
if (!nzchar(root)) stop("ROOT_DIR is missing (use verify_phase2_setup.sh)")
args <- commandArgs(trailingOnly = TRUE)
basin <- if (length(args) >= 1) args[1] else "4703002"
jobs  <- if (length(args) >= 2) args[2] else "8"
scripts <- file.path(root, "Scripts")

suppressPackageStartupMessages(source(file.path(scripts, "calibration_common.R")))
source(file.path(scripts, "metrics_lib.R"))

n_fail <- 0
check <- function(ok, msg) {
  ok <- isTRUE(all(ok))
  cat(sprintf("%s %s\n", if (ok) "PASS" else "FAIL", msg))
  if (!ok) n_fail <<- n_fail + 1
  invisible(ok)
}
same <- function(a, b, rel = 1e-8) {
  a <- as.numeric(a); b <- as.numeric(b)
  length(a) == length(b) && all(abs(a - b) <= rel * pmax(1, abs(b)))
}
D <- function(x) as.Date(x)

# ============================================================
cat("\n== 1. Periods of the 120 basins\n")
# ============================================================
f_v2 <- Sys.getenv("PERIODS_FILE", unset = file.path(root, "Basin_dates_to_run_v2.xlsx"))
f_v1 <- file.path(root, "Basin_dates_to_run_v1.xlsx")
basins <- trimws(readLines(file.path(scripts, "hpc", "basin_list_120.txt")))
basins <- basins[nzchar(basins) & !startsWith(basins, "#")]

per <- do.call(rbind, lapply(basins, function(b) {
  g <- function(f, nm) tryCatch(get_basin_period(f, b, nm), error = function(e) list(start_date = NA, end_date = NA))
  cal <- g(f_v2, "calib"); e1 <- g(f_v2, "eval"); e2 <- g(f_v2, "eval2"); md <- g(f_v2, "mod")
  c1 <- g(f_v1, "calib"); v1e <- g(f_v1, "eval")
  data.frame(basin = b,
             calib_start = cal$start_date, calib_end = cal$end_date,
             eval1_start = e1$start_date, eval1_end = e1$end_date,
             eval2_start = e2$start_date, eval2_end = e2$end_date,
             mod_start = md$start_date, mod_end = md$end_date,
             v1_calib_start = c1$start_date, v1_calib_end = c1$end_date,
             v1_eval_start = v1e$start_date)
}))
check(nrow(per) == 120 && !anyNA(per[, c("calib_start", "calib_end", "eval1_start", "eval1_end", "eval2_start", "eval2_end", "mod_start", "mod_end")]),
      sprintf("the %d basins have calib, eval1, eval2 and mod in the v2 Excel file", nrow(per)))
check(per$mod_start == D("1998-04-01") & per$mod_end == D("2019-03-31"), "mod = 1998-04-01 to 2019-03-31 in all")
check(per$eval2_start == D("2018-04-01") & per$eval2_end == D("2019-03-31"), "eval2 = WY2018 (2018-04-01 to 2019-03-31) in all")
check(per$calib_start == per$v1_calib_start & per$calib_end == per$v1_calib_end, "calib v2 = calib v1 in all")
check(per$calib_end + 1 == per$eval2_start, "calib ends the day before eval2 in all")
check(per$eval1_end + 1 == per$calib_start, "eval1 ends the day before calib in all")
check(per$eval1_start == pmax(D("2001-04-01"), per$v1_eval_start), "eval1 starts at max(2001-04-01, eval v1) in all")
check(per$eval1_end - per$eval1_start >= 364, "eval1 lasts at least one year in all")
check(per$eval1_start - per$mod_start >= 3 * 365, "at least 3 years of spin-up before eval1 in all")
cat("Start of calib (year: basins):", paste(names(table(format(per$calib_start, "%Y"))), table(format(per$calib_start, "%Y")), sep = ":", collapse = "  "), "\n")
pb <- per[per$basin == basin, ]
cat(sprintf("%s: mod %s to %s | eval1 %s to %s | calib %s to %s | eval2 %s to %s\n", basin,
            pb$mod_start, pb$mod_end, pb$eval1_start, pb$eval1_end, pb$calib_start, pb$calib_end, pb$eval2_start, pb$eval2_end))

# ============================================================
cat("\n== 2. Parameter bounds\n")
# ============================================================
# Decided table (SESSION_LOG.md, 2026-10-12): Sepulveda et al. 2022, Table 3,
# except the B of the albedo (script of Vasquez) and the superparameters of the
# regularization. log10 = same parameters as Vasquez.
ref <- data.frame(
  parameter = c("INFILT_BASE", "INFILT_DXFRAC", "INFILT_EXP", "Ds", "Ds_MAX", "Ws", "Ksat",
                "DEPTH_1", "DEPTH_2_DELTA", "DEPTH_3_BASE", "DEPTH_3_DXFRAC", "DEPTH_3_EXP",
                "EXPT", "SNOW_ROUGHNESS", "MIN_RAIN_TEMP", "TEMP_RANGE", "NEW_SNOW_ALB",
                "SNOW_ALB_ACCUM_A", "SNOW_ALB_ACCUM_B", "SNOW_ALB_THAW_A", "SNOW_ALB_THAW_B"),
  lower = c(0.001, 0, -5, 5e-5, 1, 9e-4, 1, 0.01, 0.1, 0.1, 0, -5, 5, 1e-4, -1.5, 0.5, 0.7, 0.88, 0.1, 0.66, 0.1),
  upper = c(0.4, 1, 5, 1, 50, 1, 1e4, 0.5, 4, 4, 1, 5, 30, 0.01, 0, 1.5, 0.99, 0.99, 0.99, 0.98, 0.99),
  transform = c("log10", "none", "none", "log10", "log10", "log10", "log10", "log10", "none", "none",
                "none", "none", "none", "log10", "none", "none", "none", "none", "none", "none", "none"),
  stringsAsFactors = FALSE)
f_bounds <- Sys.getenv("PARAM_BOUNDS_FILE")
bounds <- read_param_bounds(f_bounds)
cat("File:", f_bounds, "\n")
check(nrow(bounds) == 21 && setequal(bounds$parameter, ref$parameter), "21 parameters, the same as in the decided table")
m <- match(ref$parameter, bounds$parameter)
check(same(bounds$lower[m], ref$lower, 1e-12) && same(bounds$upper[m], ref$upper, 1e-12), "limits equal to the decided table")
check(identical(bounds$transform[m], ref$transform), "log10 search exactly in INFILT_BASE, Ds, Ds_MAX, Ws, Ksat, DEPTH_1 and SNOW_ROUGHNESS")
sb <- search_bounds(bounds)
check(same(to_physical(sb$lower, bounds), bounds$lower, 1e-12) && same(to_physical(sb$upper, bounds), bounds$upper, 1e-12),
      "the GA search space maps back exactly to the physical limits")
check(same(PHYSICAL_PARAM_LIMITS$INFILT, c(0.001, 0.4), 1e-12) && same(PHYSICAL_PARAM_LIMITS$DEPTH_3, c(0.1, 4), 1e-12),
      "physical limits of the regularization: INFILT [0.001, 0.4] and DEPTH_3 [0.1, 4]")

for (e in c("E1_Q_dist", "E2_QET_dist")) {
  f_h <- file.path(root, "08_Calibration", "GA", e, basin, "results", "eval_history.csv")
  if (!file.exists(f_h)) { cat("(no GA record in", f_h, ")\n"); next }
  h <- read.csv(f_h)
  okp <- sapply(seq_len(nrow(bounds)), function(i) {
    v <- h[[bounds$parameter[i]]]
    all(v >= bounds$lower[i] * (1 - 1e-9) - 1e-12 & v <= bounds$upper[i] * (1 + 1e-9) + 1e-12, na.rm = TRUE)
  })
  fin <- is.finite(h$objective)
  cat(sprintf("GA record %s/%s: %d evaluations in %d generations, %d failed\n",
              e, basin, nrow(h), length(unique(h$generation)), sum(!fin)))
  check(all(okp), sprintf("%s: the 21 parameters of every evaluation are within the bounds", e))
  hv <- h[fin, ]
  check(same(hv$DEPTH_2, hv$DEPTH_1 + hv$DEPTH_2_DELTA, 1e-6) && same(hv$MAX_SNOW_TEMP, hv$MIN_RAIN_TEMP + hv$TEMP_RANGE, 1e-6),
        sprintf("%s: DEPTH_2 = DEPTH_1 + DELTA and MAX_SNOW_TEMP = MIN_RAIN_TEMP + TEMP_RANGE in what VIC received", e))
  check(all(hv$INFILT_min >= 0.001 - 1e-9 & hv$INFILT_max <= 0.4 + 1e-9 & hv$DEPTH_3_min >= 0.1 - 1e-9 & hv$DEPTH_3_max <= 4 + 1e-9),
        sprintf("%s: INFILT and DEPTH_3 per cell within [0.001, 0.4] and [0.1, 4]", e))
  if (any(!fin)) print(table(status = h$status[!fin], generation = h$generation[!fin]))
}

# ============================================================
cat("\n== 2b. mizuRoute mapping of the 120 basins (fix_mizuroute.R)\n")
suppressPackageStartupMessages(library(ncdf4))
mr_dir <- file.path(Sys.getenv("INPUT_ROOT", unset = root), "07_mizuRoute", "mR_nc_inputs")
basins120 <- trimws(readLines(file.path(scripts, "hpc", "basin_list_120.txt"))); basins120 <- basins120[nzchar(basins120) & !startsWith(basins120, "#")]
mp <- do.call(rbind, lapply(basins120, function(b) {
  n <- nc_open(file.path(mr_dir, b, paste0("mapping_", b, ".nc")))
  pid <- ncvar_get(n, "polyid"); ov <- ncvar_get(n, "overlaps"); idm <- ncvar_get(n, "IDmask"); w <- ncvar_get(n, "weight")
  ii <- ncvar_get(n, "i_index"); jj <- ncvar_get(n, "j_index"); lo <- ncvar_get(n, "longitude"); la <- ncvar_get(n, "latitude")
  hist <- ncatt_get(n, 0, "history")$value; nc_close(n)
  t <- nc_open(file.path(mr_dir, b, paste0("ntopo_", b, ".nc"))); hid <- ncvar_get(t, "HRUid"); nc_close(t)
  vic <- t(vapply(list.files(file.path(root, "02_SoilFiles", b), "^SoilFile_", full.names = TRUE),
                  function(x) scan(x, nmax = 4, quiet = TRUE)[3:4], numeric(2)))
  # The history attribute is data written in Spanish ("reconstruido por fix_mizuroute.R"): match only the script name
  data.frame(basin = b, rebuilt = grepl("fix_mizuroute", hist, fixed = TRUE),
             same_hru = setequal(pid, hid) && length(pid) == length(hid),
             ragged = all(ov > 0) && length(idm) == sum(ov) && all(idm == rep(pid, ov)),
             wsum = max(abs(tapply(w, idm, sum) - 1)),
             grid = diff(range(lo - (ii - 1) * 0.05)) < 1e-6 && diff(range(la + (jj - 1) * 0.05)) < 1e-6 && all(ii >= 1 & jj >= 1),
             vic_routed = all(paste(round(vic[, 2], 4), round(vic[, 1], 4)) %in% paste(round(lo, 4), round(la, 4))))
}))
check(all(mp$rebuilt), "the 120 mappings are rebuilt (fix_mizuroute in history)")
check(all(mp$same_hru), "the mapping has every sub-basin of the network (ntopo), including the first one of the gpkg")
check(all(mp$ragged), "every sub-basin touches at least one cell and there are no padding rows (overlaps = rows per sub-basin)")
check(all(mp$wsum < 1e-6), "the weights of each sub-basin sum to 1")
check(all(mp$grid), "the coordinates of the mapping form a regular 0.05-degree grid with i_index/j_index")
check(all(mp$vic_routed), "every cell that VIC simulates (02_SoilFiles) is in the mapping: it is routed")
if (!all(mp$rebuilt & mp$same_hru & mp$ragged & mp$grid & mp$vic_routed & mp$wsum < 1e-6)) print(mp[!(mp$rebuilt & mp$same_hru & mp$ragged & mp$grid & mp$vic_routed), ], row.names = FALSE)

# VegLib of each basin (2026-10-28): 03_VegParams/<b>/VegLib_<b>.txt, the one of the
# research group (Kathy/VIC/<b>/VegLib.txt, if the folder is on this machine)
vl <- file.path(Sys.getenv("INPUT_ROOT", unset = root), "03_VegParams", basins120, paste0("VegLib_", basins120, ".txt"))
check(all(file.exists(vl)), sprintf("the 120 basins have their VegLib_<b>.txt (missing: %s)", paste(basins120[!file.exists(vl)], collapse = ", ")))
# Since 2026-12-05, with default rarc and rmin (fix_veglib.R); the rest of the file is the
# research group's (tests/test_fix_veglib.R checks it in detail)
source(file.path(scripts, "veglib_defaults.R"))
vok <- vapply(vl[file.exists(vl)], function(f) check_veglib_defaults(f)$ok, TRUE)
check(all(vok), sprintf("VegLib_<b>.txt with default rarc/rmin in %d of %d basins", sum(vok), length(vok)))
kv <- file.path(root, "Kathy", "VIC", basins120, "VegLib.txt"); hk <- file.exists(kv) & file.exists(vl)
drop34 <- function(f) vapply(strsplit(readLines(f, warn = FALSE), "\t"), function(a) paste(a[-(3:4)], collapse = "\t"), "")
if (any(hk)) check(all(mapply(function(a, b) identical(drop34(a), drop34(b)), vl[hk], kv[hk])),
                   sprintf("VegLib_<b>.txt equal to the original of the research group except rarc/rmin in %d basins", sum(hk)))

# ============================================================
cat("\n== 3. Real trials of", basin, "(", jobs, "HRU in parallel )\n")
# ============================================================
tdir <- file.path(root, "08_Calibration", "GA", "TEST_verify")
unlink(tdir, recursive = TRUE)
dir.create(tdir, recursive = TRUE)
gdir <- file.path(tdir, "globals")
Sys.setenv(OUTVARS = "OUT_RUNOFF,OUT_BASEFLOW,OUT_EVAP,OUT_SWE,OUT_ALBEDO")
st <- system2("Rscript", c(file.path(scripts, "make_vic_globals.R"), basin, gdir), stdout = FALSE)
if (st != 0) stop("make_vic_globals.R failed")
Sys.setenv(GLOBALS_DIR = gdir, SCRATCH_ROOT = file.path(tdir, "s"), VIC_HRU_PARALLEL_JOBS = jobs)
Sys.unsetenv(c("MR_SEG_ID", "STAT_START_DATE", "STAT_END_DATE"))

base <- c(INFILT_BASE = 0.05, INFILT_DXFRAC = 0.5, INFILT_EXP = 1.5, Ds = 0.1, Ds_MAX = 10, Ws = 0.5,
          Ksat = 500, DEPTH_1 = 0.1, DEPTH_2_DELTA = 0.5, DEPTH_3_BASE = 1.0, DEPTH_3_DXFRAC = 0.5,
          DEPTH_3_EXP = 1.5, EXPT = 12, SNOW_ROUGHNESS = 0.001, MIN_RAIN_TEMP = -0.5, TEMP_RANGE = 1.0,
          NEW_SNOW_ALB = 0.85, SNOW_ALB_ACCUM_A = 0.94, SNOW_ALB_ACCUM_B = 0.58,
          SNOW_ALB_THAW_A = 0.82, SNOW_ALB_THAW_B = 0.46)   # albedos = defaults of VIC
set_p <- function(p, ...) { v <- c(...); p[names(v)] <- v; p }
variants <- list(
  base             = base,
  NEW_SNOW_ALB     = set_p(base, NEW_SNOW_ALB = 0.72),
  SNOW_ALB_ACCUM_A = set_p(base, SNOW_ALB_ACCUM_A = 0.89),
  SNOW_ALB_ACCUM_B = set_p(base, SNOW_ALB_ACCUM_B = 0.20),
  SNOW_ALB_THAW_A  = set_p(base, SNOW_ALB_THAW_A = 0.68),
  SNOW_ALB_THAW_B  = set_p(base, SNOW_ALB_THAW_B = 0.15),
  INFILT_super     = set_p(base, INFILT_BASE = 0.02, INFILT_DXFRAC = 0.9, INFILT_EXP = -1.5),
  DEPTH_3_super    = set_p(base, DEPTH_3_BASE = 0.5, DEPTH_3_DXFRAC = 0.9, DEPTH_3_EXP = -1.5))
m <- match(names(base), bounds$parameter)
for (v in names(variants)) {
  p <- variants[[v]]
  if (any(p < bounds$lower[m] | p > bounds$upper[m])) stop("The variant ", v, " has parameters out of bounds")
}

run_dirs <- character(0)
for (i in seq_along(variants)) {
  v <- names(variants)[i]
  pf <- file.path(tdir, paste0("params_", v, ".csv"))
  write.csv(data.frame(parameter = names(variants[[v]]), value = unname(variants[[v]])), pf, row.names = FALSE)
  t0 <- Sys.time()
  st <- system2("bash", c(file.path(scripts, "run_one_trial.sh"), "GA", "TEST_verify", "VIC", basin, i, 1, pf),
                stdout = FALSE, stderr = FALSE)
  rd <- file.path(tdir, "s", "Tesis", "08_Calibration", "GA", "TEST_verify", basin, "work",
                  sprintf("gen_%04d", i), "ind_0001")
  status <- if (file.exists(file.path(rd, "status.txt"))) readLines(file.path(rd, "status.txt"))[1] else "?"
  cat(sprintf("  trial %-17s exit %d, status %s, %.0f s\n", v, st, status, as.numeric(difftime(Sys.time(), t0, units = "secs"))))
  if (st != 0) stop("The trial ", v, " failed: see ", file.path(rd, "log"))
  run_dirs[v] <- rd
}

soil_cols <- c("RUN", "GRID", "LAT", "LON", "INFILT", "Ds", "Ds_MAX", "Ws", "C", "EXPT_1", "EXPT_2", "EXPT_3",
               "Ksat_1", "Ksat_2", "Ksat_3", "PHI_1", "PHI_2", "PHI_3", "MOIST_1", "MOIST_2", "MOIST_3",
               "ELEV", "DEPTH_1", "DEPTH_2", "DEPTH_3", "AVG_T", "DP", "BUBLE1", "BUBLE2", "BUBLE3",
               "QUARZ1", "QUARZ2", "QUARZ3", "BULKDN1", "BULKDN2", "BULKDN3", "PARTDN1", "PARTDN2",
               "PARTDN3", "OFF_GMT", "WcrFT1", "WcrFT2", "WcrFT3", "WpFT1", "WpFT2", "WpFT3", "Z0_SOIL",
               "Z0_SNOW", "PRCP", "RESM1", "RESM2", "RESM3", "FS_ACTV")
read_soil_dir <- function(d) {
  fs <- sort(list.files(d, pattern = "^SoilFile_.*\\.txt$", full.names = TRUE))
  x <- do.call(rbind, lapply(fs, function(f) read.table(f, comment.char = "")))
  names(x) <- soil_cols
  x$key <- paste(round(x$LAT, 5), round(x$LON, 5))
  x
}
glob_keys <- c("MIN_RAIN_TEMP", "MAX_SNOW_TEMP", "NEW_SNOW_ALB", "SNOW_ALB_ACCUM_A", "SNOW_ALB_ACCUM_B",
               "SNOW_ALB_THAW_A", "SNOW_ALB_THAW_B", "STARTYEAR", "STARTMONTH", "STARTDAY", "ENDYEAR", "ENDMONTH", "ENDDAY")
read_glob_dir <- function(d) {
  fs <- list.files(d, pattern = "^Globals_.*\\.txt$", full.names = TRUE)
  sapply(fs, function(f) {
    l <- readLines(f)
    sapply(glob_keys, function(k) {
      x <- grep(paste0("^", k, "[[:space:]]"), l, value = TRUE)
      if (length(x) != 1) NA_real_ else as.numeric(strsplit(trimws(x), "[[:space:]]+")[[1]][2])
    })
  })
}
read_flux_dir <- function(d) {
  fs <- sort(list.files(d, pattern = "^fluxes_", full.names = TRUE))
  setNames(lapply(fs, read_vic_fluxes), basename(fs))
}

S <- lapply(run_dirs, function(rd) read_soil_dir(file.path(rd, "vic_inputs", "soil")))
G <- lapply(run_dirs, function(rd) read_glob_dir(file.path(rd, "vic_inputs", "globals")))
FX <- lapply(run_dirs, function(rd) read_flux_dir(file.path(rd, "vic_outputs")))
MT <- lapply(run_dirs, function(rd) read.csv(file.path(rd, "metrics", "metrics.csv")))
orig <- read_soil_dir(file.path(root, "02_SoilFiles", basin))

# Spatial maps, normalized here independently (min-max per basin)
pc1 <- read.csv(file.path(root, "08_Calibration", "common", basin, "PC1.csv"))
pc1 <- pc1[as.character(pc1$BNA) == basin, ]
pc1$x <- (pc1$PC1 - min(pc1$PC1)) / (max(pc1$PC1) - min(pc1$PC1))
bed <- read.csv(file.path(root, "08_Calibration", "common", basin, paste0("bedrock_", basin, ".csv")))
bed$x <- (bed$depth_to_bedrock_m - min(bed$depth_to_bedrock_m)) / (max(bed$depth_to_bedrock_m) - min(bed$depth_to_bedrock_m))
check(same(pc1$x, pc1$PC1_norm, 1e-9) && same(bed$x, bed$depth_to_bedrock_norm, 1e-9),
      "PC1_norm and depth_to_bedrock_norm = min-max per basin of PC1 and of the depth to bedrock")
x_pc1 <- pc1$x[match(S$base$key, paste(round(pc1$lat, 5), round(pc1$lon, 5)))]
x_bed <- bed$x[match(S$base$key, paste(round(bed$lat, 5), round(bed$lon, 5)))]
check(!anyNA(x_pc1) && !anyNA(x_bed), sprintf("the %d soil cells have PC1 and bedrock (match by coordinates)", nrow(S$base)))
shape <- function(x, e) if (e < 0) (1 - x)^abs(e) else x^e
# 01_Update_VIC_Parameters.R rounds to 5 decimals, as the script of Vasquez.
expect_infilt <- function(p) round(p[["INFILT_BASE"]] + p[["INFILT_DXFRAC"]] * (0.4 - p[["INFILT_BASE"]]) * shape(x_pc1, p[["INFILT_EXP"]]), 5)
expect_depth3 <- function(p) round(p[["DEPTH_3_BASE"]] + p[["DEPTH_3_DXFRAC"]] * (4 - p[["DEPTH_3_BASE"]]) * shape(x_bed, p[["DEPTH_3_EXP"]]), 5)

cat("\n-- 3a. Each parameter reaches its place (base trial)\n")
s <- S$base; p <- base
check(same(s$INFILT, expect_infilt(p), 1e-12), "INFILT of each cell = BASE + DXFRAC (0.4 - BASE) g(PC1), to 5 decimals")
check(same(s$DEPTH_3, expect_depth3(p), 1e-12), "DEPTH_3 of each cell = BASE + DXFRAC (4 - BASE) g(bedrock), to 5 decimals")
check(same(s$Ds, rep(p[["Ds"]], nrow(s))) && same(s$Ds_MAX, rep(p[["Ds_MAX"]], nrow(s))) && same(s$Ws, rep(p[["Ws"]], nrow(s))),
      "Ds, Ds_MAX and Ws in their columns, in every cell")
check(same(unlist(s[c("EXPT_1", "EXPT_2", "EXPT_3")]), rep(p[["EXPT"]], 3 * nrow(s))) &&
        same(unlist(s[c("Ksat_1", "Ksat_2", "Ksat_3")]), rep(p[["Ksat"]], 3 * nrow(s))),
      "EXPT and Ksat in the 3 layers")
check(same(s$DEPTH_1, rep(p[["DEPTH_1"]], nrow(s))) && same(s$DEPTH_2, rep(p[["DEPTH_1"]] + p[["DEPTH_2_DELTA"]], nrow(s))),
      "DEPTH_1 and DEPTH_2 = DEPTH_1 + DEPTH_2_DELTA")
check(same(s$Z0_SNOW, rep(p[["SNOW_ROUGHNESS"]], nrow(s))), "SNOW_ROUGHNESS in the column of the snow roughness")
if (Sys.getenv("INIT_MOIST_FROM_DEPTH") == "1") {
  check(same(unlist(s[c("MOIST_1", "MOIST_2", "MOIST_3")]), round(117 * unlist(s[c("DEPTH_1", "DEPTH_2", "DEPTH_3")]), 2), 1e-12),
        "initial moisture = round(0.39 * 1000 * 0.3 * thickness, 2) in the 3 layers")
}
fixed <- setdiff(soil_cols, c("INFILT", "Ds", "Ds_MAX", "Ws", "EXPT_1", "EXPT_2", "EXPT_3", "Ksat_1", "Ksat_2", "Ksat_3",
                              "MOIST_1", "MOIST_2", "MOIST_3", "DEPTH_1", "DEPTH_2", "DEPTH_3", "Z0_SNOW"))
o <- orig[match(s$key, orig$key), ]
check(all(sapply(fixed, function(cn) same(s[[cn]], o[[cn]], 1e-12))),
      sprintf("the other %d columns of the soil file stay as in the original (no shifts)", length(fixed)))
g <- G$base
check(all(apply(g, 1, function(r) length(unique(r)) == 1)), sprintf("the %d Globals files have the same values", ncol(g)))
g <- g[, 1]
check(same(g[["MIN_RAIN_TEMP"]], p[["MIN_RAIN_TEMP"]]) && same(g[["MAX_SNOW_TEMP"]], p[["MIN_RAIN_TEMP"]] + p[["TEMP_RANGE"]]),
      "Globals: MIN_RAIN_TEMP and MAX_SNOW_TEMP = MIN_RAIN_TEMP + TEMP_RANGE")
alb <- c("NEW_SNOW_ALB", "SNOW_ALB_ACCUM_A", "SNOW_ALB_ACCUM_B", "SNOW_ALB_THAW_A", "SNOW_ALB_THAW_B")
check(same(g[alb], p[alb]), "Globals: the 5 albedo parameters")
vic_err <- readLines(file.path(run_dirs[["base"]], "log", "vic.stderr"))
check(!any(grepl("Unrecognized", vic_err)), "VIC reports no unknown options in the Globals file (vic.stderr)")
# VIC 4.1.2.g reads the LAI from VegLib.txt, without warning, if LAI_SRC is not LAI_FROM_VEGPARAM (2026-10-20)
lai_src <- unique(unlist(lapply(list.files(file.path(run_dirs[["base"]], "vic_inputs", "globals"), "^Globals_.*\\.txt$", full.names = TRUE),
                                function(f) grep("^LAI_SRC[[:space:]]", readLines(f), value = TRUE))))
check(length(lai_src) == 1 && grepl("^LAI_SRC[[:space:]]+LAI_FROM_VEGPARAM", lai_src), "Globals: LAI_SRC LAI_FROM_VEGPARAM (LAI of the VegParam in VIC 4.1.2.g)")
# Forcings (VIC_FORCINGS, vic_forcings.R): vic_chile (default since 2026-12-06) PREC AIR_TEMP QAIR PRESSURE
# SHORTWAVE LONGWAVE WIND in 01_Forcings_VIC; group: column 3 = RH in % (REL_HUMID), 7 = RH as a fraction (SKIP), no
# pressure (2026-10-30), in 01_Forcings
source(file.path(scripts, "vic_forcings.R")); fset <- vic_forcing_set()
gfiles <- list.files(file.path(run_dirs[["base"]], "vic_inputs", "globals"), "^Globals_.*\\.txt$", full.names = TRUE)
ftypes <- unique(unlist(lapply(gfiles, function(f) paste(sub("^FORCE_TYPE[[:space:]]+([^[:space:]]+).*", "\\1", grep("^FORCE_TYPE[[:space:]]", readLines(f), value = TRUE)), collapse = " "))))
check(identical(ftypes, paste(fset$force_types, collapse = " ")), sprintf("Globals: forcings %s, %s", fset$name, paste(fset$force_types, collapse = " ")))
fdirs <- unique(unlist(lapply(gfiles, function(f) sub("^FORCING1[[:space:]]+([^[:space:]]+).*", "\\1", grep("^FORCING1[[:space:]]", readLines(f), value = TRUE)))))
check(length(fdirs) == 1 && basename(dirname(dirname(fdirs))) == fset$dirname, sprintf("Globals: FORCING1 in %s/%s (%s)", fset$dirname, basin, fdirs[1]))

flux_diff <- function(a, b, var) max(mapply(function(x, y) max(abs(x[[var]] - y[[var]])), a, b))
kge <- function(v) MT[[v]]$KGE_Q
cat(sprintf("\nBase trial: KGE(Q) = %.6f, Esp(ET) = %.6f, OF = %.6f\n", MT$base$KGE_Q, MT$base$ESP_ET, MT$base$OF))

cat("\n-- 3b. Snow albedo: the Globals file rules (VIC_4.1.2.g.mod)\n")
for (a in alb) {
  ga <- G[[a]][, 1]
  check(same(ga[[a]], variants[[a]][[a]]) && same(ga[setdiff(alb, a)], base[setdiff(alb, a)]),
        sprintf("%s = %.2f in the Globals file (base %.2f); the other 4 unchanged", a, variants[[a]][[a]], base[[a]]))
  check(isTRUE(all.equal(S[[a]][soil_cols], S$base[soil_cols])), sprintf("%s: soil files identical to the base", a))
  d_alb <- flux_diff(FX[[a]], FX$base, "OUT_ALBEDO"); d_swe <- flux_diff(FX[[a]], FX$base, "OUT_SWE")
  d_ro <- flux_diff(FX[[a]], FX$base, "OUT_RUNOFF")
  check(d_alb > 0 && d_swe > 0, sprintf("%s changes the outputs: max |dALBEDO| = %.4f, max |dSWE| = %.2f mm, max |dRUNOFF| = %.3f mm; KGE(Q) %.6f -> %.6f",
                                        a, d_alb, d_swe, d_ro, kge("base"), kge(a)))
}

cat("\n-- 3c. Spatial regularization\n")
for (v in c("INFILT_super", "DEPTH_3_super")) {
  pv <- variants[[v]]; s <- S[[v]]
  if (v == "INFILT_super") {
    check(same(s$INFILT, expect_infilt(pv), 1e-12), sprintf("%s: INFILT per cell follows the formula with BASE %.2f, DXFRAC %.1f, EXP %.1f",
                                                     v, pv[["INFILT_BASE"]], pv[["INFILT_DXFRAC"]], pv[["INFILT_EXP"]]))
    check(same(s$DEPTH_3, S$base$DEPTH_3, 1e-12), sprintf("%s: DEPTH_3 unchanged", v))
    cat(sprintf("     INFILT per cell: base %.4f to %.4f (mean %.4f) -> %.4f to %.4f (mean %.4f); changes in %d of %d cells\n",
                min(S$base$INFILT), max(S$base$INFILT), mean(S$base$INFILT), min(s$INFILT), max(s$INFILT), mean(s$INFILT),
                sum(abs(s$INFILT - S$base$INFILT) > 1e-12), nrow(s)))
  } else {
    check(same(s$DEPTH_3, expect_depth3(pv), 1e-12), sprintf("%s: DEPTH_3 per cell follows the formula with BASE %.1f, DXFRAC %.1f, EXP %.1f",
                                                      v, pv[["DEPTH_3_BASE"]], pv[["DEPTH_3_DXFRAC"]], pv[["DEPTH_3_EXP"]]))
    check(same(s$INFILT, S$base$INFILT, 1e-12), sprintf("%s: INFILT unchanged", v))
    if (Sys.getenv("INIT_MOIST_FROM_DEPTH") == "1") check(same(s$MOIST_3, round(117 * s$DEPTH_3, 2), 1e-12), sprintf("%s: MOIST_3 recomputed with the new DEPTH_3", v))
    cat(sprintf("     DEPTH_3 per cell: base %.3f to %.3f m (mean %.3f) -> %.3f to %.3f m (mean %.3f); changes in %d of %d cells\n",
                min(S$base$DEPTH_3), max(S$base$DEPTH_3), mean(S$base$DEPTH_3), min(s$DEPTH_3), max(s$DEPTH_3), mean(s$DEPTH_3),
                sum(abs(s$DEPTH_3 - S$base$DEPTH_3) > 1e-12), nrow(s)))
  }
  check(cor(if (v == "INFILT_super") s$INFILT else s$DEPTH_3, if (v == "INFILT_super") x_pc1 else x_bed) < 0,
        sprintf("%s: with EXP < 0 the pattern is reversed (negative correlation with the map)", v))
  d_ro <- flux_diff(FX[[v]], FX$base, "OUT_RUNOFF"); d_bf <- flux_diff(FX[[v]], FX$base, "OUT_BASEFLOW")
  d_et <- flux_diff(FX[[v]], FX$base, "OUT_EVAP")
  check(d_ro > 0 || d_bf > 0, sprintf("%s changes the outputs: max |dRUNOFF| = %.3f, |dBASEFLOW| = %.3f, |dEVAP| = %.4f mm; KGE(Q) %.6f -> %.6f",
                                      v, d_ro, d_bf, d_et, kge("base"), kge(v)))
}

# ============================================================
cat("\n== 4. Periods inside the pipeline (base trial)\n")
# ============================================================
rd <- run_dirs[["base"]]
gb <- G$base[, 1]
g_start <- D(sprintf("%04d-%02d-%02d", gb[["STARTYEAR"]], gb[["STARTMONTH"]], gb[["STARTDAY"]]))
g_end <- D(sprintf("%04d-%02d-%02d", gb[["ENDYEAR"]], gb[["ENDMONTH"]], gb[["ENDDAY"]]))
check(g_start == pb$mod_start && g_end == pb$mod_end, sprintf("VIC Globals: %s to %s = simulation period", g_start, g_end))
fx1 <- FX$base[[1]]
f_start <- D(sprintf("%04d-%02d-%02d", fx1$YEAR[1], fx1$MONTH[1], fx1$DAY[1]))
f_end <- D(sprintf("%04d-%02d-%02d", fx1$YEAR[nrow(fx1)], fx1$MONTH[nrow(fx1)], fx1$DAY[nrow(fx1)]))
check(f_start == pb$mod_start && f_end == pb$mod_end, sprintf("VIC outputs: %s to %s, %d steps of 3 h", f_start, f_end, nrow(fx1)))
rc <- readLines(file.path(rd, "log", "runtime_config.env"))
rc_get <- function(k) sub(paste0("^", k, "="), "", grep(paste0("^", k, "="), rc, value = TRUE))
check(D(rc_get("STAT_START_DATE")) == pb$calib_start && D(rc_get("STAT_END_DATE")) == pb$calib_end,
      sprintf("config of the trial: calib %s to %s", rc_get("STAT_START_DATE"), rc_get("STAT_END_DATE")))
check(D(MT$base$period_start) == pb$calib_start && D(MT$base$period_end) == pb$calib_end,
      sprintf("metrics.csv (calibration objective): %s to %s", MT$base$period_start, MT$base$period_end))
ctl <- readLines(list.files(file.path(rd, "mizuroute_inputs"), pattern = "distr\\.control$", full.names = TRUE)[1])
cat("     mizuRoute:", trimws(grep("^<sim_start>|^<sim_end>", ctl, value = TRUE)), "\n")
mlog <- readLines(file.path(rd, "log", "mizuroute.stdout"))
check(any(grepl("Finished simulation", mlog)), "mizuRoute ends cleanly (Finished simulation)")
gl <- readLines(list.files(Sys.getenv("GLOBALS_DIR", unset = file.path(tdir, "globals")), "^Globals_", full.names = TRUE)[1])
check(any(grepl(paste0("^VEGLIB[[:space:]].*03_VegParams/", basin, "/VegLib_", basin, "\\.txt$"), gl)), "the Globals files use the VegLib of the basin")
nr <- nc_open(file.path(rd, "mizuroute_inputs", paste0("totalRunoff_", basin, ".nc")))
r_lon <- ncvar_get(nr, "lon"); r_lat <- ncvar_get(nr, "lat"); nc_close(nr)
nm <- nc_open(file.path(rd, "mizuroute_inputs", paste0("mapping_", basin, ".nc")))
m_i <- ncvar_get(nm, "i_index"); m_j <- ncvar_get(nm, "j_index"); m_lon <- ncvar_get(nm, "longitude"); m_lat <- ncvar_get(nm, "latitude"); nc_close(nm)
check(max(m_i) <= length(r_lon) && max(m_j) <= length(r_lat) && same(r_lon[m_i], m_lon, 1e-9) && same(r_lat[m_j], m_lat, 1e-9),
      "the totalRunoff grid matches the mapping: each intersection reads its own cell (bug #15)")
qd <- read.csv(file.path(rd, "metrics", "runoffOut.csv"))
q_dates <- D(substr(qd[[1]], 1, 10))
check(min(q_dates) <= pb$eval1_start && max(q_dates) >= pb$eval2_end,
      sprintf("simulated streamflow from %s to %s: covers eval1, calib and eval2", min(q_dates), max(q_dates)))

fdir <- file.path(tdir, "final_metrics")
st <- system2("Rscript", c(file.path(scripts, "final", "09_final_metrics.R"), basin, rd, "E2_QET_dist", fdir), stdout = FALSE, stderr = FALSE)
if (st == 0 && file.exists(file.path(fdir, "metrics_wide.csv"))) {
  w <- read.csv(file.path(fdir, "metrics_wide.csv"))
  cat("     09_final_metrics.R (period, segments):\n")
  print(w[, intersect(c("period", "period_start", "period_end", "KGE_Q", "ESP_ET", "N_Q"), names(w))], row.names = FALSE)
  pr <- function(pn) D(unlist(w[w$period == pn, c("period_start", "period_end")]))
  check(all(pr("calib") == c(pb$calib_start, pb$calib_end)) && all(pr("eval1") == c(pb$eval1_start, pb$eval1_end)) &&
          all(pr("eval2") == c(pb$eval2_start, pb$eval2_end)),
        "09_final_metrics.R uses the same calib, eval1 and eval2 as the Excel file")
  check(abs(w$KGE_Q[w$period == "calib"] - MT$base$KGE_Q) < 1e-9, "09_final_metrics.R reproduces the calibration KGE(Q) of the trial")
} else {
  check(FALSE, "09_final_metrics.R ran on the base trial")
}

cat(sprintf("\n== End: %d failed checks. Trials in %s (they can be deleted)\n", n_fail, tdir))
quit(status = if (n_fail > 0) 1 else 0)
