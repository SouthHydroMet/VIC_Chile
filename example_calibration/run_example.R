#!/usr/bin/env Rscript
# ============================================================
# run_example.R -- runs the calibration pipeline end to end on one small basin and compares the result with
# example_calibration/expected/GA/ (2026-12-14). See example_calibration/README.md.
#
# Steps:
#   1. Builds example_calibration/output/ as a miniature repository root: a copy of Scripts/ and
#      08_Calibration/config/, the data of example_calibration/data/ (forcings decompressed and checked against
#      forcings_md5.txt), and links to the model builds of the repository (bin_mac/, VIC_4.1.2.g.mod/, mR/), so
#      that Scripts/config/machine.env finds VIC and mizuRoute under ROOT_DIR as in the full project.
#      The experiment files of the copy get PERIODS_FILE=periods_example.csv, and VIC_FORCINGS_FIRST/LAST declare the
#      short forcings (Scripts/vic_forcings.R).
#   2. Runs the genetic algorithm exactly as a job on the cluster (Scripts/hpc/ga/run_ga_job.sh: inputs to a local
#      folder, Globals files, mizuRoute configuration, GA with checkpoints), with N_POP individuals and N_GEN
#      generations, on CORES cores.
#   3. Runs the final simulation of the best parameter set with every output (Scripts/final/run_final_best.sh) and its
#      metrics in each period.
#   4. Compares with expected/GA/<EXPERIMENT>/ (made on Linux x86-64): the parameter sets evaluated by the GA and the
#      best parameters must be the same (10 significant digits; relative 1e-10); the objective of every evaluation,
#      the final metrics and the daily streamflow within TOL. TOL is 1e-4 because the math library of each platform
#      (exp, log, pow) differs in the last bit of some results, and the iterative energy balance of VIC carries that
#      to ~1e-5 (on a Mac, up to 6e-5); on Linux x86-64 the differences are ~0. Ends with RESULT: PASS or RESULT: FAIL;
#      detail in output/verification.md. (2026-12-15: TOL 1e-6 -> 1e-4, expected results from Linux x86-64.)
#
# Usage (from the repository root; VIC and mizuRoute built and Scripts/config/machine.env in place):
#   Rscript example_calibration/run_example.R
# Environment variables: EXPERIMENT (default E1_Q_dist; any of Scripts/experiments/), N_POP (10), N_GEN (4),
#   CORES (default 4), TOL (1e-4), UPDATE_EXPECTED=1 (rewrite expected/GA/<EXPERIMENT>/ with this run; the platform
#   is recorded in its settings.txt).
# Packages: those of the pipeline (README of the repository).
# ============================================================

HERE <- local({
  a <- grep("^--file=", commandArgs(FALSE), value = TRUE)
  if (length(a)) dirname(normalizePath(sub("^--file=", "", a[1]))) else file.path(getwd(), "example_calibration")
})
REPO <- dirname(HERE)
BASIN <- "12586001"
FORC_FIRST <- "2001-01-01 01:00"; FORC_LAST <- "2006-12-31 22:00"   # those of Scripts/make_calibration_example.R
EXPERIMENT <- Sys.getenv("EXPERIMENT", "E1_Q_dist")
N_POP <- as.integer(Sys.getenv("N_POP", "10")); N_GEN <- as.integer(Sys.getenv("N_GEN", "4"))
CORES <- as.integer(Sys.getenv("CORES", "4")); TOL <- as.numeric(Sys.getenv("TOL", "1e-4"))
TOL_PAR <- 1e-10   # best parameters: the same doubles (the CSV round trip leaves ~1e-15)
UPDATE <- Sys.getenv("UPDATE_EXPECTED") == "1"
DATA <- file.path(HERE, "data"); OUT <- file.path(HERE, "output"); EXP_DIR <- file.path(HERE, "expected", "GA", EXPERIMENT)
t0 <- Sys.time()

