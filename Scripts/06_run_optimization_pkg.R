#!/usr/bin/env Rscript

# ============================================================
# 06_run_optimization_pkg.R
#
# Calibration of one basin with GA (package GA) or DE (package DEoptim). Each
# evaluation is a full trial of run_one_trial.sh (VIC -> mizuRoute ->
# 05_Metrics.R); the value being optimized is metrics/objective.txt
# ("fitness": higher = better, see metrics_lib.R).
#
# Usage:
#   Rscript Scripts/06_run_optimization_pkg.R \
#     <opt_algorithm> <exp_folder> <hydro_model> <basin_id> \
#     <n_iter> <n_cores> <n_pop> <seed>
#
#   n_iter = generations. n_cores = individuals evaluated in parallel (each
#   one runs its HRUs in series).
#
# GA (phase 2, 2026-10-12): ONE single call to GA::ga() with n_iter
# generations. When each generation ends, the monitor saves a
# checkpoint (population + fitness + RNG state) and syncs the
# evaluation record to results/. With RESUME=1, it resumes from the
# last saved generation: the saved population goes in as
# `suggestions` and its fitness is returned from the checkpoint (VIC is not
# run again), so resuming spends no evaluations.
#
# GA with the default configuration of the package (2026-12-05, decision of the
# user, to compare with other studies): linear scaling selection
# (gareal_lsSelection), local arithmetic crossover (laCrossover) 0.8,
# uniform mutation (raMutation) 0.1, elitism 5 % and stop on stagnation
# run = maxiter (never stops). Only popSize and maxiter come from the arguments
# (100 x 100 in phase 2). Before (2026-10-12 to 2026-12-04) tournament
# k = 3 was used; that script is in _backup/ga_tournament_pre_default_20261205.tar.gz.
#
# DE: keeps the scheme of chunks of CHECKPOINT_EVERY generations
# (DEoptim has no per-generation hook), with the evaluation cache
# that avoids re-running the seed population of each chunk.
#
# Evaluation record (results/eval_history.csv): one row per
# real evaluation, with generation, time, status, fitness, OF and all its
# components (metrics.csv of the trial), the calibrated parameters and the
# effective values VIC received (params/derived_params.csv). Failed
# evaluations get fitness -Inf and NA metrics.
# Summary per generation (GA): results/generations.csv.
#
# Configuration (2026-12-06): results/config.txt saves objective, weights,
# forcings, periods, bounds, population and seed; on resume it has to
# match, otherwise it stops (see calibration_config() below).
#
# Clean stop (GA, 2026-12-06; links of 5 h on ARC, decision of the
# user): with GA_DEADLINE (end time of the job, seconds since 1970; set by
# run_ga_job.sh), when each generation closes it estimates whether the next one fits:
# the longest one of this job x GA_STOP_FACTOR (1.1) + GA_STOP_MARGIN_S (300 s).
# If it does not fit, it exits with code 99 after saving the checkpoint, without
# writing the files of the best: the next link resumes from there, the same
# as after a cut at the boundary of a generation (test_ga_resume.sh,
# scenario deadline). Without this, the SLURM TIMEOUT cuts in the middle of a
# generation and what was evaluated in it is lost (on average, half a generation).
#
# Environment variables: RESUME (0/1), CHECKPOINT_EVERY (DE only),
# SCRATCH_ROOT, PARAM_BOUNDS_FILE, CALIB_OBJECTIVE, KEEP_EVAL_WORK,
# LOG_LEVEL, PKG_PARALLEL, GA_DEADLINE, GA_STOP_FACTOR, GA_STOP_MARGIN_S.
# ============================================================

suppressPackageStartupMessages({
  library(readr)
  library(dplyr)
  library(tibble)
  library(parallel)
  library(foreach)
  library(doParallel)
})

args <- commandArgs(trailingOnly = TRUE)

if (length(args) != 8) {
  cat(
    "Usage: Rscript 06_run_optimization_pkg.R ",
    "<opt_algorithm> <exp_folder> <hydro_model> ",
    "<basin_id> <n_iter> <n_cores> <n_pop> <seed>\n",
    sep = ""
  )
  quit(status = 1)
}

opt_algorithm <- toupper(args[1])
exp_folder    <- args[2]
hydro_model   <- toupper(args[3])
basin_id      <- args[4]
n_iter        <- as.integer(args[5])
n_cores       <- as.integer(args[6])
n_pop         <- as.integer(args[7])
seed          <- as.integer(args[8])

if (!(opt_algorithm %in% c("DE", "GA"))) stop("opt_algorithm must be DE or GA.")
if (hydro_model != "VIC") stop("hydro_model must be VIC (FUSE/SUMMA are not implemented yet).")
if (is.na(n_iter) || n_iter < 1) stop("n_iter must be positive.")
if (is.na(n_cores) || n_cores < 1) stop("n_cores must be positive.")
if (is.na(n_pop) || n_pop < 2) stop("n_pop must be >= 2 for DE/GA.")
if (opt_algorithm == "DE" && n_pop < 4) stop("DE requires n_pop >= 4.")
if (is.na(seed)) stop("invalid seed.")

set.seed(seed)

checkpoint_every <- as.integer(Sys.getenv("CHECKPOINT_EVERY", unset = as.character(n_iter)))
resume_run <- Sys.getenv("RESUME", unset = "0") == "1"

