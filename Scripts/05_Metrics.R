#!/usr/bin/env Rscript

# ============================================================
# 05_Metrics.R
#
# Metrics of a trial and its objective function, in a single call to R.
# Replaces (2026-10-12) the three metric scripts of phase 1. Formulas in
# metrics_lib.R.
#
# Always computes, for Q (daily streamflow at the outlet, mizuRoute):
#   KGE 2012 (KGE_Q and its components r/beta/gamma), KGE 2009 (KGE09_Q, the
#   one of phase 1) and KGE 2012 of 1/Q (KGEinv_Q, with the epsilon of
#   Pushpalatha 2012).
# Computes Esp(ET) per pixel (MOD16 8 days against the OUT_EVAP of VIC) if the
# objective needs it or if METRICS_ET=1 (final run).
#
# Usage:
#   Rscript Scripts/05_Metrics.R <basin_id> <run_dir> <start> <end> [suffix]
# <start>/<end> accept several segments separated by commas (union), e.g.
#   2001-04-01,2018-04-01  2005-03-31,2019-03-31
#
# Environment variables:
#   CALIB_OBJECTIVE   Q (default) | Q_ET | E1_Q | E2_QET | E3_KGE | E4_GQET  (see metrics_lib.R)
#   OF_W_Q, OF_W_ET   weights of E2_QET and E4_GQET (default 0.8 / 0.2)
#   METRICS_ET        1 = compute Esp(ET) even if the objective does not use it
#   MIN_N_ET_WINDOWS  minimum number of 8-day windows per pixel (default 3, the minimum
#                     with which esp() computes; 2026-10-15: 20 before, see the thesis log)
#   ROUTE_METHOD      column of runoffOut.csv (default DWroutedRunoff)
#   COMMON_BASIN_DIR  where obs_basin_daily_<b>.csv and et_pixel_8day_<b>.csv are
#   SAVE_Q_DAILY      1 (default) = save Q_daily_comparison<suffix>.csv
#   SAVE_ET_PIXELS    1 = save et_pixel_metrics<suffix>.csv
#   SAVE_ET_SERIES    1 = save ET_8day_pixels<suffix>.csv (obs and sim per
#                     pixel and 8-day window; for the final run)
#
# Outputs in <run_dir>/metrics/:
#   metrics<suffix>.csv     one row: objective, OF, fitness and all the
#                           components (read by the record of iterations)
#   objective<suffix>.txt   fitness (higher = better) -- DE/GA
#   trial_stats<suffix>.txt OF on line 1 (#OBJ) + components -- Ostrich
# ============================================================

args <- commandArgs(trailingOnly = TRUE)

if (!(length(args) %in% c(4, 5))) {
  cat("Usage: Rscript 05_Metrics.R <basin_id> <run_dir> <start> <end> [suffix]\n")
  quit(status = 1)
}

basin_id <- args[1]
run_dir  <- normalizePath(args[2], mustWork = TRUE)
segments_arg <- c(args[3], args[4])
suffix   <- if (length(args) == 5) args[5] else ""

if (nzchar(suffix) && !grepl("^[A-Za-z0-9_]+$", suffix)) {
  stop("The suffix may only contain [A-Za-z0-9_]: ", suffix)
}

script_dir <- dirname(normalizePath(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE)[1])))
source(file.path(script_dir, "metrics_lib.R"))

objective_name <- Sys.getenv("CALIB_OBJECTIVE", unset = "Q")
spec <- get_objective_spec(objective_name)
w_q  <- as.numeric(Sys.getenv("OF_W_Q", unset = "0.8"))
w_et <- as.numeric(Sys.getenv("OF_W_ET", unset = "0.2"))
do_et <- spec$needs_et || Sys.getenv("METRICS_ET", unset = "0") == "1"
min_windows <- as.integer(Sys.getenv("MIN_N_ET_WINDOWS", unset = "3"))
route_method <- Sys.getenv("ROUTE_METHOD", unset = "DWroutedRunoff")
save_q_daily <- Sys.getenv("SAVE_Q_DAILY", unset = "1") == "1"
save_et_pixels <- Sys.getenv("SAVE_ET_PIXELS", unset = "0") == "1"
save_et_series <- Sys.getenv("SAVE_ET_SERIES", unset = "0") == "1"

segments <- parse_period_segments(segments_arg[1], segments_arg[2])

metrics_dir <- file.path(run_dir, "metrics")
dir.create(metrics_dir, recursive = TRUE, showWarnings = FALSE)
tag <- if (nzchar(suffix)) paste0("_", suffix) else ""

# Looks for a file of the basin in COMMON_BASIN_DIR and, for compatibility,
# in the basin folders used by the previous version.
find_basin_file <- function(name) {
  cand <- c(
    file.path(Sys.getenv("COMMON_BASIN_DIR", unset = ""), name),
    file.path(Sys.getenv("FINAL_BASIN_DIR", unset = ""), name),
    file.path(dirname(dirname(dirname(run_dir))), name)
  )
  cand <- cand[file.exists(cand) & nzchar(dirname(cand))]
  if (length(cand) == 0) stop("Not found: ", name, " (set COMMON_BASIN_DIR)")
  cand[1]
}

