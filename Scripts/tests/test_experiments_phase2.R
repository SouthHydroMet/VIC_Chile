#!/usr/bin/env Rscript
# ============================================================
# test_experiments_phase2.R -- checks of test_experiments_phase2.sh
# (2026-12-06; see the header of the .sh). Subcommands:
#
#   preflight <report_dir> <env_csv> <basin>
#       Without running VIC, for the 120 basins and the 4 experiments:
#       - the .env files: objective, OUTVARS, weights and minimum of ET windows; same
#         periods, bounds and initial moisture in the 4;
#       - the formulas of metrics_lib.R against hydroGOF and against a version
#         written separately (KGE 2012 and 2009, KGE(1/Q) with the epsilon of Pushpalatha,
#         Esp) and compute_objective() with known values (OF and sign);
#       - the periods of the v2 Excel file: mod contains eval1, calib and eval2, which are
#         consecutive; warm-up >= 3 years before the first evaluated day; the
#         forcings (VIC_FORCINGS) cover the simulation period;
#       - observations: days with Q in calib/eval1/eval2 (05_Metrics.R asks for
#         >= 30) and ET of MOD16 (pixels, covered area, windows per pixel);
#       - the GA manifests of the 4 experiments (the 120 basins).
#       Writes <report_dir>/observation_coverage.csv and periods.csv.
#   ga <basin_dir> <exp> <n_gen> <out_csv>
#       Result of a short GA: generations 1..n_gen, eval_id without repeats,
#       config.txt of the experiment, OF recomputed from its components with
#       compute_objective() and fitness with the sign of the objective, Esp(ET) only
#       in the objectives with ET, best = maximum fitness, parameters within bounds.
#   final <basin_dir> <exp> <out_csv>
#       Final run: fitness equal to that of the GA, metrics of Q, 1/Q and ET in calib,
#       eval1, eval2, eval and calib_eval, and series of the simulation period.
#   submit <stub_log> <manifest> <exp> <skipped>
#       Calls to sbatch of submit_ga.sh (simulated sbatch): chains with
#       afterany, time, partition, cores and name as in the manifest, and
#       the skipped basins (DONE or in the queue) without jobs.
# Prints PASS/FAIL per check and exits with 1 if any fails.
# ============================================================

args <- commandArgs(trailingOnly = TRUE)
cmd  <- args[1]
root <- Sys.getenv("ROOT_DIR")
if (!nzchar(root)) stop("ROOT_DIR is missing (use test_experiments_phase2.sh)")
scripts <- file.path(root, "Scripts")

suppressPackageStartupMessages(source(file.path(scripts, "calibration_common.R")))
source(file.path(scripts, "metrics_lib.R"))
source(file.path(scripts, "vic_forcings.R"))

n_fail <- 0
check <- function(ok, msg) {
  ok <- isTRUE(all(ok))
  cat(sprintf("%s %s\n", if (ok) "PASS" else "FAIL", msg))
  if (!ok) n_fail <<- n_fail + 1
  invisible(ok)
}
close_to <- function(a, b, tol = 1e-10) isTRUE(all(abs(as.numeric(a) - as.numeric(b)) <= tol * pmax(1, abs(as.numeric(b)))))

EXP_OBJ <- c(E1_Q_dist = "E1_Q", E2_QET_dist = "E2_QET", E3_KGE_dist = "E3_KGE", E4_GQET_dist = "E4_GQET")

append_row <- function(df, f) {
  write.table(df, f, sep = ",", row.names = FALSE, col.names = !file.exists(f), append = file.exists(f))
}