if (is.na(checkpoint_every) || checkpoint_every < 1) checkpoint_every <- n_iter

Sys.setenv(
  OMP_NUM_THREADS = "1",
  OPENBLAS_NUM_THREADS = "1",
  MKL_NUM_THREADS = "1",
  VECLIB_MAXIMUM_THREADS = "1",
  NUMEXPR_NUM_THREADS = "1"
)

script_dir <- dirname(normalizePath(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE)[1])))
root_dir <- Sys.getenv("ROOT_DIR", unset = dirname(script_dir))

source(file.path(root_dir, "Scripts", "calibration_common.R"))

basin_dir <- get_basin_dir(root_dir, opt_algorithm, exp_folder, hydro_model, basin_id)
bounds_file <- get_bounds_file(root_dir, hydro_model, exp_folder)
wrapper <- file.path(root_dir, "Scripts", "run_one_trial.sh")

if (!file.exists(wrapper)) stop("Wrapper does not exist: ", wrapper)

bounds <- read_param_bounds(bounds_file)

param_names <- bounds$parameter

# GA/DE search in the search space (log10 for the parameters with
# transform = log10 in the bounds file, see calibration_common.R);
# evaluate_vector() goes back to physical units before writing params.csv.
sb <- search_bounds(bounds)
lower <- setNames(sb$lower, param_names)
upper <- setNames(sb$upper, param_names)

results_dir    <- file.path(basin_dir, "results")
log_dir        <- file.path(basin_dir, "log")
tmp_dir        <- file.path(basin_dir, "tmp")
best_dir       <- file.path(basin_dir, "best")
checkpoint_dir <- file.path(results_dir, "checkpoints")

for (d in c(results_dir, log_dir, tmp_dir, best_dir, checkpoint_dir)) {
  dir.create(d, recursive = TRUE, showWarnings = FALSE)
}

checkpoint_latest <- file.path(checkpoint_dir, "checkpoint_latest.rds")
generations_file  <- file.path(results_dir, "generations.csv")

scratch_root <- Sys.getenv("SCRATCH_ROOT", unset = "")
if (!nzchar(scratch_root)) scratch_root <- file.path(tmp_dir, "scratch")
dir.create(scratch_root, recursive = TRUE, showWarnings = FALSE)

eval_root <- file.path(scratch_root, "evals", opt_algorithm, exp_folder, basin_id)

dir.create(file.path(eval_root, "params"), recursive = TRUE, showWarnings = FALSE)
dir.create(file.path(eval_root, "registry"), recursive = TRUE, showWarnings = FALSE)
if (Sys.getenv("LOG_LEVEL", unset = "production") == "debug") {
  dir.create(file.path(eval_root, "logs"), recursive = TRUE, showWarnings = FALSE)
}

counter_file       <- file.path(eval_root, "registry", "eval_counter.txt")
history_file       <- file.path(eval_root, "registry", "eval_history.csv")
final_history_file <- file.path(results_dir, "eval_history.csv")

# ------------------------------------------------------------
# Evaluation record: fixed columns (failed evaluations and those
# of objectives without ET get NA), so that rows of any
# trial can be appended to the same CSV.
# ------------------------------------------------------------

# METRIC_COLS, DERIVED_COLS, read_one_row() and eval_history_row(): see
# calibration_common.R (shared with the DDS record).

# Each job starts with a new SCRATCH_ROOT (/tmp of the node), so the
# record of this job starts empty: the previous history is taken from
# results/ (earlier jobs of the same basin) so as not to overwrite it when
# syncing, and the eval_id counter continues from its maximum.
prior_history <- NULL
prior_max_eval_id <- 0L

if (file.exists(final_history_file)) {
  prior_history <- read.csv(final_history_file, stringsAsFactors = FALSE, check.names = FALSE)
  if (nrow(prior_history) > 0 && "eval_id" %in% names(prior_history)) {
    prior_max_eval_id <- max(prior_history$eval_id, na.rm = TRUE)
  }
}

if (!file.exists(counter_file)) writeLines(as.character(prior_max_eval_id), counter_file)

# ------------------------------------------------------------
# Configuration of the calibration: results/config.txt (2026-12-06)
#
# What changes the fitness of an individual and comes from environment variables or
# configuration files: objective and weights, forcing set, LAI,
# initial moisture, routing, periods of the basin, bounds (md5), population and
# seed. A new calibration writes it; if the folder already has a
# checkpoint or an evaluation record, it has to match line by line and,
# otherwise, it stops before running anything. Reason: on resume it only checked
# that the checkpoint was of the same algorithm, so a folder of an earlier
# calibration (on ARC there remained those of E1 and E3 cancelled on 2026-10-28,
# with other forcings and other routing) would have been resumed without warning, mixing
# fitness of two configurations. A folder with state and without config.txt is from
# before this change: it is not resumed either.
# n_iter and n_cores are not included: they can be changed on resume without changing the
# trajectory (test_ga_resume.sh). Neither are the binaries nor the inputs of the basin.
# ------------------------------------------------------------

source(file.path(root_dir, "Scripts", "metrics_lib.R"))
source(file.path(root_dir, "Scripts", "vic_forcings.R"))