# ------------------------------------------------------------
# 1. Q: simulated (mizuRoute, sub-daily -> daily mean) vs observed
# ------------------------------------------------------------

sim_file <- file.path(metrics_dir, "runoffOut.csv")
if (!file.exists(sim_file)) stop("File not found: ", sim_file)

sim <- read.csv(sim_file, stringsAsFactors = FALSE)
if (!all(c("Date", route_method) %in% names(sim))) {
  stop("runoffOut.csv must have Date and ", route_method, ". It has: ", paste(names(sim), collapse = ", "))
}

# Date comes as "1992-04-01T01:00:00Z" (UTC): the day is the prefix.
sim_day <- as.Date(substr(sim$Date, 1, 10))
sim_q <- tapply(as.numeric(sim[[route_method]]), sim_day, mean, na.rm = TRUE)
sim_q <- data.frame(Date = as.Date(names(sim_q)), Q_sim = as.numeric(sim_q))

# Consistency of the dates VIC -> mizuRoute -> metrics: the routed streamflow
# must cover the whole requested period. If not (e.g. a mizuRoute control
# with <sim_end> before the end of the period), the metric would be computed
# silently with fewer days.
sim_range <- range(sim_q$Date[is.finite(sim_q$Q_sim)])
if (min(segments$start) < sim_range[1] || max(segments$end) > sim_range[2]) {
  stop("The simulated streamflow (", sim_range[1], " to ", sim_range[2], ") does not cover the requested period (",
       min(segments$start), " to ", max(segments$end), "). Check the period of the Globals and of mizuRoute.")
}

obs_file <- find_basin_file(paste0("obs_basin_daily_", basin_id, ".csv"))
obs <- read.csv(obs_file, stringsAsFactors = FALSE)
if (!all(c("Date", "Q_obs") %in% names(obs))) stop("Expected columns Date,Q_obs in ", obs_file)
obs <- data.frame(Date = as.Date(obs$Date), Q_obs = suppressWarnings(as.numeric(obs$Q_obs)))

q <- merge(obs, sim_q, by = "Date")
q <- q[in_segments(q$Date, segments) & is.finite(q$Q_obs) & is.finite(q$Q_sim), ]
q <- q[order(q$Date), ]

if (nrow(q) < 30) stop("Too few days with observed and simulated Q: n = ", nrow(q))

k12  <- kge(q$Q_obs, q$Q_sim, "2012")
k09  <- kge(q$Q_obs, q$Q_sim, "2009")
kinv <- kge_inv(q$Q_obs, q$Q_sim, "2012")

m <- list(
  KGE_Q = k12[["kge"]], r_Q = k12[["r"]], beta_Q = k12[["beta"]],
  gamma_Q = k12[["gamma"]], alpha_Q = k12[["alpha"]],
  KGE09_Q = k09[["kge"]],
  KGEinv_Q = kinv[["kge"]], r_invQ = kinv[["r"]], beta_invQ = kinv[["beta"]],
  gamma_invQ = kinv[["gamma"]], eps_invQ = kinv[["eps"]],
  NSE_Q = nse(q$Q_obs, q$Q_sim), PBIAS_Q = pbias(q$Q_obs, q$Q_sim),
  RMSE_Q = rmse(q$Q_obs, q$Q_sim),
  N_Q = nrow(q)
)

if (save_q_daily) {
  write.csv(q, file.path(metrics_dir, paste0("Q_daily_comparison", tag, ".csv")), row.names = FALSE)
}

# ------------------------------------------------------------
# 2. ET (optional): Esp per pixel, mean weighted by frac
# ------------------------------------------------------------