# ============================================================
if (cmd == "preflight") {
# ============================================================
  report <- args[2]; env_csv <- args[3]; test_basin <- args[4]
  dir.create(report, recursive = TRUE, showWarnings = FALSE)

  cat("\n== P0.1 Experiments (.env)\n")
  env <- read.csv(env_csv, stringsAsFactors = FALSE, colClasses = "character")
  check(setequal(env$exp, names(EXP_OBJ)), paste("the 4 experiments:", paste(env$exp, collapse = ", ")))
  for (i in seq_len(nrow(env))) {
    e <- env[i, ]
    spec <- tryCatch(get_objective_spec(e$CALIB_OBJECTIVE), error = function(err) NULL)
    ov <- strsplit(e$OUTVARS, ",")[[1]]
    check(identical(e$EXP_FOLDER, e$exp) && identical(e$CALIB_OBJECTIVE, unname(EXP_OBJ[e$exp])) && !is.null(spec),
          sprintf("%s: EXP_FOLDER and CALIB_OBJECTIVE = %s", e$exp, e$CALIB_OBJECTIVE))
    if (is.null(spec)) next
    check(all(c("OUT_RUNOFF", "OUT_BASEFLOW") %in% ov) && (("OUT_EVAP" %in% ov) == spec$needs_et),
          sprintf("%s: OUTVARS %s (OUT_EVAP %s)", e$exp, e$OUTVARS, if (spec$needs_et) "needed" else "not needed"))
    if (spec$needs_et) {
      check(e$OF_W_Q == "0.8" && e$OF_W_ET == "0.2" && e$MIN_N_ET_WINDOWS == "3",
            sprintf("%s: Q/ET weights %s/%s and minimum of ET windows %s", e$exp, e$OF_W_Q, e$OF_W_ET, e$MIN_N_ET_WINDOWS))
    }
  }
  check(length(unique(env$PERIODS_FILE)) == 1 && basename(env$PERIODS_FILE[1]) == "Basin_dates_to_run_v2.xlsx",
        paste("the 4 with the same Excel file of periods:", basename(env$PERIODS_FILE[1])))
  check(length(unique(env$PARAM_BOUNDS_FILE)) == 1 && basename(env$PARAM_BOUNDS_FILE[1]) == "param_bounds_phase2_dist.csv",
        paste("the 4 with the same bounds:", basename(env$PARAM_BOUNDS_FILE[1])))
  check(all(env$INIT_MOIST_FROM_DEPTH == "1"), "the 4 with INIT_MOIST_FROM_DEPTH=1")

  cat("\n== P0.2 Formulas (metrics_lib.R)\n")
  set.seed(981983103)
  obs <- rgamma(800, shape = 1.5, rate = 0.3)
  sim <- pmax(0.01, 0.9 * obs * exp(rnorm(800, 0, 0.3)) + rnorm(800, 0.5, 0.4))
  my_kge <- function(o, s, var) {
    r <- cor(s, o); b <- mean(s) / mean(o)
    v <- if (var == "gamma") (sd(s) / mean(s)) / (sd(o) / mean(o)) else sd(s) / sd(o)
    1 - sqrt((r - 1)^2 + (v - 1)^2 + (b - 1)^2)
  }
  eps <- mean(obs) / 100
  check(close_to(kge(obs, sim, "2012")[["kge"]], my_kge(obs, sim, "gamma")), "KGE 2012 (gamma = ratio of CV) = formula written separately")
  check(close_to(kge(obs, sim, "2009")[["kge"]], my_kge(obs, sim, "alpha")), "KGE 2009 (alpha = ratio of sd) = formula written separately")
  check(close_to(kge_inv(obs, sim, "2012")[["kge"]], my_kge(1 / (obs + eps), 1 / (sim + eps), "gamma")),
        "KGE(1/Q) = KGE 2012 of 1/(Q + mean(Q_obs)/100)")
  if (requireNamespace("hydroGOF", quietly = TRUE)) {
    h12 <- hydroGOF::KGE(sim, obs, method = "2012")
    h09 <- hydroGOF::KGE(sim, obs, method = "2009")
    hiv <- tryCatch(hydroGOF::KGE(sim, obs, method = "2012", fun = function(x) 1 / x, epsilon.type = "Pushpalatha2012"),
                    error = function(err) NA)
    check(close_to(kge(obs, sim, "2012")[["kge"]], h12, 1e-12) && close_to(kge(obs, sim, "2009")[["kge"]], h09, 1e-12),
          sprintf("KGE 2012 and 2009 = hydroGOF %s", as.character(packageVersion("hydroGOF"))))
    check(close_to(kge_inv(obs, sim, "2012")[["kge"]], hiv, 1e-12), "KGE(1/Q) = hydroGOF (fun = 1/x, epsilon Pushpalatha2012)")
  } else cat("(hydroGOF not installed: only the formula written separately)\n")
  my_esp <- function(o, s) {
    rs <- cor(rank(o), rank(s)); g <- (sd(s) / mean(s)) / (sd(o) / mean(o))
    a <- 1 - sqrt(mean((scale(s)[, 1] - scale(o)[, 1])^2))
    1 - sqrt((1 - rs)^2 + (1 - g)^2 + (1 - a)^2)
  }
  et_o <- obs[1:60] / 10; et_s <- sim[1:60] / 12
  check(close_to(esp(et_o, et_s)[["esp"]], my_esp(et_o, et_s)), "Esp (Spearman, ratio of CV, 1 - RMSE of z) = formula written separately")
  check(close_to(esp(8 * et_o, et_s)[["esp"]], esp(et_o, et_s)[["esp"]]), "Esp does not change if the observed ET is multiplied by 8")
  m <- list(KGE_Q = 0.7, KGEinv_Q = 0.5, ESP_ET = 0.3, KGE09_Q = 0.65)
  expect <- list(E1_Q = c(0.6, 1), E3_KGE = c(0.7, 1),
                 E4_GQET = c(sqrt(0.8 * 0.4^2 + 0.2 * 0.7^2), -1), E2_QET = c(sqrt(0.8 * 0.3^2 + 0.2 * 0.7^2), -1))
  for (o in names(expect)) {
    r <- compute_objective(o, m, 0.8, 0.2)
    check(close_to(r$OF, expect[[o]][1]) && close_to(r$fitness, expect[[o]][2] * expect[[o]][1]),
          sprintf("%s: OF = %.6f, fitness = %.6f (%s)", o, r$OF, r$fitness, r$direction))
  }

  cat("\n== P0.3 Periods of the 120 basins\n")
  basins <- trimws(readLines(file.path(scripts, "hpc", "basin_list_120.txt")))
  basins <- basins[nzchar(basins) & !startsWith(basins, "#")]
  pf <- env$PERIODS_FILE[1]
  fset <- vic_forcing_set()
  P <- do.call(rbind, lapply(basins, function(b) {
    g <- function(p) get_basin_period(pf, b, p)
    mo <- g("mod"); e1 <- g("eval"); ca <- g("calib"); e2 <- g("eval2")
    data.frame(basin = b, mod_start = mo$start_date, mod_end = mo$end_date, eval1_start = e1$start_date, eval1_end = e1$end_date,
               calib_start = ca$start_date, calib_end = ca$end_date, eval2_start = e2$start_date, eval2_end = e2$end_date)
  }))
  check(nrow(P) == 120, paste(nrow(P), "basins with the 4 periods"))
  check(all(P$mod_start <= P$eval1_start & P$eval1_end + 1 == P$calib_start & P$calib_end + 1 == P$eval2_start & P$eval2_end <= P$mod_end),
        "eval1, calib and eval2 consecutive and within the simulation period")
  warm <- as.numeric(P$eval1_start - P$mod_start) / 365.25
  check(all(warm >= 3 - 1e-9), sprintf("warm-up before eval1 of %.0f to %.0f years (before calib, %.0f to %.0f)",
        min(warm), max(warm), min(as.numeric(P$calib_start - P$mod_start) / 365.25), max(as.numeric(P$calib_start - P$mod_start) / 365.25)))
  sim_start <- as.POSIXct(paste(P$mod_start, "01:00"), tz = "UTC"); sim_end <- as.POSIXct(paste(P$mod_end, "22:00"), tz = "UTC")
  check(all(sim_start >= fset$first & sim_end <= fset$last),
        sprintf("forcings %s (%s to %s) cover the simulation period of the 120", fset$name, format(fset$first, "%Y-%m-%d %H h"),
                format(fset$last, "%Y-%m-%d %H h")))
  combos <- aggregate(basin ~ mod_start + mod_end + eval1_start + eval1_end + calib_start + calib_end + eval2_start + eval2_end,
                      data = P, FUN = length)
  names(combos)[names(combos) == "basin"] <- "n_basins"
  write.csv(P, file.path(report, "periods.csv"), row.names = FALSE)
  write.csv(combos[order(-combos$n_basins), ], file.path(report, "period_combinations.csv"), row.names = FALSE)

  cat("\n== P0.4 Observations of the 120 basins (daily Q and ET of MOD16)\n")
  cov_all <- read.csv(file.path(root, "08_Calibration", "common", "rs_obs_coverage_summary.csv"), colClasses = c(basin_id = "character"))
  per_list <- function(p) list(eval1 = c(p$eval1_start, p$eval1_end), calib = c(p$calib_start, p$calib_end), eval2 = c(p$eval2_start, p$eval2_end))
  C <- do.call(rbind, lapply(seq_len(nrow(P)), function(i) {
    p <- P[i, ]; b <- p$basin; pl <- per_list(p)
    q <- read.csv(file.path(root, "08_Calibration", "common", b, paste0("obs_basin_daily_", b, ".csv")))
    q$Date <- as.Date(q$Date); q <- q[is.finite(q$Q_obs), ]
    et <- read.csv(file.path(root, "08_Calibration", "common", b, paste0("et_pixel_8day_", b, ".csv")))
    et$date <- as.Date(et$date)
    row <- data.frame(basin = b)
    for (nm in names(pl)) {
      d <- pl[[nm]]; n_days <- as.numeric(d[2] - d[1]) + 1
      row[[paste0("Q_days_", nm)]] <- sum(q$Date >= d[1] & q$Date <= d[2])
      row[[paste0("Q_frac_", nm)]] <- round(row[[paste0("Q_days_", nm)]] / n_days, 3)
      w <- table(et$ID[et$date >= d[1] & et$date <= d[2] & is.finite(et$ET)])
      row[[paste0("ET_windows_min_", nm)]] <- if (length(w)) min(w) else 0
    }
    row$ET_pixels <- length(unique(et$ID))
    row$ET_area_frac <- cov_all$ET_area_frac[cov_all$basin_id == b][1]
    row$ET_end_date <- max(et$date)
    row
  }))
  write.csv(C, file.path(report, "observation_coverage.csv"), row.names = FALSE)
  check(all(C$Q_days_calib >= 30), sprintf("Q in calib: minimum %d days (05_Metrics.R asks for 30); median coverage %.0f %%",
        min(C$Q_days_calib), 100 * median(C$Q_frac_calib)))
  # eval1 must have Q in every basin; eval2 is a single year (WY2018) and some basins have no data: it is a warning
  # (09_final_metrics.R skips that period and "eval" = eval1 U eval2 is left with eval1 only), not a failure of the pipeline.
  low1 <- C$basin[C$Q_days_eval1 < 30]
  check(length(low1) == 0, sprintf("Q in eval1: >= 30 days in %d of 120 (median coverage %.0f %%)", 120 - length(low1),
        100 * median(C$Q_frac_eval1)))
  low2 <- C[C$Q_days_eval2 < 30, c("basin", "Q_days_eval2")]
  cat(sprintf("WARN Q in eval2 (WY2018): >= 30 days in %d of 120; without eval2 metrics (\"eval\" is left with eval1 only): %s\n",
              120 - nrow(low2), paste(sprintf("%s (%d d)", low2$basin, low2$Q_days_eval2), collapse = ", ")))
  check(all(C$ET_pixels > 0 & C$ET_windows_min_calib >= 3),
        sprintf("ET in calib: all with pixels and >= 3 windows per pixel (minimum %d)", min(C$ET_windows_min_calib)))
  part <- C[C$ET_area_frac < 0.999, c("basin", "ET_area_frac")]
  cat(sprintf("     ET covers the whole basin in %d of 120; partial: %s\n", 120 - nrow(part),
              if (nrow(part)) paste(sprintf("%s (%.1f %%)", part$basin, 100 * part$ET_area_frac), collapse = ", ") else "none"))
  check(all(C$ET_end_date >= P$eval2_end - 8), sprintf("ET until %s: covers eval2", min(C$ET_end_date)))

  cat("\n== P0.5 GA manifests\n")
  # Each job has to fit on a node of every partition of its list and in the maximum time of all of them
  # (ARC: sinfo and scontrol of 2026-12-06 and 2026-12-14). Before (until 2026-12-14) at most 40 cores
  # were required; since the mixed heavy tier there are jobs of 48 and 96 (make_ga_manifest.R).
  NODE_CORES <- c(cpu2019 = 40, cpu2021 = 48, cpu2022 = 52, cpu2023 = 64, cpu2025 = 128,
                  "cpu2019-bf05" = 40, "cpu2021-bf24" = 48, "cpu2022-bf24" = 52)
  PART_MAX_H <- c(cpu2019 = 168, cpu2021 = 168, cpu2022 = 168, cpu2023 = 168, cpu2025 = 168,
                  "cpu2019-bf05" = 5, "cpu2021-bf24" = 24, "cpu2022-bf24" = 24)
  fits <- function(cpus, partition, time) {
    p <- strsplit(partition, "|", fixed = TRUE)[[1]]
    d <- as.integer(strsplit(sub("-", ":", time), ":")[[1]])
    h <- d[1] * 24 + d[2] + d[3] / 60 + d[4] / 3600
    length(p) > 0 && !anyNA(NODE_CORES[p]) && as.integer(cpus) <= min(NODE_CORES[p]) && h <= min(PART_MAX_H[p])
  }
  mf <- list()
  for (e in names(EXP_OBJ)) {
    f <- file.path(scripts, "hpc", "ga", paste0("ga_manifest_", e, ".csv"))
    if (!check(file.exists(f), paste(basename(f), "exists"))) next
    x <- read.csv(f, colClasses = "character"); mf[[e]] <- x
    ok_fmt <- setequal(x$basin, basins) && !anyDuplicated(x$basin) && all(grepl("^[0-9]+$", x$cpus)) &&
      all(grepl("^[0-9]+-[0-9]{2}:[0-9]{2}:[0-9]{2}$", x$time)) && all(as.integer(x$n_chain) >= 2)
    ok_fit <- ok_fmt && all(mapply(fits, x$cpus, x$partition, x$time))
    check(ok_fit,
          sprintf("%s: 120 basins, cores %s, links %s to %s; every job fits on a node and in the time of its partitions",
                  basename(f), paste(sort(unique(as.integer(x$cpus))), collapse = "/"),
                  min(as.integer(x$n_chain)), max(as.integer(x$n_chain))))
  }
  if (length(mf) == 4) check(all(vapply(mf, function(x) identical(x, mf[[1]]), logical(1))), "the 4 manifests are equal")

  cat("\n== P0.6 Inputs of", test_basin, "on this machine\n")
  fdir <- file.path(root, fset$dirname, test_basin)
  check(dir.exists(fdir) && length(list.files(fdir, "^data_")) > 0,
        sprintf("forcings %s of %s (%d files)", fset$name, test_basin, length(list.files(fdir, "^data_"))))
  n_basins_forc <- sum(dir.exists(file.path(root, fset$dirname, basins)))
  cat(sprintf("     basins with forcings %s on this machine: %d of 120\n", fset$name, n_basins_forc))
}