config_file <- file.path(results_dir, "config.txt")

calibration_config <- function() {
  obj  <- Sys.getenv("CALIB_OBJECTIVE", unset = "Q")
  spec <- get_objective_spec(obj)
  fset <- vic_forcing_set()
  pf   <- Sys.getenv("PERIODS_FILE", unset = file.path(root_dir, "Basin_dates_to_run_v1.xlsx"))
  per  <- function(p) { x <- get_basin_period(pf, basin_id, p); paste(x$start_date, x$end_date) }
  x <- c(
    opt_algorithm         = opt_algorithm,
    exp_folder            = exp_folder,
    basin_id              = basin_id,
    calib_objective       = obj,
    of_w_q_et             = if (spec$needs_et) paste(Sys.getenv("OF_W_Q", "0.8"), Sys.getenv("OF_W_ET", "0.2")) else "-",
    min_n_et_windows      = if (spec$needs_et) Sys.getenv("MIN_N_ET_WINDOWS", "3") else "-",
    vic_forcings          = paste0(fset$name, " (", paste(fset$force_types, collapse = " "), ")"),
    vic_lai_src           = Sys.getenv("VIC_LAI_SRC", unset = "LAI_FROM_VEGPARAM"),
    init_moist_from_depth = Sys.getenv("INIT_MOIST_FROM_DEPTH", unset = "0"),
    route_method          = Sys.getenv("ROUTE_METHOD", unset = "DWroutedRunoff"),
    pc1_coord_digits      = Sys.getenv("PC1_COORD_DIGITS", unset = "5"),
    period_sim            = per(Sys.getenv("PERIOD_NAME", unset = "mod")),
    period_calib          = per("calib"),
    param_bounds          = paste(basename(bounds_file), unname(tools::md5sum(bounds_file))),
    n_pop                 = n_pop,
    seed                  = seed
  )
  paste0(names(x), "=", x)
}

config_lines <- calibration_config()

if (file.exists(checkpoint_latest) || file.exists(final_history_file)) {
  if (!file.exists(config_file)) {
    stop("The folder ", basin_dir, " has an earlier calibration (checkpoint or eval_history.csv) without ",
         "results/config.txt: it is from before 2026-12-06, with another configuration. Not resumed: archive and delete it.")
  }
  saved <- readLines(config_file)
  if (!identical(saved, config_lines)) {
    stop("The current configuration is not the one of the calibration saved in ", basin_dir, ":\n",
         paste(c(paste("  saved:  ", setdiff(saved, config_lines)), paste("  current:", setdiff(config_lines, saved))),
               collapse = "\n"),
         "\nNot resumed: use the same configuration, or archive and delete the folder.")
  }
  message("Configuration equal to the one saved in results/config.txt")
} else {
  writeLines(config_lines, config_file)
}

Sys.setenv(
  ROOT_DIR = root_dir,
  OPT_ALGORITHM = opt_algorithm,
  EXP_FOLDER = exp_folder,
  HYDRO_MODEL = hydro_model,
  BASIN_DIR = basin_dir,
  FINAL_BASIN_DIR = basin_dir,
  SCRATCH_ROOT = scratch_root,
  PARAM_BOUNDS_FILE = bounds_file,
  LOG_LEVEL = Sys.getenv("LOG_LEVEL", unset = "production"),
  SYNC_RUN = "0",
  KEEP_FULL_OUTPUTS = "0",
  SAVE_Q_DAILY = Sys.getenv("SAVE_Q_DAILY", unset = "0")
)

# Phase 2 Globals: the ARC jobs (run_ga_job.sh, run_dds_job.sh)
# generate them with prepare_basin_job.sh and export GLOBALS_DIR. If this script is
# run by hand (GA or DE) without GLOBALS_DIR, they are generated here with make_vic_globals.R
# (OUTVARS of the .env of the experiment): otherwise, 00_prepare_vic_inputs.R would fall back on
# the static Globals of phase 1 (04_Globals), with other paths, another period
# and, in VIC 4.1.2.g, the LAI of VegLib (2026-10-20).
if (!nzchar(Sys.getenv("GLOBALS_DIR"))) {
  globals_auto <- file.path(basin_dir, "globals")
  st <- system2("Rscript", c(file.path(root_dir, "Scripts", "make_vic_globals.R"), basin_id, globals_auto))
  if (st != 0) stop("make_vic_globals.R failed for ", basin_id)
  Sys.setenv(GLOBALS_DIR = globals_auto)
}

with_lock <- function(lock_name, expr) {
  lock_dir <- file.path(eval_root, "registry", lock_name)
  repeat {
    if (dir.create(lock_dir, showWarnings = FALSE)) break
    # A wait of 0.02-0.10 s that differs between processes, without random numbers: the generator belongs to the
    # optimizer (seed 981983103) and nothing else uses it.
    Sys.sleep(0.02 + (Sys.getpid() %% 9) / 100)
  }
  on.exit(unlink(lock_dir, recursive = TRUE, force = TRUE), add = TRUE)
  force(expr)
}

next_eval_id <- function() {
  with_lock("counter.lock", {
    x <- as.integer(readLines(counter_file, warn = FALSE)[1]) + 1L
    writeLines(as.character(x), counter_file)
    x
  })
}

