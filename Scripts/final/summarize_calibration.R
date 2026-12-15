#!/usr/bin/env Rscript
# ============================================================
# summarize_calibration.R -- summary of the CALIBRATION (what the GA left in
# results/, without a final run) of all the basins and experiments (2026-10-19).
# It serves to analyse the calibration metrics as soon as the GA finishes, before
# the final runs on the workstation (which add eval1/eval2 and the series:
# collect_final_results.R).
#
# Usage (on ARC, after an experiment; or wherever the exported results/ are):
#   source Scripts/config/machine.env && Rscript Scripts/final/summarize_calibration.R [out_dir] [EXP ...]
#   default: out_dir = 08_Calibration/<OPT>/calib_summary; EXP = all the
#   Scripts/experiments/*.env that have results. OPT_ALGORITHM=DDS does not apply
#   (it reads the structure of the GA).
#
# Reads from each 08_Calibration/GA/<EXP>/<BNA>/results/: best_eval.csv (the best
# evaluation: calib metrics, parameters and effective values), generations.csv
# (global best per generation, time, partition) and eval_history.csv(.gz)
# (evaluations and failed ones).
#
# Outputs in out_dir (small, to bring to the Mac):
#   calib_summary.csv      one row per basin and experiment: BNA, name, lat, lon,
#                          experiment, objective, calib period, finished (done), generations,
#                          evaluations, failed, hours, OF and its components in calib
#                          (KGE(Q) 2012 and its r/beta/gamma, KGE(1/Q), KGE09(Q), NSE,
#                          PBIAS, Esp(ET) if the objective uses it), convergence (OF in
#                          generations 25, 50, 75 and final; generation of the best), the
#                          21 parameters and the effective values (DEPTH_2, MAX_SNOW_TEMP,
#                          INFILT and DEPTH_3 min/mean/max).
#   calib_convergence.csv  one row per basin, experiment and generation: global best OF,
#                          best of the generation, minutes, failed and partition.
# The OF has its real sign (in E2/E4, the distance; the GA stores -OF).
# Calibration only: the evaluation metrics come from the final run.
# ============================================================

args <- commandArgs(trailingOnly = TRUE)
root <- Sys.getenv("ROOT_DIR", unset = getwd())
out_dir <- if (length(args) >= 1) args[1] else file.path(root, "08_Calibration", "GA", "calib_summary")
exps <- if (length(args) >= 2) args[-1] else
  sub("\\.env$", "", list.files(file.path(root, "Scripts", "experiments"), pattern = "\\.env$"))
dir.create(out_dir, recursive = TRUE, showWarnings = FALSE)

suppressPackageStartupMessages(source(file.path(root, "Scripts", "calibration_common.R")))
source(file.path(root, "Scripts", "metrics_lib.R"))

env_value <- function(exp, key) {
  f <- file.path(root, "Scripts", "experiments", paste0(exp, ".env"))
  l <- if (file.exists(f)) grep(paste0("^export ", key, "="), readLines(f), value = TRUE) else character(0)
  if (length(l) == 0) NA_character_ else gsub('"', "", sub(paste0("^export ", key, "="), "", l[1]))
}
read_gz_or_csv <- function(f) {
  if (file.exists(f)) return(read.csv(f, stringsAsFactors = FALSE))
  if (file.exists(paste0(f, ".gz"))) return(read.csv(paste0(f, ".gz"), stringsAsFactors = FALSE))
  NULL
}

meta_file <- file.path(root, "Scripts", "config", "basin_metadata_120.csv")
meta <- if (file.exists(meta_file)) read.csv(meta_file, stringsAsFactors = FALSE) else
  data.frame(BNA = character(0), name = character(0), lat = numeric(0), lon = numeric(0))
meta$BNA <- as.character(meta$BNA)

bounds <- tryCatch(read_param_bounds(file.path(root, "08_Calibration", "config", "param_bounds_phase2_dist.csv")),
                   error = function(e) NULL)
param_cols <- if (!is.null(bounds)) bounds$parameter else character(0)
metric_keep <- c("OF", "KGE_Q", "r_Q", "beta_Q", "gamma_Q", "KGEinv_Q", "KGE09_Q", "NSE_Q", "PBIAS_Q",
                 "N_Q", "ESP_ET", "r_s_ET", "gamma_ET", "alpha_ET", "N_PIXELS_ET_VALID")

