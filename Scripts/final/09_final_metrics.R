#!/usr/bin/env Rscript

# ============================================================
# 09_final_metrics.R
#
# Final evaluation of ONE basin from the run with the best
# parameters (run_final_best.sh). Uses 05_Metrics.R (same source of
# formulas as the calibration) for each set of periods of the v2 Excel:
#
#   calib       ti_calib..tf_calib
#   eval1       ti_eval..tf_eval      (before calib)
#   eval2       ti_eval2..tf_eval2    (after calib)
#   eval        eval1 U eval2         (union, without filling the gap)
#   calib_eval  calib U eval1 U eval2 (everything but the spin-up)
#
# Outputs in <out_dir> (default: parent folder of <run_dir>):
#   metrics_long.csv   basin_id, experiment, period, segments, variable,
#                      metric, value -- long format: adding variables
#                      (SWE, SM, ...) or new metrics does not change the format.
#   metrics_wide.csv   one row per period, one column per metric.
#   Q_daily_full.csv   Date, Q_obs, Q_sim: the whole simulation period
#                      (includes the spin-up; Q_obs NA where there is no data).
#   ET_8day_pixels_full.csv  ID, frac, date, ET_obs, ET_sim (MOD16 windows)
#   ET_8day_basin_full.csv   date, ET_obs, ET_sim, coverage: mean
#                      weighted by frac of the pixels with data on that day.
#   et_pixel_metrics_<period>.csv  Esp and components per pixel.
#
# Usage:
#   Rscript Scripts/final/09_final_metrics.R <basin_id> <run_dir> <experiment> [out_dir]
# Environment variables: PERIODS_FILE, CALIB_OBJECTIVE (and OF_W_Q/OF_W_ET),
# COMMON_BASIN_DIR, ET_BASIN_MIN_COVERAGE (default 0.5: dates with less
# observed area do not enter the basin-scale ET metrics).
# ============================================================

args <- commandArgs(trailingOnly = TRUE)
if (!(length(args) %in% c(3, 4))) {
  cat("Usage: Rscript 09_final_metrics.R <basin_id> <run_dir> <experiment> [out_dir]\n")
  quit(status = 1)
}

basin_id   <- args[1]
run_dir    <- normalizePath(args[2], mustWork = TRUE)
experiment <- args[3]
out_dir    <- if (length(args) == 4) args[4] else dirname(run_dir)
dir.create(out_dir, recursive = TRUE, showWarnings = FALSE)

script_dir  <- dirname(normalizePath(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE)[1])))
scripts_dir <- dirname(script_dir)
root_dir    <- Sys.getenv("ROOT_DIR", unset = dirname(scripts_dir))

source(file.path(scripts_dir, "calibration_common.R"))
source(file.path(scripts_dir, "metrics_lib.R"))

periods_file <- Sys.getenv("PERIODS_FILE", unset = file.path(root_dir, "Basin_dates_to_run_v2.xlsx"))
min_cov <- as.numeric(Sys.getenv("ET_BASIN_MIN_COVERAGE", unset = "0.5"))

p <- lapply(c(calib = "calib", eval1 = "eval", eval2 = "eval2", mod = "mod"),
            function(nm) get_basin_period(periods_file, basin_id, nm))

seg <- function(...) {
  x <- list(...)
  c(paste(vapply(x, function(z) format(z$start_date), ""), collapse = ","),
    paste(vapply(x, function(z) format(z$end_date), ""), collapse = ","))
}

sets <- list(
  calib      = seg(p$calib),
  eval1      = seg(p$eval1),
  eval2      = seg(p$eval2),
  eval       = seg(p$eval1, p$eval2),
  calib_eval = seg(p$eval1, p$calib, p$eval2)
)

common_dir <- Sys.getenv("COMMON_BASIN_DIR", unset = file.path(root_dir, "08_Calibration", "common", basin_id))
has_et <- file.exists(file.path(common_dir, paste0("et_pixel_8day_", basin_id, ".csv")))

run_metrics <- function(starts, ends, suffix, extra_env = character(0)) {
  env <- c(paste0("COMMON_BASIN_DIR=", common_dir),
           paste0("METRICS_ET=", as.integer(has_et)),
           "SAVE_ET_PIXELS=1", extra_env)
  st <- system2("Rscript", c(shQuote(file.path(scripts_dir, "05_Metrics.R")), basin_id,
                             shQuote(run_dir), starts, ends, suffix),
                env = env, stdout = TRUE, stderr = TRUE)
  status <- attr(st, "status")
  if (!is.null(status) && status != 0) {
    message("05_Metrics.R failed for ", suffix, ":\n", paste(st, collapse = "\n"))
    return(FALSE)
  }
  TRUE
}

# ------------------------------------------------------------
# 1. Metrics per set of periods
# ------------------------------------------------------------

long <- list()
wide <- list()