append_history <- function(row) {
  with_lock("history.lock", {
    write.table(row, history_file, sep = ",", row.names = FALSE,
                col.names = !file.exists(history_file), append = file.exists(history_file))
  })
}

write_params <- function(vals, file) {
  write_params_csv(repair_parameter_vector(vals, bounds), file)
}

# Copies the record from the scratch to results/ (previous history + this job).
# It is written to a .tmp and renamed, so that a job cut in the middle of the
# writing never leaves a truncated eval_history.csv.
sync_history_to_results <- function() {
  if (file.exists(history_file)) {
    scratch_rows <- read.csv(history_file, stringsAsFactors = FALSE, check.names = FALSE)
    combined <- if (!is.null(prior_history)) bind_rows(prior_history, scratch_rows) else scratch_rows
    # If the scratch survives between runs (same machine, same
    # SCRATCH_ROOT; on ARC it does not happen because /tmp is deleted when the job ends),
    # its rows are already in prior_history: without this they ended up duplicated
    # (seen 2026-10-12 in the workstation test).
    combined <- combined[!duplicated(combined$eval_id), , drop = FALSE]
    tmp <- paste0(final_history_file, ".tmp")
    ok <- tryCatch({
      write.csv(combined, tmp, row.names = FALSE)
      file.rename(tmp, final_history_file)
    }, error = function(e) FALSE)
    if (!isTRUE(ok)) warning("Could not sync eval_history.csv from scratch to results/.")
  }
  if (file.exists(final_history_file)) final_history_file else history_file
}

save_checkpoint <- function(algo, completed_iter, population, fitness, best_objective, best_params) {
  ckpt <- list(
    opt_algorithm = algo,
    completed_iter = completed_iter,
    last_population = population,
    last_fitness = fitness,
    best_objective = best_objective,
    best_params = best_params,
    rng_state = .Random.seed,
    saved_at = Sys.time()
  )
  tmp <- paste0(checkpoint_latest, ".tmp")
  saveRDS(ckpt, tmp)
  file.rename(tmp, checkpoint_latest)
}

load_checkpoint <- function() {
  if (!resume_run) return(NULL)
  if (!file.exists(checkpoint_latest)) {
    message("RESUME=1 but checkpoint_latest.rds does not exist. Starting from scratch.")
    return(NULL)
  }
  ckpt <- readRDS(checkpoint_latest)
  if (!identical(ckpt$opt_algorithm, opt_algorithm)) {
    stop("The checkpoint is of ", ckpt$opt_algorithm, ", not of ", opt_algorithm, ": ", checkpoint_latest)
  }
  ckpt
}

# Key of the evaluation cache. GA: exact (17 digits = the full double):
# with 12 digits, an individual almost identical to another (equal up to digit 12)
# received the fitness of the other, and since each FORK worker keeps its own cache and
# the distribution of individuals depends on the timings, not even two runs without
# cuts followed the same trajectory (test_ga_resume.sh, 2026-10-28). The
# resume cache of the GA comes from the checkpoint, with the exact values. DE
# keeps 12 digits: its cache is rebuilt from eval_history.csv, which
# write.csv saves with 15.
cache_key <- function(vals) paste(sprintf(if (opt_algorithm == "GA") "%.17g" else "%.12g", vals), collapse = "|")

# Generation that the evaluations launched now belong to. It goes in
# a file and not in an R variable: GA 3.2.5 creates its FORK cluster only
# once at the start of ga(), so the workers do not see later changes
# in the memory of the master (bug found 2026-10-12 in a test with a
# simulated trial: all the evaluations ended up as generation 1). In GA
# the monitor writes it when each generation closes; in DE it is the generation
# the chunk starts with.
gen_file <- file.path(eval_root, "registry", "current_generation.txt")

set_current_gen <- function(g) {
  writeLines(as.character(g), paste0(gen_file, ".tmp"))
  file.rename(paste0(gen_file, ".tmp"), gen_file)
}

get_current_gen <- function() {
  g <- tryCatch(as.integer(readLines(gen_file, warn = FALSE)[1]), error = function(e) NA_integer_, warning = function(w) NA_integer_)
  if (length(g) == 0) NA_integer_ else g
}

# Cache of evaluations already done. GA: only filled on resume, with the
# population of the checkpoint. DE: rebuilt before each chunk (see the
# DE branch below).
eval_cache <- new.env(hash = TRUE, parent = emptyenv())