# ============================================================
if (cmd == "ga") {
# ============================================================
  bd <- args[2]; e <- args[3]; n_gen <- as.integer(args[4]); out_csv <- args[5]
  obj <- unname(EXP_OBJ[e]); spec <- get_objective_spec(obj)
  rd <- file.path(bd, "results")
  h <- read.csv(file.path(rd, "eval_history.csv"), stringsAsFactors = FALSE)
  g <- read.csv(file.path(rd, "generations.csv"))
  cfg <- readLines(file.path(rd, "config.txt"))
  be <- read.csv(file.path(rd, "best_eval.csv"))
  bp <- read.csv(file.path(rd, "best_params.csv"))
  ok <- is.finite(h$objective)

  check(identical(as.integer(g$generation), seq_len(n_gen)), sprintf("%s: generations %s", e, paste(g$generation, collapse = ",")))
  check(!anyDuplicated(h$eval_id) && all(tabulate(h$generation) <= as.integer(sub("^n_pop=", "", grep("^n_pop=", cfg, value = TRUE)))),
        sprintf("%s: %d evaluations (%s per generation), without repeated eval_id", e, nrow(h), paste(tabulate(h$generation), collapse = "/")))
  check(sum(ok) > 0, sprintf("%s: %d valid, %d failed", e, sum(ok), sum(!ok)))
  check(paste0("calib_objective=", obj) %in% cfg && any(grepl("^vic_forcings=vic_chile ", cfg)) &&
          any(grepl("^period_calib=", cfg)) && any(grepl("^seed=981983103$", cfg)),
        sprintf("%s: config.txt with %s, vic_chile and seed 981983103", e, obj))
  of_re <- vapply(which(ok), function(i) compute_objective(obj, as.list(h[i, ]), 0.8, 0.2)$OF, numeric(1))
  sgn <- if (spec$direction == "max") 1 else -1
  check(close_to(of_re, h$OF[ok], 1e-9) && close_to(h$objective[ok], sgn * h$OF[ok], 1e-9),
        sprintf("%s: OF recomputed from its components and fitness = %sOF", e, if (sgn > 0) "" else "-"))
  esp_ok <- if (spec$needs_et) all(is.finite(h$ESP_ET[ok])) else all(is.na(h$ESP_ET))
  check(esp_ok, sprintf("%s: Esp(ET) %s", e, if (spec$needs_et) "in every valid evaluation" else "empty (objective without ET)"))
  check(close_to(be$objective[1], max(h$objective[ok]), 1e-12), sprintf("%s: best_eval.csv = the one with the highest fitness", e))
  b <- read_param_bounds(Sys.getenv("PARAM_BOUNDS_FILE"))
  v <- setNames(bp$value, bp$parameter)[b$parameter]
  check(all(is.finite(v) & v >= b$lower - 1e-12 & v <= b$upper + 1e-12), sprintf("%s: %d parameters of the best within their bounds", e, length(v)))

  best <- h[ok, ][which.max(h$objective[ok]), ]
  append_row(data.frame(experiment = e, objective = obj, direction = spec$direction, generations = n_gen,
                        evaluations = nrow(h), failed = sum(!ok), best_OF = best$OF, KGE_Q = best$KGE_Q,
                        KGEinv_Q = best$KGEinv_Q, ESP_ET = best$ESP_ET, best_generation = best$generation), out_csv)
  cat(sprintf("BEST_OF=%.5f\n", best$OF))
}

