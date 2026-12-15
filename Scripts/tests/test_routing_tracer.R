#!/usr/bin/env Rscript
# ============================================================
# test_routing_tracer.R -- tracer test of the mizuRoute routing (2026-10-30):
# runoff in one cell only, and a look at where the water goes.
#
# Starts from the synthetic-runoff run of test_routing_balance.R (field
# "mosaic"; if it does not exist in OUT, it creates it). Sets to 0 every cell with data
# except the cell (i, j), which is left at 1e-5 mm/s, and runs mizuRoute. Compares:
#   - sub-basins with runoff (basRunoff > 0) = those that the mapping intersects with that cell;
#   - reaches with water = the reach of each one (hruSegid of ntopo) and all those
#     downstream to the outlet; the others stay at ~0 (< 1e-6 m3/s; the diffusive wave
#     leaves a background of ~1e-8);
#   - streamflow of each reach at the end = sum of basRunoff x area of the sub-basins that
#     drain through it (steady state; N_DAYS has to be enough to reach the outlet).
# If a sub-basin were connected to a wrong reach, the water would show up on
# another path and the test fails.
#
# Usage (from the root; ROOT_DIR and ROUTE_EXE of machine.env):
#   Rscript Scripts/tests/test_routing_tracer.R <BNA> <i_index> <j_index> [OUT]
#   (OUT default 08_Calibration/GA/TEST_tracer; N_DAYS default 150)
# The i_index/j_index of each cell are in the mapping_<BNA>.nc, or in the intersections
# that fix_mizuroute.R exports with EXPORT_DIR (<EXPORT_DIR>/<BNA>/<BNA>_intersections.gpkg).
# ============================================================

suppressPackageStartupMessages(library(ncdf4))
a <- commandArgs(trailingOnly = TRUE)
if (length(a) < 3) stop("Usage: Rscript Scripts/tests/test_routing_tracer.R <BNA> <i_index> <j_index> [OUT]")
b <- a[1]; ci <- as.integer(a[2]); cj <- as.integer(a[3])
out <- if (length(a) >= 4) a[4] else file.path(Sys.getenv("ROOT_DIR"), "08_Calibration/GA/TEST_tracer")
route <- Sys.getenv("ROUTE_EXE"); if (!file.exists(route)) stop("ROUTE_EXE is missing")
base <- file.path(out, b, "mosaic")
if (!dir.exists(file.path(base, "mizuroute_inputs"))) {
  Sys.setenv(N_DAYS = Sys.getenv("N_DAYS", "150"))
  if (system2("Rscript", c(file.path(Sys.getenv("ROOT_DIR"), "Scripts/tests/test_routing_balance.R"), b, out)) != 0) stop("test_routing_balance.R failed")
}

# Copy of the base run with runoff only in the cell (i, j)
rd <- file.path(out, b, sprintf("tracer_i%d_j%d", ci, cj))
unlink(rd, recursive = TRUE); dir.create(rd, recursive = TRUE)
invisible(file.copy(list.files(base, full.names = TRUE), rd, recursive = TRUE))
unlink(list.files(file.path(rd, "mizuroute_outputs"), full.names = TRUE))
ctl <- file.path(rd, "mizuroute_inputs", paste0(b, "_distr.control"))
writeLines(gsub(base, rd, readLines(ctl), fixed = TRUE), ctl)
f <- file.path(rd, "mizuroute_inputs", paste0("totalRunoff_", b, ".nc"))
n <- nc_open(f, write = TRUE); r <- ncvar_get(n, "RUNOFF", collapse_degen = FALSE)
if (ci > dim(r)[1] || cj > dim(r)[2] || r[ci, cj, 1] < -900) stop("The cell (", ci, ", ", cj, ") is not in the grid or has no VIC")
r[r > -900] <- 0; r[ci, cj, ] <- 1e-5
ncvar_put(n, "RUNOFF", r); nc_close(n)
if (system2(route, ctl, stdout = file.path(rd, "log", "mizuroute.log"), stderr = file.path(rd, "log", "mizuroute.log")) != 0) stop("mizuRoute failed: ", rd)

o <- nc_open(list.files(file.path(rd, "mizuroute_outputs"), "[.]nc$", full.names = TRUE)[1])
bas <- ncvar_get(o, "basRunoff"); bid <- ncvar_get(o, "basinID"); dw <- ncvar_get(o, "DWroutedRunoff"); rid <- ncvar_get(o, "reachID"); nc_close(o)
m <- nc_open(file.path(rd, "mizuroute_inputs", paste0("mapping_", b, ".nc")))
mc <- ncvar_get(m, "IDmask"); mi <- ncvar_get(m, "i_index"); mj <- ncvar_get(m, "j_index"); nc_close(m)
t <- nc_open(file.path(rd, "mizuroute_inputs", paste0("ntopo_", b, ".nc")))
hru <- ncvar_get(t, "HRUid"); hs <- ncvar_get(t, "hruSegid"); A <- ncvar_get(t, "area"); seg <- ncvar_get(t, "segId"); dn <- ncvar_get(t, "downSegId"); nc_close(t)

# Expected: sub-basins that intersect the cell and streamflow accumulated through the network from their reach
h_exp <- sort(unique(mc[mi == ci & mj == cj]))
nt <- ncol(bas); h_obs <- sort(bid[bas[, nt] > 0])
qh <- bas[match(hru, bid), nt] / 1000 * A                           # mm/s x m2 -> m3/s
Qe <- setNames(rep(0, length(seg)), seg)
for (k in which(qh > 0)) { s <- hs[k]; while (s %in% seg) { Qe[as.character(s)] <- Qe[as.character(s)] + qh[k]; s <- dn[match(s, seg)] } }
Qo <- setNames(dw[, ncol(dw)], rid)[names(Qe)]
big <- Qe > 1e-6
ok_h <- identical(as.numeric(h_exp), as.numeric(h_obs))
ok_s <- setequal(names(Qe)[big], names(Qo)[Qo > 1e-6])
dq <- max(abs(Qo[big] / Qe[big] - 1))
cat(sprintf("%s, cell i=%d j=%d\n", b, ci, cj))
cat(sprintf("  sub-basins with runoff: expected %s | obtained %s -> %s\n", paste(h_exp, collapse = ","), paste(h_obs, collapse = ","), if (ok_h) "OK" else "FAIL"))
cat(sprintf("  reaches with water (> 1e-6 m3/s): expected %d | obtained %d | same reaches -> %s\n", sum(big), sum(Qo > 1e-6), if (ok_s) "OK" else "FAIL"))
cat(sprintf("  streamflow in those reaches against the expected: max |obtained/expected - 1| = %.1e -> %s\n", dq, if (dq < 1e-3) "OK" else "FAIL (or N_DAYS does not reach the steady state)"))
cat(sprintf("  rest of the reaches: max %.1e m3/s\n", max(c(0, Qo[!big]))))
quit(status = if (ok_h && ok_s && dq < 1e-3) 0 else 1)