if (do_et) {

  et_file <- find_basin_file(paste0("et_pixel_8day_", basin_id, ".csv"))
  et_obs <- read.csv(et_file, stringsAsFactors = FALSE)
  et_obs$date <- as.Date(et_obs$date)
  et_obs <- et_obs[in_segments(et_obs$date, segments), ]
  if (nrow(et_obs) == 0) stop("No observed ET in the requested period: ", et_file)

  pixels <- unique(et_obs[, c("ID", "lat", "lon", "frac")])
  pixels$key <- paste0(round(pixels$lat, 5), "_", round(pixels$lon, 5))

  flux_files <- list.files(file.path(run_dir, "vic_outputs"), pattern = "^fluxes_", full.names = TRUE)
  if (length(flux_files) == 0) stop("No fluxes_ files in ", file.path(run_dir, "vic_outputs"))
  flux_lookup <- setNames(flux_files, flux_key_from_name(flux_files))

  px_out <- vector("list", nrow(pixels))
  et_series <- vector("list", nrow(pixels))

  for (i in seq_len(nrow(pixels))) {

    row <- data.frame(ID = pixels$ID[i], lat = pixels$lat[i], lon = pixels$lon[i], frac = pixels$frac[i],
                      Esp = NA_real_, r_s = NA_real_, gamma = NA_real_, alpha = NA_real_,
                      n_windows = 0L, status = "ok", stringsAsFactors = FALSE)
    f <- flux_lookup[pixels$key[i]]

    if (is.na(f)) {
      row$status <- "no_flux_file"
    } else {
      fx <- tryCatch(read_vic_fluxes(f), error = function(e) NULL)
      if (is.null(fx) || !"OUT_EVAP" %in% names(fx)) {
        row$status <- "flux_read_error"
      } else {
        # Day as an integer key yyyymmdd (2026-10-14): same groups and same
        # order of summation as grouping by Date, but only the ~7,700 days are
        # converted to Date and not the ~61,000 3-hourly rows
        # (as.Date(sprintf()) per row cost 0.16 s per cell).
        key <- fx$YEAR * 10000 + fx$MONTH * 100 + fx$DAY
        daily <- tapply(fx$OUT_EVAP, key, sum, na.rm = TRUE)
        o <- et_obs[et_obs$ID == pixels$ID[i], ]
        o <- o[order(o$date), ]
        s <- et_window_sums(as.Date(names(daily), format = "%Y%m%d"), as.numeric(daily), o$date)
        ok <- is.finite(s)
        row$n_windows <- sum(ok)
        if (save_et_series && any(ok)) {
          et_series[[i]] <- data.frame(ID = pixels$ID[i], frac = pixels$frac[i], date = o$date[ok],
                                       ET_obs = o$ET[ok], ET_sim = s[ok])
        }
        if (sum(ok) < min_windows) {
          row$status <- "too_few_windows"
        } else {
          e <- esp(o$ET[ok], s[ok])
          row[c("Esp", "r_s", "gamma", "alpha")] <- as.list(e[c("esp", "r_s", "gamma", "alpha")])
          if (!is.finite(e[["esp"]])) row$status <- "degenerate_esp"
        }
      }
    }
    px_out[[i]] <- row
  }

  px <- do.call(rbind, px_out)
  v <- px[is.finite(px$Esp), ]

  if (save_et_pixels || nrow(v) == 0) {
    write.csv(px, file.path(metrics_dir, paste0("et_pixel_metrics", tag, ".csv")), row.names = FALSE)
  }
  if (save_et_series) {
    write.csv(do.call(rbind, et_series), file.path(metrics_dir, paste0("ET_8day_pixels", tag, ".csv")), row.names = FALSE)
  }
  if (nrow(v) == 0) stop("No pixel with a valid Esp(ET) (see et_pixel_metrics", tag, ".csv)")

  wmean <- function(x) sum(x * v$frac) / sum(v$frac)
  m <- c(m, list(
    ESP_ET = wmean(v$Esp), r_s_ET = wmean(v$r_s), gamma_ET = wmean(v$gamma), alpha_ET = wmean(v$alpha),
    N_PIXELS_ET = nrow(px), N_PIXELS_ET_VALID = nrow(v),
    WEIGHT_COVERAGE_ET = sum(v$frac) / sum(pixels$frac)
  ))
}

# ------------------------------------------------------------
# 3. Objective and outputs
# ------------------------------------------------------------

obj <- compute_objective(objective_name, m, w_q = w_q, w_et = w_et)

if (!is.finite(obj$OF)) {
  write.csv(as.data.frame(m), file.path(metrics_dir, paste0("metrics_failure", tag, ".csv")), row.names = FALSE)
  stop("Non-finite objective function (", objective_name, "). See metrics_failure", tag, ".csv")
}

out <- c(
  list(basin_id = basin_id,
       period_start = segments_arg[1], period_end = segments_arg[2],
       calib_objective = objective_name, OF = obj$OF, OF_direction = obj$direction,
       fitness = obj$fitness),
  m
)

write.csv(as.data.frame(out, stringsAsFactors = FALSE),
          file.path(metrics_dir, paste0("metrics", tag, ".csv")), row.names = FALSE)

writeLines(sprintf("%.10f", obj$fitness), file.path(metrics_dir, paste0("objective", tag, ".txt")))

num <- m[vapply(m, is.numeric, logical(1))]
writeLines(
  c(sprintf("%.6f\t#OBJ", obj$OF),
    sprintf("%.6f\t#%s", unlist(num), names(num))),
  file.path(metrics_dir, paste0("trial_stats", tag, ".txt"))
)

message(objective_name, ": OF = ", signif(obj$OF, 8), " (", obj$direction, "), KGE_Q = ",
        signif(m$KGE_Q, 6), if (do_et) paste0(", Esp_ET = ", signif(m$ESP_ET, 6)) else "")