if (!file.exists(file.path(REPO, "Scripts", "experiments", paste0(EXPERIMENT, ".env")))) stop("No experiment ", EXPERIMENT)
if (!file.exists(file.path(REPO, "Scripts", "config", "machine.env")))
  stop("Copy the settings of this machine first: cp Scripts/config/machine.env.<mac|workstation|arc> Scripts/config/machine.env")

# ---- 1. Miniature root --------------------------------------------------------------------------------------------
cat("== 1. Building example_calibration/output/\n")
unlink(OUT, recursive = TRUE); dir.create(file.path(OUT, "logs"), recursive = TRUE)
invisible(file.copy(file.path(REPO, "Scripts"), OUT, recursive = TRUE))
dir.create(file.path(OUT, "08_Calibration"))
invisible(file.copy(file.path(REPO, "08_Calibration", "config"), file.path(OUT, "08_Calibration"), recursive = TRUE))
for (d in c("bin_mac", "VIC_4.1.2.g.mod", "mR"))
  if (file.exists(file.path(REPO, d))) file.symlink(normalizePath(file.path(REPO, d)), file.path(OUT, d))
for (d in c("02_SoilFiles", "03_VegParams", "07_mizuRoute", "08_Calibration/common")) {
  dir.create(file.path(OUT, dirname(d)), showWarnings = FALSE, recursive = TRUE)
  invisible(file.copy(file.path(DATA, d), file.path(OUT, dirname(d)), recursive = TRUE))
}
invisible(file.copy(file.path(DATA, c("Snowbands_CL_5bands_v2.txt", "periods_example.csv")), OUT))
fdir <- file.path(OUT, "01_Forcings_VIC", BASIN); dir.create(fdir, recursive = TRUE)
for (f in list.files(file.path(DATA, "01_Forcings_VIC", BASIN), "\\.xz$", full.names = TRUE)) {
  con <- xzfile(f); writeLines(readLines(con), file.path(fdir, sub("\\.xz$", "", basename(f)))); close(con)
}
m <- read.table(file.path(DATA, "forcings_md5.txt"), col.names = c("md5", "file"), stringsAsFactors = FALSE)
got <- unname(tools::md5sum(file.path(OUT, "01_Forcings_VIC", m$file)))
if (!identical(got, m$md5)) stop("The decompressed forcings do not match forcings_md5.txt")
cat(sprintf("   %d forcing files decompressed and checked (md5)\n", nrow(m)))
for (e in list.files(file.path(OUT, "Scripts", "experiments"), "\\.env$", full.names = TRUE))
  cat('\n# Calibration example (example_calibration/run_example.R): short periods of the example basin\nexport PERIODS_FILE="${ROOT_DIR}/periods_example.csv"\n',
      file = e, append = TRUE)
Sys.setenv(ROOT_DIR = OUT, VIC_FORCINGS = "vic_chile", VIC_FORCINGS_FIRST = FORC_FIRST, VIC_FORCINGS_LAST = FORC_LAST)
Sys.unsetenv(c("SLURM_JOB_ID", "SLURM_JOB_NAME", "GA_DEADLINE", "PERIODS_FILE", "VIC_FORCE_TYPES"))

exe <- system2("bash", c("-c", shQuote('source "$ROOT_DIR/Scripts/config/machine.env" > /dev/null 2>&1; echo "$VIC_EXE"; echo "$ROUTE_EXE"')), stdout = TRUE)
for (x in exe) if (!nzchar(x) || !file.exists(x)) stop("Executable not found: '", x, "'. Build VIC and mizuRoute (README) and check Scripts/config/machine.env")
cat("   VIC:", exe[1], "\n   mizuRoute:", exe[2], "\n")

run <- function(step, args, env = character(0)) {
  log <- file.path(OUT, "logs", paste0(step, ".log")); t <- Sys.time()
  if (length(env)) do.call(Sys.setenv, as.list(env))
  st <- system2("bash", args, stdout = log, stderr = log)
  cat(sprintf("   %s: exit %d, %.1f min (log: output/logs/%s.log)\n", step, st, as.numeric(difftime(Sys.time(), t, units = "mins")), step))
  if (st != 0) { cat(tail(readLines(log), 20), sep = "\n"); stop(step, " failed") }
}

