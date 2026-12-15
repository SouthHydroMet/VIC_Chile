#!/usr/bin/env Rscript
# ============================================================
# collect_final_results.R -- gathers the final runs (run_final_best.sh /
# run_final_all.sh) of all the basins and experiments into tables for
# analysis and figures (2026-10-15).
#
# Usage (from ~/Tesis, on the workstation, after run_final_all.sh):
#   Rscript Scripts/final/collect_final_results.R [out_dir] [EXP ...]
#   default: out_dir = 08_Calibration/<OPT>/final_summary,
#            EXP = all the Scripts/experiments/*.env (those with final
#            runs: E1_Q_dist, E2_QET_dist, E3_KGE_dist, E4_GQET_dist...).
#   OPT_ALGORITHM=DDS for DDS results (default GA).
#   ET_PIXELS=1 also gathers the ET series per pixel (large file).
#
# Reads from each 08_Calibration/<OPT>/<EXP>/<BNA>/:
#   final/metrics_wide.csv, final/reproducibility.txt, final/Q_daily_full.csv,
#   final/ET_8day_basin_full.csv (and _pixels_), results/best_eval.csv.
#
# Outputs in out_dir:
#   final_summary.csv        one row per basin and experiment, like
#                            plot_data.xlsx: OF, KGE(Q), KGE(1/Q) and Esp(ET) in
#                            calib (no suffix), eval (.e = eval1 U eval2),
#                            eval1 (.e1) and eval2 (.e2), plus the checks.
#   final_metrics_long.csv   one row per basin, experiment and period (calib,
#                            eval1, eval2, eval, calib_eval) with all the
#                            metrics of 09_final_metrics.R, and the OF of each
#                            objective (OF_E1..OF_E4) computed on that run,
#                            to compare experiments with the same yardstick.
#   final_Q_daily_all.csv.gz        BNA, experiment, Date, Q_obs, Q_sim
#   final_ET_8day_basin_all.csv.gz  BNA, experiment, date, ET_obs, ET_sim, coverage
#   final_ET_8day_pixels_all.csv.gz (ET_PIXELS=1) BNA, experiment, ID, frac, date, ET_obs, ET_sim
# The series cover the whole simulation period (including the spin-up).
#
# Checks per basin and experiment (columns of final_summary.csv):
#   reproduce    |fitness of the final run - fitness of the calibration| < 1e-6
#                (fitness_diff holds the difference: ARC and the workstation have
#                a different glibc, and a difference in the last decimal does not matter)
#   calib_match  OF, KGE(Q), KGE(1/Q) and Esp(ET) of calib of the final run = those of
#                the best evaluation of the GA (results/best_eval.csv), with the same
#                tolerance; in E1 the calibration does not compute Esp(ET), so that one
#                is not compared
# Exits with code 1 if any check fails.
#
# KGE = Kling 2012; KGE(1/Q) with eps = mean(Q_obs)/100 (metrics_lib.R).
# E1 and E3 are maximized; E2 and E4 are distances and are minimized.
# ============================================================

args <- commandArgs(trailingOnly = TRUE)
root <- Sys.getenv("ROOT_DIR", unset = getwd())
opt  <- Sys.getenv("OPT_ALGORITHM", unset = "GA")
out_dir <- if (length(args) >= 1) args[1] else file.path(root, "08_Calibration", opt, "final_summary")
exps <- if (length(args) >= 2) args[-1] else
  sub("\\.env$", "", list.files(file.path(root, "Scripts", "experiments"), pattern = "\\.env$"))
dir.create(out_dir, recursive = TRUE, showWarnings = FALSE)

source(file.path(root, "Scripts", "metrics_lib.R"))