evaluate_vector <- function(par) {

  # par comes in the search space; vals, in physical units.
  vals <- repair_parameter_vector(to_physical(par, bounds), bounds)

  cache_hit <- mget(cache_key(vals), envir = eval_cache, ifnotfound = list(NULL))[[1]]
  if (!is.null(cache_hit)) return(cache_hit)

  eval_id <- next_eval_id()
  generation <- get_current_gen()
  params_file <- file.path(eval_root, "params", sprintf("eval_%08d_params.csv", eval_id))
  write_params(vals, params_file)

  if (Sys.getenv("LOG_LEVEL", unset = "production") == "debug") {
    stdout_file <- file.path(eval_root, "logs", sprintf("eval_%08d.stdout", eval_id))
    stderr_file <- file.path(eval_root, "logs", sprintf("eval_%08d.stderr", eval_id))
  } else {
    stdout_file <- "/dev/null"   # stdout is discarded
    stderr_file <- ""            # stderr goes to the SLURM log
  }

  t0 <- Sys.time()

  exit_code <- system2(
    command = "bash",
    args = c(shQuote(wrapper), shQuote(opt_algorithm), shQuote(exp_folder),
             shQuote(hydro_model), shQuote(basin_id), "0", as.character(eval_id),
             shQuote(params_file)),
    stdout = stdout_file,
    stderr = stderr_file
  )

  t1 <- Sys.time()

  run_dir <- file.path(scratch_root, "Tesis", "08_Calibration", opt_algorithm,
                       exp_folder, basin_id, "work", "gen_0000", sprintf("ind_%04d", eval_id))

  status_file <- file.path(run_dir, "status.txt")
  status <- if (file.exists(status_file)) readLines(status_file, warn = FALSE)[1] else "missing_status"

  objective <- NA_real_
  objective_file <- file.path(run_dir, "metrics", "objective.txt")
  if (file.exists(objective_file)) {
    objective <- suppressWarnings(as.numeric(readLines(objective_file, warn = FALSE)[1]))
  }
  if (!is.finite(objective)) objective <- -Inf

  append_history(eval_history_row(eval_id, generation, t0, t1, opt_algorithm, exp_folder,
                                  basin_id, status, exit_code, objective, vals, run_dir))

  if (Sys.getenv("KEEP_EVAL_WORK", "0") == "0") unlink(run_dir, recursive = TRUE, force = TRUE)

  assign(cache_key(vals), objective, envir = eval_cache)

  objective
}

# Failed evaluations (fitness -Inf in the record and in the cache):
# - DEoptim does not accept -Inf/Inf: it receives a very bad finite number. DE compares
#   one to one, so the value does not affect the other individuals.
# - GA receives NA (2026-12-05). The default selection (gareal_lsSelection)
#   distributes probabilities according to the VALUES of the scaled fitness: with a
#   failure of -1.8e307 (what was used with the tournament), all the valid ones
#   got the same probability in that generation. gareal_lsSelection
#   computes the scale without the NAs (na.rm) and gives them probability ~1.5e-8, so
#   a failure does not change the selection of the valid ones. For ga(), NA is
#   "not evaluated": if a failure survived, it is re-evaluated from the cache.
#   Earlier checkpoints (failures at -BAD_FITNESS) are still read.
BAD_FITNESS <- .Machine$double.xmax / 10

objective_min <- function(par) {   # DEoptim minimizes
  obj <- evaluate_vector(par)
  if (!is.finite(obj)) return(BAD_FITNESS)
  -obj
}

fitness_max <- function(par) {     # GA maximizes
  obj <- evaluate_vector(par)
  if (!is.finite(obj)) return(NA_real_)
  obj
}

is_failed_fitness <- function(f) is.na(f) | f <= -BAD_FITNESS

message("============================================================")
message("Package optimization")
message("algorithm=", opt_algorithm, " | basin=", basin_id, " | exp=", exp_folder)
message("calib_objective=", Sys.getenv("CALIB_OBJECTIVE", unset = "Q"))
message("n_iter=", n_iter, " | n_pop=", n_pop, " | n_cores=", n_cores, " | seed=", seed)
message("bounds_file=", bounds_file)
message("scratch_root=", scratch_root)
message("============================================================")

parallel_cluster <- NULL

on.exit({
  if (!is.null(parallel_cluster)) try(parallel::stopCluster(parallel_cluster), silent = TRUE)
}, add = TRUE)

ckpt <- load_checkpoint()

completed_iter <- if (!is.null(ckpt)) ckpt$completed_iter else 0L
global_best_objective <- if (!is.null(ckpt)) ckpt$best_objective else -Inf
global_best_params <- if (!is.null(ckpt)) ckpt$best_params else NULL

if (!is.null(ckpt)) {
  message("Resuming ", ckpt$opt_algorithm, " from checkpoint: ",
          completed_iter, "/", n_iter, " generations already completed.")
}