# ============================================================
if (cmd == "final") {
# ============================================================
  bd <- args[2]; e <- args[3]; out_csv <- args[4]
  fd <- file.path(bd, "final")
  r <- as.numeric(sub(".*=", "", readLines(file.path(fd, "reproducibility.txt"))))
  check(length(r) == 2 && all(is.finite(r)) && abs(r[1] - r[2]) < 1e-6,
        sprintf("%s: fitness of the final run = that of the GA (%.8f / %.8f)", e, r[1], r[2]))
  x <- read.csv(file.path(fd, "metrics_long.csv"), stringsAsFactors = FALSE)
  per <- c("calib", "eval1", "eval2", "eval", "calib_eval")
  has <- function(p, v, mt) any(x$period == p & x$variable == v & x$metric == mt & is.finite(x$value))
  check(all(vapply(per, function(p) has(p, "Q", "KGE") && has(p, "1/Q", "KGE") && has(p, "ET", "ESP"), logical(1))),
        sprintf("%s: KGE(Q), KGE(1/Q) and Esp(ET) in %s", e, paste(per, collapse = ", ")))
  val <- function(p, v, mt) { y <- x$value[x$period == p & x$variable == v & x$metric == mt]; if (length(y)) y[1] else NA }
  of_cal <- val("calib", "objective", "OF")
  be <- read.csv(file.path(bd, "results", "best_eval.csv"))
  check(close_to(of_cal, be$OF[1], 1e-6), sprintf("%s: calib OF of the final run = that of the GA (%.6f)", e, of_cal))
  q <- read.csv(file.path(fd, "Q_daily_full.csv")); q$Date <- as.Date(q$Date)
  mo <- get_basin_period(Sys.getenv("PERIODS_FILE"), basename(bd), "mod")
  check(min(q$Date) == mo$start_date && max(q$Date) == mo$end_date && all(is.finite(q$Q_sim)),
        sprintf("%s: daily simulated Q from %s to %s", e, min(q$Date), max(q$Date)))
  append_row(data.frame(experiment = e, OF_calib = of_cal,
                        KGE_Q_calib = val("calib", "Q", "KGE"), KGE_Q_eval = val("eval", "Q", "KGE"),
                        KGEinv_Q_calib = val("calib", "1/Q", "KGE"), KGEinv_Q_eval = val("eval", "1/Q", "KGE"),
                        ESP_ET_calib = val("calib", "ET", "ESP"), ESP_ET_eval = val("eval", "ET", "ESP"),
                        PBIAS_Q_calib = val("calib", "Q", "PBIAS"), PBIAS_Q_eval = val("eval", "Q", "PBIAS")), out_csv)
}

