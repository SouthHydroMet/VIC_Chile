#!/usr/bin/env Rscript
# ============================================================
# make_ga_manifest.R -- GA manifest per experiment for submit_ga.sh:
#   basin,partition,time,n_chain,cpus
# and lists of basins per tier of cores (2026-10-17; short times and links
# since 2026-10-28).
#
# VIC load of a basin: VB = sum over its cells of
# (vegetation types + 1) x elevation bands, because VIC simulates each
# band x tile combination (03_VegParams, Snowbands_CL_5bands_v2.txt; cell
# without bands = 1). With VB the time of the trial is predicted with a typical error of
# ~20 %; with the number of HRUs it was ~45 % (12660001, 99 HRUs without bands, runs at
# 4 min/gen and 11143001, 132 HRUs, at 37).
#
# Time per basin, in the SLOWEST partition of its tier:
#   trial = OVERHEAD + COST[partition] * VB
#   hours = N_GEN * WAVES(cores) * trial / 3600
# COST: seconds per (tile x band) per trial, fitted to the real times
#   of E1 with VIC 4.1.2.g.mod (timing/ga_E1_412_20261027.csv: min/gen of
#   80 basins and partition; trial = min/gen * 60 / WAVES; OVERHEAD 30 s).
#   cpu2021 had no basins: it is scaled from cpu2019 with the ratio of the
#   measurement with 4.2.d (5.22 / 5.88). In cpu2025 the cost is with 90 workers.
# WAVES = rounds of trials per generation (exact expectation, see waves_ga()).
#
# Tiers (TIERS, below), by VB: the heavy basins go with more cores.
# Rounds of trials per generation (waves_ga(); a generation evaluates ~82
# new individuals): 30 cores 3.05, 40 2.63, 48 to 95 2.0 (64 gains nothing
# over 48), 96 1.01. ARC tiers since 2026-12-14 (decision of the user,
# "mixed"):
#   VB >= 2000       -> 96 cores on cpu2025, links of 24 h
#   900 <= VB < 2000 -> 48 cores on cpu2021, cpu2022, cpu2023 and *-bf24, 24 h
#   600 <= VB < 900  -> 40 cores, links of 5 h
#   VB <  600        -> 30 cores, links of 5 h
# Why (monitor of E1 and E3, 2026-12-14, one week after submission): with
# 40 cores and links of 5 h the 15 basins with VB >= 900 ran at 45-160 min
# per generation, so 1 to 3 generations fit in each link and each one waited
# in the queue (11147001: 11 generations in a week, ~28 h of computation).
# The cost model reproduces what was observed (11147001 on cpu2019: 146 vs 161
# min/gen). 96 cores only fit on cpu2025 (128 per node), whose cap of 384
# allows 4 jobs at a time: only the 4 heaviest go there (critical path of
# ~2 days); the other 11 go with 48, which fits in more partitions (cpu2025 is
# left to the 96-core ones). Estimate to finish E1 and E3: ~3 days of
# computation in each group (with 96 for all 15: >= 6 days because of the cap
# of 4 jobs).
# Before: from 2026-12-06 to 2026-12-14, at most 40 cores and links of 5 h for
# all (decision of the user: every job fit on any node, also on the 40-core
# ones of cpu2019 and cpu2019-bf05); before that, 90 on cpu2025 for VB >= 1500.
# Partitions of each tier: only those of nodes where the job fits (sinfo and
# scontrol of ARC, 2026-12-06 and 2026-12-14; cores per node = TotalCPUs / nodes):
#   cpu2019 40, cpu2021 48, cpu2022 52, cpu2023 64 (512 GB), cpu2025 128 (1 TB),
#   cpu2019-bf05 40 (5 h, QoS backfill05: 1000 cores per user),
#   cpu2021-bf24 48 and cpu2022-bf24 52 (24 h, QoS backfill24: 208).
# The 30-core ones do not go to cpu2023 or cpu2025, and the 40- and 48-core
# ones do not go to cpu2025, to leave the fastest nodes to the heavier tiers
# (caps 384).
# Left out: cpu2017-bf05 (~28 cores per node; no speed measurement) and
# cpu2026-bf24 (QoS cpu2026, which does not appear in sacctmgr).
#
# Link length per tier (TIERS$link_hours; MAX_LINK_HOURS, if set, caps all
# of them). With low fairshare (0.04) the jobs start mostly by backfill, which
# uses the gaps where the requested time fits: 5 h (the maximum of the *-bf05;
# since 2026-12-06) suits the basins where several generations fit per link;
# the heavy ones go with 24 h (the maximum of the *-bf24). PART_MAX_H has the
# cap of each partition: the script stops if a tier asks for more. Each link
# ends with the clean stop of the GA (06_run_optimization_pkg.R: if the next
# generation does not fit, it saves the checkpoint and exits), so a link holds
#   gen_link = floor((link hours - STARTUP_MIN - margin of the stop)
#                    / (gen_slow x SAFETY))
# generations (gen_slow: in the slowest partition of the tier), and
#   links = ceiling(N_GEN / gen_link) + EXTRA_LINKS (1 spare).
# TIME = link hours (or less if the whole calibration fits in one link).
# If the basin lands on fast nodes it finishes earlier and the spare links
# exit in seconds (results/DONE); if the chain is not enough, it is enough to run
# submit_ga.sh again (it skips the finished ones and those in the queue).
#
# Machine profiles (2026-12-10). Costs, tiers, link length and whether the
# manifest names the partitions depend on the cluster. MANIFEST_MACHINE
# chooses the profile; by default MACHINE (machine.env) if it has one, else arc.
#   arc  ARC (U. Calgary): everything above.
# Another cluster needs its machine.env and a profile below (COST, TIERS,
# PART_MAX_H, NAME_PARTITIONS: FALSE leaves the partition to SLURM).
#
# Outputs:
#   Scripts/hpc/ga/ga_manifest_<EXP>.csv     for each experiments/<EXP>.env
#                                             (same content; the name changes);
#                                             with another profile
#                                             ga_manifest_<machine>_<EXP>.csv
#   Scripts/hpc/ga/lists/ga_<n>cores.txt     basins of each tier (submission by hand:
#                                             CPUS=<n> PARTITION=... submit_ga.sh <list>);
#                                             with another profile lists/<machine>/
#
# Usage: Rscript Scripts/hpc/ga/make_ga_manifest.R [basin_list] [out_csv]
# Run it again if the bands or the VegParams change.
# ============================================================