env_value <- function(exp, key, default) {
  f <- file.path(root, "Scripts", "experiments", paste0(exp, ".env"))
  l <- if (file.exists(f)) grep(paste0("^export ", key, "="), readLines(f), value = TRUE) else character(0)
  if (length(l) == 0) return(default)
  gsub('"', "", sub(paste0("^export ", key, "="), "", l[1]))
}
w_q  <- as.numeric(env_value("E2_QET_dist", "OF_W_Q", "0.8"))
w_et <- as.numeric(env_value("E2_QET_dist", "OF_W_ET", "0.2"))
# OF of each phase-2 objective (columns OF_E1..OF_E4), with metrics_lib.R
OF_COLS <- c(OF_E1 = "E1_Q", OF_E2 = "E2_QET", OF_E3 = "E3_KGE", OF_E4 = "E4_GQET")
of_all <- function(m) vapply(OF_COLS, function(o) compute_objective(o, m, w_q, w_et)$OF, 0)
OF_LABEL <- c(E1_Q = "KGE_G(Q)", E2_QET = "f(KGE(Q),Esp(ET))", E3_KGE = "KGE(Q)",
              E4_GQET = "f(KGE_G(Q),Esp(ET))", Q = "KGE09(Q)", Q_ET = "f(KGE09(Q),Esp(ET))")

meta_file <- file.path(root, "Scripts", "config", "basin_metadata_120.csv")
meta <- if (file.exists(meta_file)) read.csv(meta_file, stringsAsFactors = FALSE) else
  data.frame(BNA = character(0), name = character(0), lat = numeric(0), lon = numeric(0))
meta$BNA <- as.character(meta$BNA)

read_kv <- function(f) {
  if (!file.exists(f)) return(list())
  l <- strsplit(readLines(f), "=", fixed = TRUE)
  setNames(lapply(l, `[`, 2), vapply(l, `[`, "", 1))
}
read_gz_or_csv <- function(f) {
  if (file.exists(f)) return(read.csv(f, stringsAsFactors = FALSE))
  if (file.exists(paste0(f, ".gz"))) return(read.csv(paste0(f, ".gz"), stringsAsFactors = FALSE))
  NULL
}
num <- function(x) suppressWarnings(as.numeric(x))
TOL <- 1e-6
close_to <- function(a, b, tol = TOL) is.finite(a) && is.finite(b) && abs(a - b) <= tol * max(1, abs(b))

long <- list(); summ <- list(); qs <- list(); ets <- list(); pix <- list()
want_pixels <- Sys.getenv("ET_PIXELS", unset = "0") == "1"

for (e in exps) {
  exp_dir <- file.path(root, "08_Calibration", opt, e)
  basins <- sort(basename(dirname(dirname(Sys.glob(file.path(exp_dir, "*", "final", "metrics_wide.csv"))))))
  cat(sprintf("%s: %d basins with a final run\n", e, length(basins)))

  for (b in basins) {
    fd <- file.path(exp_dir, b, "final")
    w <- read.csv(file.path(fd, "metrics_wide.csv"), stringsAsFactors = FALSE)
    obj <- w$calib_objective[1]
    w[names(OF_COLS)] <- t(vapply(seq_len(nrow(w)), function(i) of_all(w[i, ]), numeric(length(OF_COLS))))
    mb <- meta[meta$BNA == b, ]
    id <- data.frame(BNA = b, name = if (nrow(mb)) mb$name[1] else NA, lat = if (nrow(mb)) mb$lat[1] else NA,
                     lon = if (nrow(mb)) mb$lon[1] else NA, experiment = e, objective = obj,
                     OF_label = unname(OF_LABEL[obj]), stringsAsFactors = FALSE)
    long[[length(long) + 1]] <- cbind(id, w[, setdiff(names(w), c("basin_id", "experiment", "calib_objective"))])

    # Checks: reproducibility of the fitness and calib metrics = best evaluation of the GA
    rp <- read_kv(file.path(fd, "reproducibility.txt"))
    # (final runs of the Spanish scripts, before 2026-12-07, wrote the key fitness_calibracion)
    fit_cal <- num(if (!is.null(rp$fitness_calibration)) rp$fitness_calibration else rp$fitness_calibracion)
    fit_fin <- num(rp$fitness_final)
    reproduce <- close_to(fit_fin, fit_cal)
    be <- read_gz_or_csv(file.path(exp_dir, b, "results", "best_eval.csv"))
    wc <- w[w$period == "calib", ]
    calib_match <- NA
    if (!is.null(be) && nrow(wc) == 1) {
      cols <- c("OF", "KGE_Q", "KGEinv_Q", "ESP_ET")
      cols <- cols[vapply(cols, function(cn) cn %in% names(be) && is.finite(num(be[[cn]][1])), TRUE)]
      calib_match <- all(vapply(cols, function(cn) close_to(num(wc[[cn]]), num(be[[cn]][1])), TRUE))
    }
    eh <- read_gz_or_csv(file.path(exp_dir, b, "results", "eval_history.csv"))

    s <- cbind(id, data.frame(OF_direction = w$OF_direction[1],
                              best_generation = if (!is.null(be)) be$generation[1] else NA,
                              best_eval_id = if (!is.null(be)) be$eval_id[1] else NA,
                              n_evals = if (!is.null(eh)) nrow(eh) else NA,
                              stringsAsFactors = FALSE))
    for (p in list(c("calib", ""), c("eval", ".e"), c("eval1", ".e1"), c("eval2", ".e2"))) {
      r <- w[w$period == p[1], ]
      v <- if (nrow(r) == 1) c(r$OF, r$KGE_Q, r$KGEinv_Q, r$ESP_ET) else rep(NA_real_, 4)
      s[paste0(c("OF.value", "KGE.Q.value", "KGE.invQ.value", "ESP.ET.value"), p[2])] <- as.list(v)
    }
    s$fitness_calibration <- fit_cal; s$fitness_final <- fit_fin; s$fitness_diff <- fit_fin - fit_cal
    s$reproduce <- reproduce; s$calib_match <- calib_match
    summ[[length(summ) + 1]] <- s

    q <- read_gz_or_csv(file.path(fd, "Q_daily_full.csv"))
    if (!is.null(q)) qs[[length(qs) + 1]] <- cbind(BNA = b, experiment = e, q)
    et <- read_gz_or_csv(file.path(fd, "ET_8day_basin_full.csv"))
    if (!is.null(et)) ets[[length(ets) + 1]] <- cbind(BNA = b, experiment = e, et)
    if (want_pixels) {
      px <- read_gz_or_csv(file.path(fd, "ET_8day_pixels_full.csv"))
      if (!is.null(px)) pix[[length(pix) + 1]] <- cbind(BNA = b, experiment = e, px)
    }
  }
}