# ---- 2. Genetic algorithm ------------------------------------------------------------------------------------------
cat(sprintf("== 2. GA: %s, basin %s, %d individuals, %d generations, %d cores\n", EXPERIMENT, BASIN, N_POP, N_GEN, CORES))
run("ga", file.path(OUT, "Scripts", "hpc", "ga", "run_ga_job.sh"),
    c(BASIN = BASIN, EXPERIMENT = EXPERIMENT, N_POP = N_POP, N_GEN = N_GEN, SLURM_CPUS_PER_TASK = CORES))

# ---- 3. Final run --------------------------------------------------------------------------------------------------
cat("== 3. Final run of the best parameters (every output)\n")
run("final", c(file.path(OUT, "Scripts", "final", "run_final_best.sh"), EXPERIMENT, BASIN, CORES))

# ---- 4. Comparison -------------------------------------------------------------------------------------------------
exp_folder <- sub('.*EXP_FOLDER="([^"]+)".*', "\\1", grep("EXP_FOLDER=", readLines(file.path(OUT, "Scripts", "experiments", paste0(EXPERIMENT, ".env"))), value = TRUE)[1])
B <- file.path(OUT, "08_Calibration", "GA", exp_folder, BASIN)
pars <- read.csv(file.path(B, "results", "best_params.csv"))$parameter
keep_eval <- function(f) { x <- read.csv(f); x[, intersect(c("generation", "status", "objective", "OF", "KGE_Q", "KGEinv_Q", "ESP_ET", pars), names(x))] }
cur <- list(eval = keep_eval(file.path(B, "results", "eval_history.csv")),
            best = read.csv(file.path(B, "results", "best_params.csv")),
            final = read.csv(file.path(B, "final", "metrics_wide.csv")),
            repro = readLines(file.path(B, "final", "reproducibility.txt")))
ev <- cur$eval
cat(sprintf("== 4. %d evaluations (%d failed); best fitness %.6f; mean time per trial %.1f s\n", nrow(ev),
            sum(ev$status != "finished"), max(ev$objective, na.rm = TRUE),
            mean(read.csv(file.path(B, "results", "eval_history.csv"))$elapsed_seconds)))
if (UPDATE) {
  unlink(EXP_DIR, recursive = TRUE); dir.create(EXP_DIR, recursive = TRUE)
  write.csv(ev, file.path(EXP_DIR, "evaluations.csv"), row.names = FALSE)
  file.copy(file.path(B, "results", "best_params.csv"), EXP_DIR)
  file.copy(file.path(B, "final", c("metrics_wide.csv", "reproducibility.txt", "Q_daily_full.csv")), EXP_DIR)
  writeLines(c(sprintf("N_POP=%d", N_POP), sprintf("N_GEN=%d", N_GEN), sprintf("platform=%s", R.version$platform),
               sprintf("R=%s", R.version.string), sprintf("date=%s", format(Sys.time(), "%F %T"))),
             file.path(EXP_DIR, "settings.txt"))
  cat("   expected/GA/", EXPERIMENT, " rewritten with this run\n", sep = "")
}
if (!dir.exists(EXP_DIR)) stop("No expected results for ", EXPERIMENT, " (run with UPDATE_EXPECTED=1 to create them)")
st <- readLines(file.path(EXP_DIR, "settings.txt"))
if (!all(c(sprintf("N_POP=%d", N_POP), sprintf("N_GEN=%d", N_GEN)) %in% st))
  stop("expected/GA/", EXPERIMENT, " was made with ", paste(st[1:2], collapse = " "), ": run with those N_POP and N_GEN to compare")

