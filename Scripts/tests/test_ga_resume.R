# ============================================================
# test_ga_resume.R -- helper of test_ga_resume.sh (2026-10-27).
#
#   Rscript test_ga_resume.R trial <params.csv> <run_dir>
#       Simulated trial: fitness = multimodal function of the normalized
#       parameters (in the search space), ~4 % of failed
#       evaluations and a random delay so that the workers finish in another
#       order. With SIM_FAIL_U3 = x (2026-12-05) every individual
#       with the 3rd normalized parameter > x fails too: the usual ~4 % lies in a
#       corner the GA does not visit, and with the default selection the
#       failures (NA) have to show up in the population to test them. Leaves status.txt, metrics/objective.txt and metrics/metrics.csv
#       as run_one_trial.sh does.
#
#   Rscript test_ga_resume.R compare <basin_dir_ref> <basin_dir> <name>
#       Compares a run with cuts against the reference one (without cuts):
#       trajectory (generations.csv, individuals and fitness of each
#       generation in the record, final checkpoint with population, fitness and
#       RNG state, best_params.csv) and bookkeeping of the record.
#       Exits with 1 if the trajectory differs.
# ============================================================

args <- commandArgs(trailingOnly = TRUE)
bounds <- read.csv(Sys.getenv("PARAM_BOUNDS_FILE"), stringsAsFactors = FALSE)

if (args[1] == "trial") {
  p <- read.csv(args[2], stringsAsFactors = FALSE)
  run_dir <- args[3]
  v <- p$value[match(bounds$parameter, p$parameter)]
  lg <- bounds$transform == "log10"
  lo <- bounds$lower; hi <- bounds$upper
  lo[lg] <- log10(lo[lg]); hi[lg] <- log10(hi[lg]); v[lg] <- log10(v[lg])
  u <- (v - lo) / (hi - lo)
  t <- seq(0.2, 0.8, length.out = length(u))
  f <- -sum((u - t)^2) + 0.05 * sum(cos(6 * pi * (u - t)))
  # A duration that differs between trials (0-0.15 s), derived from the parameters and without random numbers: each
  # trial is a new R process, and every random number of the project comes from the seed 981983103
  Sys.sleep(0.15 * ((sum(u) * 1e4) %% 1))
  fail <- (u[1] > 0.9 && u[2] > 0.6) || u[3] > as.numeric(Sys.getenv("SIM_FAIL_U3", "Inf"))
  writeLines(if (fail) "failed_simulated" else "ok", file.path(run_dir, "status.txt"))
  if (!fail) {
    writeLines(sprintf("%.17g", f), file.path(run_dir, "metrics", "objective.txt"))
    write.csv(data.frame(OF = f), file.path(run_dir, "metrics", "metrics.csv"), row.names = FALSE)
  }
  quit(status = 0)
}

if (args[1] != "compare") stop("Unknown mode: ", args[1])
ref <- args[2]; bd <- args[3]; name <- args[4]
fails <- character(); notes <- character()
chk <- function(ok, msg) if (!isTRUE(ok)) fails <<- c(fails, msg)

# 1. Summary per generation
gcols <- c("n_failed", "best_fitness", "mean_fitness", "median_fitness", "global_best_fitness")
g0 <- read.csv(file.path(ref, "results", "generations.csv"))
g1 <- read.csv(file.path(bd, "results", "generations.csv"))
miss <- setdiff(g0$generation, g1$generation)
dup <- g1$generation[duplicated(g1$generation)]
if (length(miss)) notes <- c(notes, paste("generations.csv without the generations", paste(miss, collapse = ",")))
if (length(dup)) notes <- c(notes, paste("generations.csv with repeated generations", paste(unique(dup), collapse = ",")))
com <- intersect(g0$generation, g1$generation)
a <- g0[match(com, g0$generation), gcols]; b <- g1[match(com, g1$generation), gcols]
chk(identical(a, b), sprintf("generations.csv: %d of %d generations with another fitness (best/mean/median/failed)",
                             sum(rowSums(a != b | is.na(a) != is.na(b), na.rm = TRUE) > 0), length(com)))