# ============================================================
if (cmd == "submit") {
# ============================================================
  stub_log <- args[2]; manifest <- args[3]; e <- args[4]
  skipped <- if (length(args) >= 5 && nzchar(args[5])) strsplit(args[5], ",")[[1]] else character(0)
  m <- read.csv(manifest, colClasses = "character")
  calls <- if (file.exists(stub_log)) readLines(stub_log) else character(0)
  opt <- function(line, key) { t <- strsplit(line, " ")[[1]]; v <- grep(paste0("^--", key, "="), t, value = TRUE); if (length(v)) sub("^[^=]*=", "", v[1]) else NA_character_ }
  jobs <- data.frame(basin = sub(paste0("^GA_", e, "_"), "", vapply(calls, opt, "", key = "job-name")),
                     dep = vapply(calls, opt, "", key = "dependency"), time = vapply(calls, opt, "", key = "time"),
                     part = vapply(calls, opt, "", key = "partition"), cpus = vapply(calls, opt, "", key = "cpus-per-task"),
                     stringsAsFactors = FALSE)
  jobs$jid <- seq_len(nrow(jobs)) + as.integer(Sys.getenv("STUB_JID0", "1000"))
  exp_m <- m[!m$basin %in% skipped, ]
  check(nrow(jobs) == sum(as.integer(exp_m$n_chain)) && setequal(unique(jobs$basin), exp_m$basin),
        sprintf("%s: %d calls to sbatch for %d basins (skipped: %s)", e, nrow(jobs), length(unique(jobs$basin)),
                if (length(skipped)) paste(skipped, collapse = ", ") else "none"))
  ok <- vapply(split(jobs, jobs$basin), function(j) {
    mm <- exp_m[exp_m$basin == j$basin[1], ]
    nrow(j) == as.integer(mm$n_chain) && is.na(j$dep[1]) &&
      all(j$dep[-1] == paste0("afterany:", j$jid[-nrow(j)])) &&
      all(j$time == mm$time & j$cpus == mm$cpus & j$part == gsub("|", ",", mm$partition, fixed = TRUE))
  }, logical(1))
  check(all(ok), sprintf("%s: afterany chains with the time, partition and cores of the manifest", e))
}

quit(status = if (n_fail > 0) 1 else 0)