if (opt_algorithm == "DE") {

  suppressPackageStartupMessages(library(DEoptim))

  if (!is.null(ckpt) && !is.null(ckpt$rng_state)) .Random.seed <- ckpt$rng_state

  # DE cache: each new chunk calls DEoptim() with the final population
  # of the previous chunk as initialpop, and DEoptim re-evaluates it in full as
  # its "generation 0". So as not to re-run VIC, before each chunk the
  # cache is rebuilt with everything already evaluated (previous history + this
  # job): with PSOCK workers there is no shared memory, so the cache cannot
  # be kept incrementally during a chunk.
  build_eval_cache <- function() {
    cache <- new.env(hash = TRUE, parent = emptyenv())
    add_rows <- function(df) {
      if (is.null(df) || nrow(df) == 0 || !all(param_names %in% names(df))) return(invisible(NULL))
      pm <- as.matrix(df[, param_names])
      for (i in seq_len(nrow(pm))) {
        if (!anyNA(pm[i, ]) && !is.na(df$objective[i])) assign(cache_key(as.numeric(pm[i, ])), df$objective[i], envir = cache)
      }
    }
    add_rows(prior_history)
    if (file.exists(history_file)) {
      add_rows(tryCatch(read.csv(history_file, stringsAsFactors = FALSE, check.names = FALSE), error = function(e) NULL))
    }
    cache
  }

  initialpop <- if (!is.null(ckpt)) ckpt$last_population else NULL

  while (completed_iter < n_iter) {

    eval_cache <- build_eval_cache()
    set_current_gen(completed_iter + 1L)

    # DEoptim fails with itermax=1 + storepopfrom/storepopfreq=1 ("attempt
    # to select less than one element in integerOneIndex", reproduced
    # 2026-07-28): never leave a chunk of 1 generation.
    this_iter <- max(2L, min(checkpoint_every, n_iter - completed_iter))

    ctrl_args <- list(NP = n_pop, itermax = this_iter, trace = FALSE,
                      storepopfrom = 1, storepopfreq = 1)
    if (!is.null(initialpop)) ctrl_args$initialpop <- initialpop

    parallel_cluster <- NULL

    if (n_cores > 1 && Sys.getenv("PKG_PARALLEL", "1") == "1") {

      n_workers <- min(n_cores, n_pop)

      # Unique port per array task, so that two tasks of the same array
      # on the same node do not collide when opening the socket (seen on NLHPC
      # 2026-07-28: "port 11176 cannot be opened").
      task_id <- suppressWarnings(as.integer(Sys.getenv("SLURM_ARRAY_TASK_ID", unset = NA)))
      parallel_cluster <- if (!is.na(task_id)) {
        parallel::makeCluster(n_workers, port = 20000L + task_id)
      } else {
        parallel::makeCluster(n_workers)
      }

      env_names <- c("ROOT_DIR", "OPT_ALGORITHM", "EXP_FOLDER", "HYDRO_MODEL", "BASIN_DIR",
                     "FINAL_BASIN_DIR", "SCRATCH_ROOT", "PARAM_BOUNDS_FILE", "LOG_LEVEL",
                     "SYNC_RUN", "KEEP_FULL_OUTPUTS", "SAVE_Q_DAILY", "CALIB_OBJECTIVE",
                     "OF_W_Q", "OF_W_ET", "INPUT_ROOT", "GLOBALS_DIR", "PERIODS_FILE",
                     "COMMON_BASIN_DIR", "VIC_EXE", "ROUTE_EXE", "MR_SEG_ID",
                     "STAT_START_DATE", "STAT_END_DATE", "LC_ALL", "KEEP_EVAL_WORK",
                     "INIT_MOIST_FROM_DEPTH", "MIN_N_ET_WINDOWS")
      worker_env <- as.list(Sys.getenv(env_names, unset = NA))
      worker_env <- worker_env[!is.na(worker_env)]

      parallel::clusterCall(parallel_cluster, function(env) { do.call(Sys.setenv, env); NULL }, worker_env)

      # DEoptim with control$cluster (parallelType="parallel") is broken in
      # DEoptim 2.2.8 / R 4.6 ("object 'cl' not found"): the
      # cluster is registered in doParallel and parallelType="foreach" is used, exporting by
      # hand everything that objective_min needs.
      parallel::clusterEvalQ(parallel_cluster, {
        suppressPackageStartupMessages({ library(readr); library(dplyr); library(tibble) })
        NULL
      })

      parallel::clusterExport(parallel_cluster, envir = environment(), varlist = c(
        "root_dir", "opt_algorithm", "exp_folder", "hydro_model", "basin_id", "bounds",
        "param_names", "wrapper", "scratch_root", "eval_root", "counter_file", "history_file",
        "with_lock", "next_eval_id", "append_history", "write_params", "evaluate_vector",
        "objective_min", "BAD_FITNESS", "repair_parameter_vector", "write_params_csv",
        "to_physical",
        "get_bound", "clip_value", "cache_key", "eval_cache", "gen_file",
        "get_current_gen", "read_one_row", "METRIC_COLS", "DERIVED_COLS", "TIMING_COLS", "eval_history_row",
        "PHYSICAL_PARAM_LIMITS"
      ))

      doParallel::registerDoParallel(parallel_cluster)
      ctrl_args$parallelType <- "foreach"
    }

    fit <- DEoptim::DEoptim(fn = objective_min, lower = lower, upper = upper,
                            control = do.call(DEoptim::DEoptim.control, ctrl_args))

    if (!is.null(parallel_cluster)) {
      try(parallel::stopCluster(parallel_cluster), silent = TRUE)
      parallel_cluster <- NULL
    }

    chunk_best_objective <- -fit$optim$bestval
    chunk_best_params <- to_physical(fit$optim$bestmem, bounds)

    if (is.finite(chunk_best_objective) && chunk_best_objective > global_best_objective) {
      global_best_objective <- chunk_best_objective
      global_best_params <- chunk_best_params
    }

    if (length(fit$member$storepop) == 0) stop("DEoptim did not return storepop; no checkpoint can be made.")
    initialpop <- fit$member$storepop[[length(fit$member$storepop)]]

    completed_iter <- completed_iter + this_iter

    sync_history_to_results()
    save_checkpoint("DE", completed_iter, initialpop, NULL, global_best_objective, global_best_params)

    message("DE chunk completed: ", completed_iter, "/", n_iter, " generations.")
  }

} else if (opt_algorithm == "GA") {

  suppressPackageStartupMessages(library(GA))

  # Generation g = gen_offset + iteration of this call to ga(). When
  # resuming from k complete generations, iteration 1 re-evaluates (from
  # the cache, without VIC) population k, so gen_offset = k - 1 and
  # n_iter - k + 1 iterations are left to reach n_iter.
  if (!is.null(ckpt)) {
    if (is.null(ckpt$last_fitness)) stop("The GA checkpoint has no fitness of the population: ", checkpoint_latest)
    pop <- ckpt$last_population
    for (i in seq_len(nrow(pop))) {
      v <- repair_parameter_vector(to_physical(pop[i, ], bounds), bounds)
      f <- ckpt$last_fitness[i]
      assign(cache_key(v), if (is_failed_fitness(f)) -Inf else f, envir = eval_cache)
    }
    gen_offset <- completed_iter - 1L
    ga_iters <- n_iter - completed_iter + 1L
  } else {
    gen_offset <- 0L
    ga_iters <- n_iter
  }

  set_current_gen(gen_offset + 1L)
  gen_t0 <- Sys.time()

  # Clean stop (see the header). Without GA_DEADLINE it never stops.
  ga_deadline <- suppressWarnings(as.numeric(Sys.getenv("GA_DEADLINE", unset = "")))
  if (is.na(ga_deadline)) ga_deadline <- Inf
  ga_stop_factor <- as.numeric(Sys.getenv("GA_STOP_FACTOR", unset = "1.1"))
  ga_stop_margin <- as.numeric(Sys.getenv("GA_STOP_MARGIN_S", unset = "300"))
  gen_secs <- numeric(0)   # duration of the generations closed in this job
  if (is.finite(ga_deadline))
    message(sprintf("Clean stop: the job ends %s (%.0f s left)",
                    format(as.POSIXct(ga_deadline, origin = "1970-01-01"), "%Y-%m-%d %H:%M:%S"),
                    ga_deadline - as.numeric(Sys.time())))

  ga_monitor <- function(object) {

    g <- gen_offset + object@iter
    set_current_gen(g + 1L)

    # In a resume, iteration 1 is the population already saved. There
    # the RNG of the checkpoint is restored: this is the same point of the cycle of
    # ga() where it was saved (just before selection/crossover/mutation), so
    # the resumed run continues identical to one without interruption.
    # Restoring it before calling ga() is not enough: ga() consumes random
    # numbers when it starts (e.g. when creating the cluster).
    if (g <= completed_iter) {
      if (!is.null(resume_rng)) {
        assign(".Random.seed", resume_rng, envir = globalenv())
        resume_rng <<- NULL
      }
      return(invisible(NULL))
    }

    fit <- object@fitness
    best_i <- which.max(fit)   # ignores the NAs (failures)
    if (length(best_i) == 1 && is.finite(fit[best_i]) && fit[best_i] > global_best_objective) {
      global_best_objective <<- fit[best_i]
      global_best_params <<- to_physical(object@population[best_i, ], bounds)
    }

    sync_history_to_results()
    save_checkpoint("GA", g, object@population, fit, global_best_objective, global_best_params)
    completed_iter <<- g

    ok <- !is_failed_fitness(fit)
    gen_best <- if (any(ok)) max(fit[ok]) else NA_real_
    gen_row <- data.frame(
      generation = g,
      finished_at = format(Sys.time(), "%Y-%m-%d %H:%M:%S"),
      elapsed_seconds = round(as.numeric(difftime(Sys.time(), gen_t0, units = "secs")), 1),
      n_failed = sum(!ok),
      best_fitness = gen_best,
      mean_fitness = if (any(ok)) mean(fit[ok]) else NA_real_,
      median_fitness = if (any(ok)) median(fit[ok]) else NA_real_,
      global_best_fitness = global_best_objective,
      # Where the generation ran (2026-10-14): with jobs submitted to several
      # partitions, SLURM picks one, and the time per generation depends on the
      # node type. Columns at the end: monitor_ga.sh reads 1, 3 and 8.
      job_id = Sys.getenv("SLURM_JOB_ID", unset = "local"),
      partition = Sys.getenv("SLURM_JOB_PARTITION", unset = "local"),
      node = sub("\\..*$", "", Sys.info()[["nodename"]])
    )
    write.table(gen_row, generations_file, sep = ",", row.names = FALSE,
                col.names = !file.exists(generations_file), append = file.exists(generations_file))
    gen_t0 <<- Sys.time()

    message(sprintf("GA generation %d/%d: best fitness %.6f (global %.6f), %d failed",
                    g, n_iter, gen_best, global_best_objective, sum(!ok)))

    # Clean stop: the checkpoint of generation g is already saved. The
    # condition leaves ga() (which closes its workers in its on.exit) and
    # is caught by the tryCatch of the call.
    gen_secs <<- c(gen_secs, gen_row$elapsed_seconds)
    if (is.finite(ga_deadline) && g < n_iter) {
      left <- ga_deadline - as.numeric(Sys.time())
      need <- max(gen_secs) * ga_stop_factor + ga_stop_margin
      if (left < need) {
        message(sprintf("GA paused after generation %d/%d: %.0f s left and the next one would need ~%.0f s. The next link resumes from the checkpoint.",
                        g, n_iter, left, need))
        stop(structure(class = c("ga_pause", "error", "condition"),
                       list(message = "paused for time (GA_DEADLINE)", call = NULL)))
      }
    }
    invisible(NULL)
  }

  # Default configuration of the GA package (2026-12-05): only popSize and
  # maxiter (see the header). `run` stays at its default (= maxiter), so
  # there is no early stop on stagnation, not in a resumed chunk either.
  ga_parallel <- if (n_cores > 1 && Sys.getenv("PKG_PARALLEL", "1") == "1") n_cores else FALSE

  # With parallel, ga() evaluates with doRNG::%dorng% if doRNG is installed and with
  # foreach::%dopar% if not (GA 3.2.5). The fitness uses no randomness, but %dorng%
  # consumes numbers from the RNG of the master, so the trajectory of the GA depends
  # on whether doRNG is installed. So that every machine follows the same one, it is
  # required not to be (as in the runs and tests up to now).
  if (!isFALSE(ga_parallel) && requireNamespace("doRNG", quietly = TRUE) &&
      Sys.getenv("GA_ALLOW_DORNG", "0") != "1") {
    stop("doRNG is installed (", find.package("doRNG"), "): with parallel, GA would use %dorng% and the ",
         "trajectory would differ from that of the other machines. Uninstall it from the ",
         "user library or, knowingly, GA_ALLOW_DORNG=1.")
  }

  ga_args <- list(
    type = "real-valued",
    fitness = fitness_max,
    lower = lower,
    upper = upper,
    popSize = n_pop,
    maxiter = ga_iters,
    monitor = ga_monitor,
    parallel = ga_parallel
  )

  resume_rng <- NULL

  if (!is.null(ckpt)) {
    ga_args$suggestions <- ckpt$last_population
    ga_args$seed <- NULL
    resume_rng <- ckpt$rng_state   # restored by ga_monitor() in iteration 1
  } else {
    ga_args$seed <- seed
  }

  if (ga_iters >= 1 && completed_iter < n_iter) {
    fit <- tryCatch(do.call(GA::ga, ga_args), ga_pause = function(e) e)
    if (inherits(fit, "ga_pause")) {
      # Without the files of the best (best_*.csv, optimization_summary.txt): the
      # calibration did not finish. run_ga_job.sh does not write DONE with the 99.
      quit(save = "no", status = 99)
    }
  }
}