# 2. Individuals and fitness of each generation (evaluation record).
# The record has one row per trial really run. An individual that was already
# evaluated earlier in the same job comes from the cache with no new row: from the
# resume cache (the population of the checkpoint) or from the one each FORK worker keeps
# during the job. Which worker gets which individual depends on the timings, so
# even two runs without cuts differ in how many repeated evaluations
# end up recorded. Hence it requires: (a) the same individual has the same
# fitness in both runs; (b) each (generation, individual) missing in one
# run is evaluated in it in an earlier generation (it came from the cache).
h0 <- read.csv(file.path(ref, "results", "eval_history.csv"), check.names = FALSE)
h1 <- read.csv(file.path(bd, "results", "eval_history.csv"), check.names = FALSE)
# The record (write.csv) keeps 15 digits: two individuals that differ beyond
# that look equal, with almost equal fitness. Hence here a
# relative difference of 1e-9 is tolerated; the exact comparison is that of the checkpoint.
pk <- function(h) do.call(paste, lapply(bounds$parameter, function(cc) sprintf("%.17g", h[[cc]])))
p0 <- pk(h0); p1 <- pk(h1)
spread <- tapply(c(h0$objective, h1$objective), c(p0, p1), function(x) {
  x <- x[is.finite(x)]; if (length(x) < 2) 0 else diff(range(x)) / max(abs(x), 1e-300) })
chk(all(spread <= 1e-9), sprintf("record: %d individuals with different fitness (more than 1e-9 relative)", sum(spread > 1e-9)))
k0 <- paste(h0$generation, p0); k1 <- paste(h1$generation, p1)
# (generation, individual) missing in one run: is it evaluated earlier in it?
cached_in <- function(k, pp, h) vapply(k, function(x) {
  g <- as.integer(sub(" .*", "", x)); p <- sub("^[0-9]+ ", "", x)
  any(pp == p & h$generation < g)
}, TRUE)
only0 <- setdiff(k0, k1); only1 <- setdiff(k1, k0)
ok0 <- cached_in(only0, p1, h1); ok1 <- cached_in(only1, p0, h0)
chk(all(ok0) && all(ok1), sprintf("record: %d individuals of the reference and %d of this run not explained by the cache",
                                  sum(!ok0), sum(!ok1)))
dif <- sum(table(k0)[intersect(k0, k1)] != table(k1)[intersect(k0, k1)])
if (length(only0) + length(only1) + dif > 0)
  notes <- c(notes, sprintf("record: %d repeated evaluations recorded differently (cache of the worker or of the resume; same fitness)",
                            length(only0) + length(only1) + dif))
if (anyDuplicated(h1$eval_id)) notes <- c(notes, paste("record: repeated eval_id:", sum(duplicated(h1$eval_id))))

# 3. Final checkpoint and best individual
c0 <- readRDS(file.path(ref, "results", "checkpoints", "checkpoint_latest.rds"))
c1 <- readRDS(file.path(bd, "results", "checkpoints", "checkpoint_latest.rds"))
chk(identical(c0$completed_iter, c1$completed_iter), "checkpoint: another number of generations")
chk(identical(c0$last_population, c1$last_population), "checkpoint: another final population")
chk(identical(c0$last_fitness, c1$last_fitness), "checkpoint: another final fitness")
chk(identical(c0$rng_state, c1$rng_state), "checkpoint: another RNG state")
chk(identical(c0$best_objective, c1$best_objective) && identical(c0$best_params, c1$best_params), "checkpoint: another global best")
chk(identical(readLines(file.path(ref, "results", "best_params.csv")), readLines(file.path(bd, "results", "best_params.csv"))),
    "best_params.csv differs")
# Since 2026-12-05 the failures enter the GA as NA (default selection,
# see 06_run_optimization_pkg.R), not as -BAD_FITNESS.
chk(!any(c1$last_fitness <= -1e300, na.rm = TRUE), "checkpoint: failures with -BAD_FITNESS instead of NA")

# Failures in the population of the reference (sum of n_failed per generation):
# if it is 0, the test did not exercise the failures (see SIM_FAIL_U3).
cat(sprintf("%-9s %s | generations %d | evaluations %d (reference %d) | failures in the population %d | best fitness %.10g\n",
            name, if (length(fails)) "FAIL" else "PASS", nrow(g1), nrow(h1), nrow(h0), sum(g0$n_failed),
            c1$best_objective))
for (m in fails) cat("          FAIL:", m, "\n")
for (m in notes) cat("          warn:", m, "\n")
quit(status = if (length(fails)) 1 else 0)