PROFILES <- c("arc")
machine <- Sys.getenv("MANIFEST_MACHINE", unset = "")
if (!nzchar(machine)) machine <- if (Sys.getenv("MACHINE") %in% PROFILES) Sys.getenv("MACHINE") else "arc"
if (!machine %in% PROFILES) stop("No manifest profile for MANIFEST_MACHINE=", machine,
                                 " (profiles: ", paste(PROFILES, collapse = ", "), ")")

args <- commandArgs(trailingOnly = TRUE)
root <- Sys.getenv("ROOT_DIR", unset = normalizePath(file.path(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE)[1])), "../../..")))
basin_list <- if (length(args) >= 1) args[1] else file.path(root, "Scripts/hpc/basin_list_120.txt")
out_csv    <- if (length(args) >= 2) args[2] else
  file.path(root, "Scripts/hpc/ga", if (machine == "arc") "ga_manifest.csv" else paste0("ga_manifest_", machine, ".csv"))

N_GEN          <- as.numeric(Sys.getenv("N_GEN", "100"))
SAFETY         <- as.numeric(Sys.getenv("SAFETY", "1.25"))
EXTRA_LINKS    <- as.integer(Sys.getenv("EXTRA_LINKS", "1"))
STARTUP_MIN    <- as.numeric(Sys.getenv("STARTUP_MIN", "10"))      # min per link: inputs to the node, Globals, R
STOP_MARGIN_S  <- as.numeric(Sys.getenv("GA_STOP_MARGIN_S", "300")) # margin of the clean stop (06)
OVERHEAD       <- 30                                              # s per trial: R + mizuRoute (ARC)
SNOWBANDS      <- Sys.getenv("SNOWBAND_FILE", unset = file.path(root, "Snowbands_CL_5bands_v2.txt"))