# ------------------------------------------------------------
# Wrap-up: sync the record and pick the best from the full
# record (a more robust source than the optimizer object).
# ------------------------------------------------------------

history_source <- sync_history_to_results()

best_objective <- global_best_objective
best_params <- global_best_params

if (file.exists(history_source)) {

  h <- read.csv(history_source, stringsAsFactors = FALSE, check.names = FALSE)
  h <- h[order(h$eval_id), ]

  write.csv(data.frame(eval_id = h$eval_id, best_objective = cummax(ifelse(is.finite(h$objective), h$objective, -Inf))),
            file.path(results_dir, "best_history.csv"), row.names = FALSE)

  h_ok <- h[is.finite(h$objective), ]
  if (nrow(h_ok) > 0 && all(param_names %in% names(h_ok))) {
    best_row <- h_ok[order(-h_ok$objective, h_ok$eval_id), ][1, ]
    best_objective <- best_row$objective
    best_params <- setNames(as.numeric(unlist(best_row[1, param_names])), param_names)
    write.csv(best_row, file.path(results_dir, "best_eval.csv"), row.names = FALSE)
  }
}

if (is.null(best_params)) stop("There was no valid evaluation: no best individual can be chosen.")

best_params <- repair_parameter_vector(best_params, bounds)

# Full precision and the same text as the params.csv of the trials (2026-12-14; before, write.csv kept 15 digits and
# the final run could differ in the 6th decimal of the fitness: final/run_final_best.sh).
write_params_csv(best_params, file.path(results_dir, "best_params.csv"))