R <- data.frame(check = character(0), result = character(0), detail = character(0))
add <- function(check, ok, detail) R[nrow(R) + 1, ] <<- c(check, if (ok) "PASS" else "FAIL", detail)
# Every expected parameter set must have been evaluated, with the same objective (the order of evaluation can change
# with the number of cores; the parameter sets of a GA with the same seed cannot)
ex <- read.csv(file.path(EXP_DIR, "evaluations.csv"))
key <- function(x) apply(signif(as.matrix(x[, pars]), 10), 1, paste, collapse = "|")
i <- match(key(ex), key(ev))
d_obj <- abs(ev$objective[i] - ex$objective)
add("every expected parameter set evaluated", !anyNA(i), sprintf("%d of %d found (%d evaluations in this run)", sum(!is.na(i)), nrow(ex), nrow(ev)))
add("objective of each evaluation", !anyNA(i) && all(d_obj <= TOL, na.rm = TRUE), sprintf("max |difference| %.3g (TOL %g)", max(d_obj, na.rm = TRUE), TOL))
eb <- read.csv(file.path(EXP_DIR, "best_params.csv")); j <- match(eb$parameter, cur$best$parameter)
d_par <- abs(cur$best$value[j] - eb$value) / pmax(abs(eb$value), 1e-12)
add("best parameters", !anyNA(j) && all(d_par <= TOL_PAR), sprintf("max relative difference %.3g (%g)", max(d_par), TOL_PAR))
ef <- read.csv(file.path(EXP_DIR, "metrics_wide.csv")); k <- match(ef$period, cur$final$period)
num <- intersect(c("OF", "fitness", "KGE_Q", "KGEinv_Q", "NSE_Q", "PBIAS_Q", "ESP_ET"), names(ef))
d_fin <- abs(as.matrix(cur$final[k, num]) - as.matrix(ef[, num]))
add("final metrics by period", !anyNA(k) && all(d_fin <= TOL, na.rm = TRUE),
    sprintf("%s in %s; max |difference| %.3g", paste(num, collapse = ", "), paste(ef$period, collapse = ", "), max(d_fin, na.rm = TRUE)))
fr <- as.numeric(sub(".*=", "", cur$repro))
add("final run reproduces the calibration", length(fr) == 2 && abs(fr[1] - fr[2]) <= 1e-9, paste(cur$repro, collapse = "; "))
qe <- read.csv(file.path(EXP_DIR, "Q_daily_full.csv")); qc <- read.csv(file.path(B, "final", "Q_daily_full.csv"))
qcol <- intersect(c("Q_sim", "sim", "Qsim"), names(qe))[1]
if (!is.na(qcol)) add("daily simulated streamflow", nrow(qe) == nrow(qc) && max(abs(qc[[qcol]] - qe[[qcol]]), na.rm = TRUE) <= TOL,
                      sprintf("%d days; max |difference| %.3g m3/s", nrow(qc), max(abs(qc[[qcol]] - qe[[qcol]]), na.rm = TRUE)))

res <- if (all(R$result == "PASS")) "PASS" else "FAIL"
md <- c("# Calibration example: verification", "",
        sprintf("- %s, basin %s, %d individuals, %d generations, %d cores; %s; %.1f min", EXPERIMENT, BASIN, N_POP, N_GEN,
                CORES, format(Sys.time(), "%F %T"), as.numeric(difftime(Sys.time(), t0, units = "mins"))),
        sprintf("- VIC: %s; mizuRoute: %s", exe[1], exe[2]), "",
        "| Check | Result | Detail |", "|---|---|---|", sprintf("| %s | %s | %s |", R$check, R$result, R$detail), "",
        paste("RESULT:", res))
writeLines(md, file.path(OUT, "verification.md"))
cat(sprintf("   %-40s %s  %s\n", R$check, R$result, R$detail), sep = "")
cat(sprintf("Total %.1f min. Detail in example_calibration/output/verification.md\nRESULT: %s\n",
            as.numeric(difftime(Sys.time(), t0, units = "mins")), res))
if (res != "PASS") quit(status = 1)
