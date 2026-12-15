#!/usr/bin/env Rscript
# ============================================================
# test_routing_balance.R -- end-to-end test of the routing with synthetic
# runoff (2026-10-28).
#
# For each basin, fake VIC outputs (fluxes_<lat>_<lon>, same
# format as VIC) are written for all its cells, with runoff constant in
# time: "uniform" (the same in all of them) and "mosaic" (different in each cell, from
# its GRID). They go through the real chain: 02_TotalRunoffNC.R ->
# 03_prepare_mizuroute_inputs.R (MR_FULL_OUTPUT=1) -> mizuRoute ->
# 04_OutletStreamflow.R, and are compared with what is expected, computed separately from the
# mapping and the network (ntopo) of TRUTH_ROOT:
#   - runoff of each sub-basin (basRunoff) = sum_k w_ck R_k / sum_k w_ck,
#     over the cells k with data (as mizuRoute does: those without data are skipped);
#   - streamflow at the outlet at the end (steady state) = sum_c A_c * r_c, which
#     also checks the units (mm per step -> mm/s -> m3/s) and that the whole network
#     drains to the outlet;
#   - runoffOut.csv (04_OutletStreamflow.R) = DWroutedRunoff of the outlet.
# A sub-basin that reads another cell, that stays at 0, or a units error show up
# as differences.
#
# Usage (from the root; ROOT_DIR, ROUTE_EXE of machine.env):
#   Rscript Scripts/tests/test_routing_balance.R [BNA,BNA,...] [OUT]
#   (default: the 120 basins; OUT = 08_Calibration/GA/TEST_routing_balance)
# Variables: SCRIPT_ROOT (root of the scripts of the pipeline under test, default
# ROOT_DIR), INPUT_ROOT (root of the mizuRoute inputs, default ROOT_DIR),
# TRUTH_ROOT (mapping and network with which the expected values are computed, default ROOT_DIR),
# N_DAYS (default 120).
# ============================================================

suppressPackageStartupMessages(library(ncdf4))
root <- Sys.getenv("ROOT_DIR"); if (!nzchar(root)) stop("ROOT_DIR is missing")
script_root <- Sys.getenv("SCRIPT_ROOT", unset = root)
input_root <- Sys.getenv("INPUT_ROOT", unset = root)
truth_root <- Sys.getenv("TRUTH_ROOT", unset = root)
route_exe <- Sys.getenv("ROUTE_EXE"); if (!file.exists(route_exe)) stop("ROUTE_EXE is missing")
n_days <- as.integer(Sys.getenv("N_DAYS", "120"))
args <- commandArgs(trailingOnly = TRUE)
basins <- if (length(args) >= 1 && nzchar(args[1])) strsplit(args[1], ",")[[1]] else {
  b <- trimws(readLines(file.path(root, "Scripts/hpc/basin_list_120.txt"))); b[nzchar(b) & !startsWith(b, "#")]
}
out <- if (length(args) >= 2) args[2] else file.path(root, "08_Calibration/GA/TEST_routing_balance")
dir.create(out, recursive = TRUE, showWarnings = FALSE)
DT <- 10800
times <- seq(as.POSIXct("1998-04-01 01:00:00", tz = "UTC"), by = DT, length.out = n_days * 86400 / DT)

write_fluxes <- function(dir, cells, R) {
  dir.create(dir, recursive = TRUE, showWarnings = FALSE)
  lt <- as.POSIXlt(times)
  stamp <- sprintf("%04d\t%02d\t%02d\t%02d", lt$year + 1900, lt$mon + 1, lt$mday, lt$hour)
  for (k in seq_len(nrow(cells))) {
    writeLines(c(sprintf("# NRECS: %d", length(times)), "# DT: 3", "# STARTDATE: 1998-04-01 01:00:00", "# ALMA_OUTPUT: 0",
                 "# NVARS: 2", "# YEAR\tMONTH\tDAY\tHOUR\tOUT_RUNOFF\t OUT_BASEFLOW",
                 sprintf("%s\t%.4f\t %.4f", stamp, R[k], 0)),
               file.path(dir, paste0("fluxes_", cells$tag[k])))
  }
}

run <- function(cmd, args, log) system2(cmd, args, stdout = log, stderr = log)