write.csv(
  data.frame(opt_algorithm = opt_algorithm, exp_folder = exp_folder, hydro_model = hydro_model,
             basin_id = basin_id, calib_objective = Sys.getenv("CALIB_OBJECTIVE", unset = "Q"),
             n_iter = n_iter, n_pop = n_pop, n_cores = n_cores, seed = seed,
             best_objective = best_objective),
  file.path(results_dir, "best_overall.csv"), row.names = FALSE
)

# The best individual is NOT run again here: its final run with all the
# outputs is done outside the HPC (see Scripts/final/).
best_params_file <- file.path(best_dir, "best_params.csv")
write_params(best_params, best_params_file)

writeLines(
  c(paste0("opt_algorithm=", opt_algorithm), paste0("exp_folder=", exp_folder),
    paste0("hydro_model=", hydro_model), paste0("basin_id=", basin_id),
    paste0("calib_objective=", Sys.getenv("CALIB_OBJECTIVE", unset = "Q")),
    paste0("n_iter=", n_iter), paste0("n_pop=", n_pop), paste0("n_cores=", n_cores),
    paste0("seed=", seed), paste0("bounds_file=", bounds_file),
    paste0("scratch_root=", scratch_root), paste0("best_objective=", best_objective),
    paste0("best_params_file=", best_params_file)),
  file.path(results_dir, "optimization_summary.txt")
)

message("Optimization finished. Best objective: ", best_objective)