if (length(summ) == 0) stop("No final runs in ", file.path(root, "08_Calibration", opt), " for ", paste(exps, collapse = ", "))

bind <- function(l) {
  cols <- unique(unlist(lapply(l, names)))
  do.call(rbind, lapply(l, function(x) { x[setdiff(cols, names(x))] <- NA; x[cols] }))
}
write_gz <- function(x, f) { con <- gzfile(f, "w"); on.exit(close(con)); write.csv(x, con, row.names = FALSE) }

summary_df <- bind(summ)
long_df <- bind(long)
write.csv(summary_df, file.path(out_dir, "final_summary.csv"), row.names = FALSE)
write.csv(long_df, file.path(out_dir, "final_metrics_long.csv"), row.names = FALSE)
if (length(qs))  write_gz(bind(qs),  file.path(out_dir, "final_Q_daily_all.csv.gz"))
if (length(ets)) write_gz(bind(ets), file.path(out_dir, "final_ET_8day_basin_all.csv.gz"))
if (length(pix)) write_gz(bind(pix), file.path(out_dir, "final_ET_8day_pixels_all.csv.gz"))

cat("\nSummary (calib | eval = eval1 U eval2):\n")
show <- summary_df[, c("BNA", "experiment", "OF.value", "KGE.Q.value", "KGE.invQ.value", "ESP.ET.value",
                       "OF.value.e", "KGE.Q.value.e", "KGE.invQ.value.e", "ESP.ET.value.e", "reproduce", "calib_match")]
show[] <- lapply(show, function(x) if (is.numeric(x)) round(x, 3) else x)
print(show, row.names = FALSE)

bad <- summary_df[!(summary_df$reproduce %in% TRUE) | (summary_df$calib_match %in% FALSE), c("BNA", "experiment", "fitness_calibration", "fitness_final", "fitness_diff", "reproduce", "calib_match")]
cat(sprintf("\n%d rows (basin x experiment) in %s\n", nrow(summary_df), out_dir))
cat("Files:", paste(list.files(out_dir), collapse = ", "), "\n")
if (nrow(bad)) {
  cat("\nFAIL: these basins do not reproduce the calibration:\n"); print(bad, row.names = FALSE)
  quit(status = 1)
}
cat(sprintf("OK: all reproduce the fitness of the calibration and its calib metrics (max |difference| = %.2g).\n",
            max(abs(summary_df$fitness_diff), na.rm = TRUE)))