if (machine == "arc") {
  # Seconds per (tile x band) per trial (E1, VIC 4.1.2.g.mod, see above).
  # The backfill partitions have the same nodes as their partition (names
  # and cores per node): same cost.
  COST <- c(cpu2019 = 0.97, cpu2021 = 0.86, cpu2022 = 0.75, cpu2023 = 0.80, cpu2025 = 0.55)
  COST <- c(COST, "cpu2019-bf05" = COST[["cpu2019"]], "cpu2021-bf24" = COST[["cpu2021"]], "cpu2022-bf24" = COST[["cpu2022"]])

  # Tiers: from min_vb (inclusive) upwards, up to the next tier
  # (see the header; mixed heavy tier since 2026-12-14).
  TIERS <- data.frame(
    min_vb     = c(2000, 900, 600, 0),
    cpus       = c(96, 48, 40, 30),
    partitions = c("cpu2025",
                   "cpu2021|cpu2022|cpu2023|cpu2021-bf24|cpu2022-bf24",
                   "cpu2019|cpu2021|cpu2022|cpu2023|cpu2019-bf05|cpu2021-bf24|cpu2022-bf24",
                   "cpu2019|cpu2021|cpu2022|cpu2019-bf05|cpu2021-bf24|cpu2022-bf24"),
    link_hours = c(24, 24, 5, 5),
    stringsAsFactors = FALSE
  )
  # Time cap of each partition (h): 7 days the CPU ones, 5 h the *-bf05, 24 h the *-bf24
  PART_MAX_H <- c(cpu2019 = 168, cpu2021 = 168, cpu2022 = 168, cpu2023 = 168, cpu2025 = 168,
                  "cpu2019-bf05" = 5, "cpu2021-bf24" = 24, "cpu2022-bf24" = 24)
  NAME_PARTITIONS <- TRUE
  JOB_CAP         <- "MaxSubmitPU of ARC: 4000"
}
# MAX_LINK_HOURS (optional) caps the links of all tiers
TIERS$link_hours <- pmin(TIERS$link_hours, as.numeric(Sys.getenv("MAX_LINK_HOURS", "Inf")))
for (i in seq_len(nrow(TIERS))) {
  if (is.null(PART_MAX_H)) next
  p <- strsplit(TIERS$partitions[i], "|", fixed = TRUE)[[1]]
  if (anyNA(PART_MAX_H[p])) stop("Partition without a time cap in PART_MAX_H: ", paste(p[is.na(PART_MAX_H[p])], collapse = ", "))
  if (TIERS$link_hours[i] > min(PART_MAX_H[p])) stop("The ", TIERS$cpus[i], "-core tier asks for links of ",
    TIERS$link_hours[i], " h, more than the cap of ", names(which.min(PART_MAX_H[p])), " (", min(PART_MAX_H[p]), " h)")
}

# Exact expectation of ceiling(N_eval / k), N_eval = 2*C + M,
# C ~ Bin(50, 0.8) crossed pairs, M ~ Bin(100 - 2C, 0.1) mutated without crossover.
waves_ga <- function(k, pop = 100, p_cross = 0.8, p_mut = 0.1) {
  w <- 0
  for (c in 0:(pop / 2)) {
    m <- 0:(pop - 2 * c)
    w <- w + dbinom(c, pop / 2, p_cross) * sum(dbinom(m, pop - 2 * c, p_mut) * ceiling((2 * c + m) / k))
  }
  (ceiling(pop / k) + (N_GEN - 1) * w) / N_GEN   # generation 1 evaluates all 100
}

basins <- trimws(readLines(basin_list)); basins <- basins[nzchar(basins) & !startsWith(basins, "#")]
sb <- read.table(SNOWBANDS)
n_bands <- setNames(rowSums(sb[, 2:6] > 0), sb[, 1])
load_vb <- function(b) {
  sf <- list.files(file.path(root, "02_SoilFiles", b), "^SoilFile_.*\\.txt$", full.names = TRUE)
  vf <- list.files(file.path(root, "03_VegParams", b), "^VegParam_.*\\.txt$", full.names = TRUE)
  if (length(sf) == 0 || length(vf) == 0) stop("Basin without SoilFile_* or VegParam_*: ", b)
  grid <- vapply(sf, function(x) scan(x, nmax = 2, quiet = TRUE)[2], 0)
  nv <- vapply(vf, function(x) scan(x, nmax = 2, quiet = TRUE)[1:2], numeric(2))
  nveg <- setNames(nv[2, ], nv[1, ])[as.character(grid)]
  if (anyNA(nveg)) stop("Cells without VegParam in ", b)
  k <- n_bands[as.character(grid)]; k[is.na(k)] <- 1
  c(hru = length(grid), vb = sum((nveg + 1) * k))
}
x <- t(vapply(basins, load_vb, numeric(2)))
n_hru <- x[, "hru"]; vb <- x[, "vb"]

tier <- vapply(vb, function(v) which(v >= TIERS$min_vb)[1], 0L)
cpus <- TIERS$cpus[tier]
parts <- TIERS$partitions[tier]
link_h <- TIERS$link_hours[tier]
slow_cost <- vapply(parts, function(p) max(COST[strsplit(p, "|", fixed = TRUE)[[1]]]), 0)
fast_cost <- vapply(parts, function(p) min(COST[strsplit(p, "|", fixed = TRUE)[[1]]]), 0)
waves <- vapply(cpus, waves_ga, 0)

gen_slow_s <- waves * (OVERHEAD + vb * slow_cost)            # s per generation, slow partition
hours_slow <- N_GEN * gen_slow_s / 3600
hours_fast <- N_GEN * waves * (OVERHEAD + vb * fast_cost) / 3600
usable_s <- link_h * 3600 - STARTUP_MIN * 60 - STOP_MARGIN_S
gen_link <- floor(usable_s / (gen_slow_s * SAFETY))
if (any(gen_link < 1)) stop("One generation does not fit in its link: ",
                            paste(sprintf("%s (%g h)", basins[gen_link < 1], link_h[gen_link < 1]), collapse = ", "))