rows <- list(); conv <- list()
for (e in exps) {
  obj <- env_value(e, "CALIB_OBJECTIVE")
  if (is.na(obj)) next
  sgn <- if (get_objective_spec(obj)$direction == "min") -1 else 1   # OF = sgn * fitness
  periods_file <- sub("\\$\\{ROOT_DIR\\}", root, env_value(e, "PERIODS_FILE"))
  exp_dir <- file.path(root, "08_Calibration", "GA", e)
  basins <- sort(basename(dirname(dirname(Sys.glob(file.path(exp_dir, "*", "results", "best_eval.csv"))))))
  cat(sprintf("%s (%s): %d basins with results\n", e, obj, length(basins)))

  for (b in basins) {
    rd <- file.path(exp_dir, b, "results")
    be <- read.csv(file.path(rd, "best_eval.csv"), stringsAsFactors = FALSE)[1, ]
    g  <- read_gz_or_csv(file.path(rd, "generations.csv"))
    eh <- read_gz_or_csv(file.path(rd, "eval_history.csv"))
    pr <- tryCatch(get_basin_period(periods_file, b, "calib"), error = function(err) list(start_date = NA, end_date = NA))
    mb <- meta[meta$BNA == b, ]

    of_at <- function(k) if (!is.null(g) && any(g$generation == k)) sgn * g$global_best_fitness[g$generation == k][1] else NA_real_
    n_gen <- if (!is.null(g)) max(g$generation) else NA
    best_gen <- if (!is.null(g)) g$generation[which(g$global_best_fitness == max(g$global_best_fitness))[1]] else NA

    r <- data.frame(BNA = b, name = if (nrow(mb)) mb$name[1] else NA, lat = if (nrow(mb)) mb$lat[1] else NA,
                    lon = if (nrow(mb)) mb$lon[1] else NA, experiment = e, objective = obj,
                    OF_direction = get_objective_spec(obj)$direction,
                    calib_start = as.character(pr$start_date), calib_end = as.character(pr$end_date),
                    done = file.exists(file.path(rd, "DONE")), generations = n_gen,
                    n_evals = if (!is.null(eh)) nrow(eh) else NA,
                    n_failed = if (!is.null(eh)) sum(!is.finite(eh$objective)) else NA,
                    hours = if (!is.null(g)) round(sum(g$elapsed_seconds, na.rm = TRUE) / 3600, 2) else NA,
                    last_partition = if (!is.null(g) && "partition" %in% names(g)) g$partition[nrow(g)] else NA,
                    stringsAsFactors = FALSE)
    for (cn in metric_keep) r[[cn]] <- if (cn %in% names(be)) be[[cn]] else NA
    r$OF_gen25 <- of_at(25); r$OF_gen50 <- of_at(50); r$OF_gen75 <- of_at(75)
    r$best_generation <- best_gen
    r$best_eval_id <- be$eval_id
    for (cn in c(param_cols, DERIVED_COLS)) r[[cn]] <- if (cn %in% names(be)) be[[cn]] else NA
    rows[[length(rows) + 1]] <- r

    if (!is.null(g)) {
      conv[[length(conv) + 1]] <- data.frame(
        BNA = b, experiment = e, generation = g$generation,
        best_OF_global = sgn * g$global_best_fitness, best_OF_gen = sgn * g$best_fitness,
        minutes = round(g$elapsed_seconds / 60, 2), n_failed = g$n_failed,
        partition = if ("partition" %in% names(g)) g$partition else NA)
    }
  }
}
if (length(rows) == 0) stop("No results/best_eval.csv in ", file.path(root, "08_Calibration", "GA"))

bind <- function(l) {
  cols <- unique(unlist(lapply(l, names)))
  do.call(rbind, lapply(l, function(x) { x[setdiff(cols, names(x))] <- NA; x[cols] }))
}
s <- bind(rows); cv <- bind(conv)
write.csv(s, file.path(out_dir, "calib_summary.csv"), row.names = FALSE)
write.csv(cv, file.path(out_dir, "calib_convergence.csv"), row.names = FALSE)

cat(sprintf("\n%d rows in %s (calib_summary.csv, calib_convergence.csv)\n", nrow(s), out_dir))
for (e in unique(s$experiment)) {
  x <- s[s$experiment == e, ]
  cat(sprintf("\n%s: %d basins (%d finished), %d failed evaluations in total, %.0f hours of GA\n",
              e, nrow(x), sum(x$done), sum(x$n_failed, na.rm = TRUE), sum(x$hours, na.rm = TRUE)))
  q <- function(v) paste(sprintf("%.2f", quantile(v, c(0, .25, .5, .75, 1), na.rm = TRUE)), collapse = " / ")
  cat("  OF         min/p25/median/p75/max:", q(x$OF), "\n")
  cat("  KGE(Q)                           :", q(x$KGE_Q), "\n")
  cat("  KGE(1/Q)                         :", q(x$KGEinv_Q), "\n")
  if (any(is.finite(x$ESP_ET))) cat("  Esp(ET)                          :", q(x$ESP_ET), "\n")
  dl <- abs(x$OF - x$OF_gen75)
  cat(sprintf("  Convergence: change of the OF between generation 75 and the final one: median %.4f, max %.4f (%s)\n",
              median(dl, na.rm = TRUE), max(dl, na.rm = TRUE), x$BNA[which.max(dl)]))
}