res <- list()
for (b in basins) {
  sf <- list.files(file.path(input_root, "02_SoilFiles", b), "^SoilFile_.*\\.txt$")
  if (!length(sf)) sf <- list.files(file.path(root, "02_SoilFiles", b), "^SoilFile_.*\\.txt$")
  tag <- sub("^SoilFile_(.*)\\.txt$", "\\1", sf)
  ll <- do.call(rbind, strsplit(tag, "_"));
  grid <- vapply(file.path(root, "02_SoilFiles", b, sf), function(x) scan(x, nmax = 2, quiet = TRUE)[2], 0)
  cells <- data.frame(tag = tag, lat = as.numeric(ll[, 1]), lon = as.numeric(ll[, 2]), grid = grid)

  # The expected values, from the mapping and the network of TRUTH_ROOT
  mr <- file.path(truth_root, "07_mizuRoute/mR_nc_inputs", b)
  n <- nc_open(file.path(mr, paste0("mapping_", b, ".nc")))
  m <- data.frame(c = ncvar_get(n, "IDmask"), w = ncvar_get(n, "weight"), lat = ncvar_get(n, "latitude"), lon = ncvar_get(n, "longitude")); nc_close(n)
  t <- nc_open(file.path(mr, paste0("ntopo_", b, ".nc")))
  net <- data.frame(hru = ncvar_get(t, "HRUid"), area = ncvar_get(t, "area")); seg <- ncvar_get(t, "segId"); down <- ncvar_get(t, "downSegId"); nc_close(t)
  outlet <- seg[!(down %in% seg)]
  m$k <- match(paste(round(m$lat, 4), round(m$lon, 4)), paste(round(cells$lat, 4), round(cells$lon, 4)))

  for (field in c("uniform", "mosaic")) {
    R <- if (field == "uniform") rep(0.5, nrow(cells)) else 0.01 * (1 + (cells$grid * 37) %% 97)   # mm per 3-h step
    rd <- file.path(out, b, field); unlink(rd, recursive = TRUE)
    write_fluxes(file.path(rd, "vic_outputs"), cells, R)
    dir.create(file.path(rd, "log"), showWarnings = FALSE)
    log <- file.path(rd, "log", "pipeline.log")
    # The scripts of the pipeline inherit these variables (this script already read its own)
    Sys.setenv(ROOT_DIR = script_root, INPUT_ROOT = input_root, MR_FULL_OUTPUT = "1")
    st <- run("Rscript", c(file.path(script_root, "Scripts/02_TotalRunoffNC.R"), b, rd, DT), log)
    if (st == 0) st <- run("Rscript", c(file.path(script_root, "Scripts/03_prepare_mizuroute_inputs.R"), b, rd), log)
    ctl <- list.files(file.path(rd, "mizuroute_inputs"), "distr\\.control$", full.names = TRUE)[1]
    if (st == 0) st <- run(route_exe, ctl, file.path(rd, "log", "mizuroute.log"))
    if (st == 0) st <- run("Rscript", c(file.path(script_root, "Scripts/04_OutletStreamflow.R"), b, rd, outlet), log)
    if (st != 0) { res[[length(res) + 1]] <- data.frame(basin = b, field = field, status = "chain failed", max_diff_subbasin = NA, diff_outlet = NA, diff_04 = NA, subbasins_at_0 = NA); next }

    f <- list.files(file.path(rd, "mizuroute_outputs"), "\\.nc$", full.names = TRUE)[1]
    n <- nc_open(f); bas <- ncvar_get(n, "basRunoff"); bid <- ncvar_get(n, "basinID"); dw <- ncvar_get(n, "DWroutedRunoff"); rid <- ncvar_get(n, "reachID"); nc_close(n)
    bas_last <- if (is.null(dim(bas))) bas else bas[, ncol(bas)]
    dw_last <- if (is.null(dim(dw))) dw[length(dw)] else dw[rid == outlet, ncol(dw)]
    ok <- !is.na(m$k)
    r_exp <- tapply(m$w[ok] * R[m$k[ok]], m$c[ok], sum) / tapply(m$w[ok], m$c[ok], sum)   # mm per step
    r_exp <- r_exp / DT                                                                       # mm/s
    r_exp <- setNames(r_exp[as.character(net$hru)], net$hru); r_exp[is.na(r_exp)] <- 0
    # basRunoff comes out in the units of the input file (mm/s), although the
    # attribute says "m/s"; the routing does convert (the outlet matches in m3/s).
    r_sim <- setNames(bas_last[match(net$hru, bid)], net$hru)
    q_exp <- sum(net$area * r_exp / 1000)                                                     # m3/s
    ro <- read.csv(file.path(rd, "metrics", "runoffOut.csv"))
    res[[length(res) + 1]] <- data.frame(basin = b, field = field, status = "ok",
      max_diff_subbasin = max(abs(r_sim - r_exp) / max(abs(r_exp))),
      diff_outlet = dw_last / q_exp - 1,
      diff_04 = tail(ro$DWroutedRunoff, 1) / dw_last - 1,
      subbasins_at_0 = sum(r_sim == 0))
  }
  x <- do.call(rbind, tail(res, 2))
  cat(sprintf("%-9s %s\n", b, paste(sprintf("%s: sub-basins %.1e | outlet %+.2e | 04 %+.1e | at 0: %s", x$field, x$max_diff_subbasin, x$diff_outlet, x$diff_04, x$subbasins_at_0), collapse = " || ")))
}
r <- do.call(rbind, res)
write.csv(r, file.path(out, "balance_summary.csv"), row.names = FALSE)
pass <- r$status == "ok" & r$max_diff_subbasin < 1e-4 & abs(r$diff_outlet) < 1e-3 & abs(r$diff_04) < 1e-6 & r$subbasins_at_0 == 0
cat(sprintf("\n== %d of %d cases PASS (sub-basins < 1e-4, outlet < 1e-3, 04 < 1e-6, no sub-basin at 0). Details: %s\n",
            sum(pass), nrow(r), file.path(out, "balance_summary.csv")))
if (any(!pass)) print(r[!pass, ], row.names = FALSE)
quit(status = if (all(pass)) 0 else 1)