n_needed <- ceiling(N_GEN / gen_link)
n_chain <- n_needed + EXTRA_LINKS
# The whole calibration in one link: request what is needed (minutes), not the cap
minutes <- ceiling(pmin((hours_slow * SAFETY) * 60 + STARTUP_MIN + STOP_MARGIN_S / 60, link_h * 60))
time <- sprintf("%d-%02d:%02d:00", minutes %/% 1440, (minutes %% 1440) %/% 60, minutes %% 60)

m <- data.frame(basin = basins, partition = if (NAME_PARTITIONS) parts else "", time = time, n_chain = n_chain, cpus = cpus)
m <- m[order(-vb), ]   # the heavy ones first: they enter the queue earlier

exps <- sub("\\.env$", "", list.files(file.path(root, "Scripts", "experiments"), pattern = "\\.env$"))
for (e in exps) {
  f <- sub("\\.csv$", paste0("_", e, ".csv"), out_csv)
  write.csv(m, f, row.names = FALSE, quote = FALSE)
  cat("Manifest:", f, "\n")
}

# Partitions as submit_ga.sh takes them ("-": none, SLURM chooses)
part_label <- function(p) if (NAME_PARTITIONS) gsub("|", ",", p, fixed = TRUE) else "-"
list_dir <- file.path(dirname(out_csv), if (machine == "arc") "lists" else file.path("lists", machine))
dir.create(list_dir, showWarnings = FALSE, recursive = TRUE)
unlink(Sys.glob(file.path(list_dir, "ga_*cores.txt")))
for (i in seq_len(nrow(TIERS))) {
  sel <- tier == i
  if (!any(sel)) next
  f <- file.path(list_dir, sprintf("ga_%dcores.txt", TIERS$cpus[i]))
  hi <- if (i == 1) Inf else TIERS$min_vb[i - 1] - 1
  writeLines(c(sprintf("# Tier %d: VB %s -> CPUS=%d %s TIME<=%gh, links up to %d (make_ga_manifest.R, %s)", i,
                       if (is.finite(hi)) sprintf("%d-%d", TIERS$min_vb[i], hi) else sprintf(">= %d", TIERS$min_vb[i]),
                       TIERS$cpus[i],
                       if (NAME_PARTITIONS) paste0("PARTITION=", part_label(TIERS$partitions[i])) else "(no PARTITION: SLURM chooses)",
                       TIERS$link_hours[i],
                       max(n_chain[sel]), format(Sys.Date())),
               basins[sel][order(-vb[sel])]), f)
  cat("List:", f, "\n")
}

cat(sprintf("\nHRUs per basin: min %d | median %d | max %d | total %d\n", min(n_hru), median(n_hru), max(n_hru), sum(n_hru)))
cat(sprintf("VB (tiles x bands) per basin: min %d | median %d | max %d\n", min(vb), round(median(vb)), max(vb)))
cat(sprintf("SAFETY %.2f; links of at most link_h hours (%g min of startup, clean stop with %g s of margin); %d spare link(s)\n\n",
            SAFETY, STARTUP_MIN, STOP_MARGIN_S, EXTRA_LINKS))
s <- do.call(rbind, lapply(seq_len(nrow(TIERS)), function(i) {
  sel <- tier == i
  data.frame(tier = i, VB = if (i == 1) sprintf(">=%d", TIERS$min_vb[i]) else sprintf("%d-%d", TIERS$min_vb[i], TIERS$min_vb[i - 1] - 1),
             cores = TIERS$cpus[i], partitions = part_label(TIERS$partitions[i]), link_h = TIERS$link_hours[i],
             basins = sum(sel),
             waves_gen = round(waves_ga(TIERS$cpus[i]), 2),
             min_gen_slow = sprintf("%.0f-%.0f", min(gen_slow_s[sel]) / 60, max(gen_slow_s[sel]) / 60),
             gen_per_link = sprintf("%d-%d", min(gen_link[sel]), max(gen_link[sel])),
             days_fast_max = round(max(hours_fast[sel]) / 24, 1), days_slow_max = round(max(hours_slow[sel]) / 24, 1),
             links = sprintf("%d-%d (median %d)", min(n_chain[sel]), max(n_chain[sel]), as.integer(median(n_chain[sel]))),
             jobs = sum(n_chain[sel]), core_h = round(sum(hours_slow[sel]) * TIERS$cpus[i]))
}))
print(s, row.names = FALSE)
cat(sprintf("\nUpper bound per experiment (everything in the slowest partition of each tier): %.0f thousand core-hours\n",
            sum(hours_slow * cpus) / 1000))
cat(sprintf("Profile %s. Jobs per experiment (links, with the spare ones): %d; the 4 experiments: %d (%s)\n",
            machine, sum(n_chain), 4L * sum(n_chain), JOB_CAP))