for (nm in names(sets)) {

  ok <- run_metrics(sets[[nm]][1], sets[[nm]][2], nm, "SAVE_Q_DAILY=0")
  if (!ok) next

  m <- read.csv(file.path(run_dir, "metrics", paste0("metrics_", nm, ".csv")), stringsAsFactors = FALSE)
  file.copy(file.path(run_dir, "metrics", paste0("et_pixel_metrics_", nm, ".csv")), out_dir, overwrite = TRUE)

  num <- names(m)[vapply(m, is.numeric, logical(1))]
  var <- ifelse(grepl("invQ$|^KGEinv_Q$", num), "1/Q",
         ifelse(grepl("_Q$", num), "Q",
         ifelse(grepl("_ET$", num), "ET", "objective")))
  met <- sub("_(invQ|Q|ET)$", "", num)
  met[num == "KGEinv_Q"] <- "KGE"
  met[num == "KGE09_Q"]  <- "KGE2009"

  long[[nm]] <- data.frame(basin_id = basin_id, experiment = experiment, period = nm,
                           segments = paste(sets[[nm]], collapse = " / "),
                           variable = var, metric = met, value = as.numeric(unlist(m[num])))
  wide[[nm]] <- cbind(data.frame(basin_id = basin_id, experiment = experiment, period = nm), m)
}

# ------------------------------------------------------------
# 2. Series of the whole simulation period
# ------------------------------------------------------------

sim <- read.csv(file.path(run_dir, "metrics", "runoffOut.csv"), stringsAsFactors = FALSE)
route_method <- Sys.getenv("ROUTE_METHOD", unset = "DWroutedRunoff")
q_sim <- tapply(as.numeric(sim[[route_method]]), as.Date(substr(sim$Date, 1, 10)), mean, na.rm = TRUE)
q <- data.frame(Date = as.Date(names(q_sim)), Q_sim = as.numeric(q_sim))
obs <- read.csv(file.path(common_dir, paste0("obs_basin_daily_", basin_id, ".csv")), stringsAsFactors = FALSE)
obs$Date <- as.Date(obs$Date)
q <- merge(q, obs[, c("Date", "Q_obs")], by = "Date", all.x = TRUE)
write.csv(q[, c("Date", "Q_obs", "Q_sim")], file.path(out_dir, "Q_daily_full.csv"), row.names = FALSE)

if (has_et) {

  mod <- seg(p$mod)
  if (run_metrics(mod[1], mod[2], "full", c("SAVE_Q_DAILY=0", "SAVE_ET_SERIES=1"))) {

    px <- read.csv(file.path(run_dir, "metrics", "ET_8day_pixels_full.csv"))
    px$date <- as.Date(px$date)
    file.copy(file.path(run_dir, "metrics", "ET_8day_pixels_full.csv"), out_dir, overwrite = TRUE)

    total_frac <- sum(unique(px[, c("ID", "frac")])$frac)
    agg <- do.call(rbind, lapply(split(px, px$date), function(d) {
      data.frame(date = d$date[1],
                 ET_obs = sum(d$ET_obs * d$frac) / sum(d$frac),
                 ET_sim = sum(d$ET_sim * d$frac) / sum(d$frac),
                 coverage = sum(d$frac) / total_frac)
    }))
    write.csv(agg, file.path(out_dir, "ET_8day_basin_full.csv"), row.names = FALSE)

    # Basin-scale ET (aggregated series), per set of periods.
    for (nm in names(sets)) {
      s <- parse_period_segments(sets[[nm]][1], sets[[nm]][2])
      a <- agg[in_segments(agg$date, s) & agg$coverage >= min_cov, ]
      if (nrow(a) < 3) next
      k <- kge(a$ET_obs, a$ET_sim, "2012")
      e <- esp(a$ET_obs, a$ET_sim)
      vals <- c(KGE = k[["kge"]], r = k[["r"]], beta = k[["beta"]], gamma = k[["gamma"]],
                ESP = e[["esp"]], PBIAS = pbias(a$ET_obs, a$ET_sim), N = nrow(a))
      long[[paste0(nm, "_etbasin")]] <- data.frame(
        basin_id = basin_id, experiment = experiment, period = nm,
        segments = paste(sets[[nm]], collapse = " / "),
        variable = "ET_basin", metric = names(vals), value = as.numeric(vals))
    }
  }
}

write.csv(do.call(rbind, long), file.path(out_dir, "metrics_long.csv"), row.names = FALSE)
if (length(wide) > 0) {
  cols <- unique(unlist(lapply(wide, names)))
  wide <- lapply(wide, function(w) { w[setdiff(cols, names(w))] <- NA; w[cols] })
  write.csv(do.call(rbind, wide), file.path(out_dir, "metrics_wide.csv"), row.names = FALSE)
}

cat("OK ", basin_id, " (", experiment, "): metrics in ", out_dir, "\n", sep = "")
